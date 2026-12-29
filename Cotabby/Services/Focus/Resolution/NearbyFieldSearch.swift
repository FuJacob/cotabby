import Foundation

/// Finds the text field a host means when it reports focus on something else: a window, group, row
/// or cell with an editor inside or beside it.
///
/// The search looks at the focused element, its parent and grandparent, then the children of those
/// three, and the first element whose full snapshot is a usable field wins. A full snapshot costs
/// about seven synchronous calls into the frontmost app, so taking one of every row in a sidebar, on
/// every poll, is what made System Settings stutter (#747). Three rules bound the cost, and none of
/// them can hide a field:
///
/// - An element is first asked the one or two questions that show it *cannot* be a field (`verdict`).
///   Only the rest get the full snapshot, and they get it on every poll.
/// - An element that was ruled out is not asked again on every poll. The children are still listed
///   each time, so an editor that appears is a new element and is asked at once. For the rare element
///   that turns into a field in place, the oldest answers are asked again: up to
///   `newQuestionsPerPoll` of them when focus moves, which is everything nearby in an ordinary window,
///   and `repeatQuestionsPerPoll` on each poll in between.
/// - A poll asks at most `newQuestionsPerPoll` elements it has no answer for, and the next poll goes
///   on from there. The limit is lifted for a host where that makes no headway (see `isLimitLifted`).
///
/// Generic over the element and fed through `Host`, like `CodexFocusSearch`: which calls are made is
/// the point of this type, and only a scripted host can count them. A reference type so its memory
/// survives the value-typed `FocusSnapshotResolver`'s non-mutating polls; the resolver owns the only
/// one, for as long as `FocusTracker` lives.
@MainActor
final class NearbyFieldSearch<Element: Hashable> {
    /// The questions the search asks. Each is one synchronous round trip into the focused app.
    struct Host {
        let role: (Element) -> String?
        let attributeNames: (Element) -> Set<String>
        /// The `AXEditable` flag, asked only of an element that lists it.
        let editableFlag: (Element) -> Bool?
        let parent: (Element) -> Element?
        let children: (Element) -> [Element]
    }

    struct Outcome<Field> {
        /// The first usable field, or nil when there is none nearby (or none reached yet).
        let field: Field?
        /// The focused element's parent and grandparent, for a caller that goes on to search deeper.
        /// Complete only when `field` is nil: the search stops where it finds one.
        let ancestors: [Element]
        /// True when the focused element was ruled out without a full snapshot.
        let isFocusedElementRuledOut: Bool
    }

    enum Verdict: Equatable {
        /// Only the full snapshot can tell.
        case mayBeField
        case cannotBeField
        /// The host did not answer, which says nothing about the element.
        case unanswered
    }

    private enum Answer: Equatable {
        case mayBeField
        case cannotBeField(askedInPoll: Int)
    }

    /// Elements without an answer that one poll may ask. High enough that an ordinary window is
    /// searched whole in the poll that first meets it.
    static var newQuestionsPerPoll: Int { 100 }
    /// Ruled-out elements a poll asks again while focus stays put, oldest answer first.
    static var repeatQuestionsPerPoll: Int { 20 }
    private static var ancestorCount: Int { 2 }

    private var focusedElement: Element?
    private var poll = 0
    /// What the last poll knew, and what this one knows so far. Carrying over only what a poll meets
    /// drops elements that left the neighborhood, so the memory cannot grow while a list scrolls.
    private var lastAnswers: [Element: Answer] = [:]
    private var answers: [Element: Answer] = [:]
    /// The ruled-out elements this poll asks again: those asked longest ago, wherever they are listed.
    /// Taking them in list order instead would ask the first ones over and over while focus keeps
    /// moving through a long list, and never reach one further down that has turned into a field.
    private var dueAgain: Set<Element> = []
    private var newQuestionsLeft = 0
    /// How many elements in a poll met one it had no question left for, or nil when it met none.
    private var lastLimitPosition: Int?
    private var limitPosition: Int?
    /// True once a poll runs into the limit no further on than the poll before it. That happens when
    /// a host hands out new handles for the same elements on every poll, or leaves them unanswered:
    /// nothing is remembered, and an editor past the limit would never be reached. Every element is
    /// asked then, until a poll stays within the limit by itself.
    private var isLimitLifted = false

    // A `@MainActor` class with stored properties takes the isolated-deinit back-deploy path on
    // dealloc, which over-releases and aborts app-hosted test runs; releasing value types needs
    // no main-actor hop. Same workaround as `FocusSessionScopedCache`.
    nonisolated deinit {}

    /// Runs one poll of the search. `snapshot` takes the full snapshot of an element and returns it
    /// only when it is a usable field. `focusedRole` is the role the caller already read.
    func firstField<Field>(
        around focused: Element,
        focusedRole: String,
        host: Host,
        snapshot: (Element) -> Field?
    ) -> Outcome<Field> {
        beginPoll(around: focused)

        // The focused element is never skipped on an old answer: a focused control that turns into a
        // field must be noticed on the next poll. It is also searched before anything is listed, so a
        // focused text field costs no call beyond its own snapshot.
        let focusedMayBeField = lastAnswers[focused] == .mayBeField
            || Self.verdict(
                role: focusedRole,
                attributeNames: { host.attributeNames(focused) },
                editableFlag: { host.editableFlag(focused) }
            ) == .mayBeField
        if focusedMayBeField {
            answers[focused] = .mayBeField
        }

        var ancestors: [Element] = []
        func outcome(_ field: Field?) -> Outcome<Field> {
            Outcome(field: field, ancestors: ancestors, isFocusedElementRuledOut: !focusedMayBeField)
        }
        if focusedMayBeField, let field = snapshot(focused) {
            return outcome(field)
        }

        var met: Set<Element> = [focused]
        func usableField(at element: Element) -> Field? {
            guard met.insert(element).inserted, mayBeField(element, position: met.count, host: host) else {
                return nil
            }
            return snapshot(element)
        }

        var current = focused
        for _ in 0..<Self.ancestorCount {
            guard let parent = host.parent(current) else { break }
            ancestors.append(parent)
            if let field = usableField(at: parent) {
                return outcome(field)
            }
            current = parent
        }
        for element in [focused] + ancestors {
            for child in host.children(element) {
                if let field = usableField(at: child) {
                    return outcome(field)
                }
            }
        }
        return outcome(nil)
    }

    /// Whether an element can be ruled out before its full snapshot.
    ///
    /// The mirror of the snapshot's own gate: a candidate wins only with a strong editability signal
    /// (`AXHelper.hasStrongEditabilitySignal`, `WebContentFieldDetector.isEditableWebArea`) and a role
    /// that is not read-only. An element without those never has its text or caret read, so it misses
    /// every capability and `FocusCapabilityCandidate.notAField` describes it exactly. A new
    /// editability signal must be added here too; `NearbyFieldSearchTests` compares the two.
    static func verdict(
        role: String?,
        attributeNames: () -> Set<String>,
        editableFlag: () -> Bool?
    ) -> Verdict {
        if let role {
            // A web area is judged by several facts at once, and there is rarely more than one.
            if AXHelper.isKnownEditableRole(role) || role == "AXWebArea" { return .mayBeField }
            if AXHelper.isKnownReadOnlyRole(role) { return .cannotBeField }
        }
        let names = attributeNames()
        // Every element lists some attributes, so an empty list is a call that failed.
        guard !names.isEmpty else { return .unanswered }
        if names.contains(AXHelper.editableAttribute) {
            guard let isEditable = editableFlag() else { return .unanswered }
            if isEditable { return .mayBeField }
        }
        // Without its role this may still be a text field that timed out.
        return role == nil ? .unanswered : .cannotBeField
    }

    private func beginPoll(around focused: Element) {
        let focusMoved = focused != focusedElement
        focusedElement = focused
        poll += 1
        lastAnswers = answers
        answers = [:]
        dueAgain = oldestRuledOut(limit: focusMoved ? Self.newQuestionsPerPoll : Self.repeatQuestionsPerPoll)
        newQuestionsLeft = Self.newQuestionsPerPoll
        isLimitLifted = isLimitLifted && limitPosition != nil
        lastLimitPosition = limitPosition
        limitPosition = nil
    }

    /// Up to `limit` elements the last poll knew cannot be fields, oldest answer first.
    private func oldestRuledOut(limit: Int) -> Set<Element> {
        var ruledOut = lastAnswers.compactMap { element, answer -> (element: Element, askedInPoll: Int)? in
            guard case .cannotBeField(let askedInPoll) = answer else { return nil }
            return (element, askedInPoll)
        }
        if ruledOut.count > limit {
            ruledOut.sort { $0.askedInPoll < $1.askedInPoll }
        }
        return Set(ruledOut.prefix(limit).map(\.element))
    }

    /// Whether to take this element's full snapshot, from the last answer or by asking the host.
    /// `position` counts the elements this poll has met, this one included.
    private func mayBeField(_ element: Element, position: Int, host: Host) -> Bool {
        let known = lastAnswers[element]
        guard shouldAsk(element, known: known, position: position) else {
            // A known answer stands. Without one the element stays unknown, for the next poll to ask.
            answers[element] = known
            return known == .mayBeField
        }
        let verdict = Self.verdict(
            role: host.role(element),
            attributeNames: { host.attributeNames(element) },
            editableFlag: { host.editableFlag(element) }
        )
        switch verdict {
        case .mayBeField:
            answers[element] = .mayBeField
        case .cannotBeField:
            answers[element] = .cannotBeField(askedInPoll: poll)
        case .unanswered:
            // Not remembered, so a busy host is asked again on the next poll.
            break
        }
        return verdict == .mayBeField
    }

    private func shouldAsk(_ element: Element, known: Answer?, position: Int) -> Bool {
        switch known {
        case .mayBeField:
            return false
        case .cannotBeField:
            return dueAgain.contains(element)
        case nil:
            if newQuestionsLeft > 0 {
                newQuestionsLeft -= 1
                return true
            }
            if limitPosition == nil {
                limitPosition = position
                if let lastLimitPosition, position <= lastLimitPosition {
                    isLimitLifted = true
                }
            }
            return isLimitLifted
        }
    }
}
