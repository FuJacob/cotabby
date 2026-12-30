import ApplicationServices
import XCTest
@testable import Cotabby

/// Drives `NearbyFieldSearch` against a scripted host. Every question is a synchronous call into the
/// frontmost app in production, so the tests assert on how many were asked as well as on the field
/// found, and the search that took a full snapshot of every element is the reference for the latter.
@MainActor
final class NearbyFieldSearchTests: XCTestCase {
    private typealias Search = NearbyFieldSearch<Int>

    /// A scripted window of integer elements that records what it is asked.
    private final class ScriptedHost {
        private(set) var children: [Int: [Int]] = [:]
        private var parents: [Int: Int] = [:]
        var roles: [Int: String] = [:]
        /// Elements that list `AXEditable`, with their flag.
        var editableFlags: [Int: Bool] = [:]
        /// Elements whose full snapshot is a usable field.
        var fields: Set<Int> = []
        /// Elements that answer nothing, like an app busy past the messaging timeout.
        var silent: Set<Int> = []
        /// Hands out new handles for the children of this element every time they are listed.
        var renewsChildrenOf: Int?

        private(set) var calls: [String] = []
        private(set) var snapshots: [Int] = []

        func add(_ elements: [Int], role: String, to parent: Int, at index: Int? = nil) {
            children[parent, default: []].insert(contentsOf: elements, at: index ?? children[parent]?.count ?? 0)
            for element in elements {
                parents[element] = parent
                roles[element] = role
            }
        }

        func remove(_ element: Int, from parent: Int) {
            children[parent]?.removeAll { $0 == element }
        }

        func resetCounts() {
            calls = []
            snapshots = []
        }

        /// The element a renewed handle stands for.
        private func original(_ element: Int) -> Int { element % Self.renewalStep }
        private static let renewalStep = 1_000_000
        private var renewals = 0

        var host: Search.Host {
            Search.Host(
                role: { [unowned self] in
                    self.calls.append("role")
                    return self.silent.contains(self.original($0)) ? nil : self.roles[self.original($0)]
                },
                attributeNames: { [unowned self] in
                    self.calls.append("attributes")
                    guard !self.silent.contains(self.original($0)) else { return [] }
                    return self.editableFlags[self.original($0)] == nil ? ["AXRole"] : ["AXRole", "AXEditable"]
                },
                editableFlag: { [unowned self] in
                    self.calls.append("flag")
                    return self.editableFlags[self.original($0)]
                },
                parent: { [unowned self] in
                    self.calls.append("parent")
                    return self.parents[self.original($0)]
                },
                children: { [unowned self] in
                    self.calls.append("children")
                    let listed = self.children[self.original($0)] ?? []
                    guard self.renewsChildrenOf == self.original($0) else { return listed }
                    self.renewals += 1
                    return listed.map { $0 + self.renewals * Self.renewalStep }
                }
            )
        }

        func snapshot(_ element: Int) -> Int? {
            snapshots.append(original(element))
            return fields.contains(original(element)) ? original(element) : nil
        }

        /// The winner when every nearby element got a full snapshot, in the same order.
        func fieldFoundBySnapshottingEverything(around focused: Int) -> Int? {
            let ancestors = [parents[focused], parents[focused].flatMap { parents[$0] }].compactMap { $0 }
            let nearby = [focused] + ancestors
            return (nearby + nearby.flatMap { children[$0] ?? [] }).first { fields.contains($0) }
        }
    }

    @discardableResult
    private func poll(_ search: Search, around focused: Int, _ window: ScriptedHost) -> Int? {
        search.firstField(
            around: focused,
            focusedRole: window.roles[focused] ?? "Unknown",
            host: window.host,
            snapshot: { window.snapshot($0) }
        ).field
    }

    private static let group = 1, scrollArea = 2, outline = 3, detail = 4, scrollBar = 5
    private static let rows = Array(100..<140)

    /// The shape of System Settings: focus on an outline of 40 rows, in a scroll area beside a detail
    /// group. 44 elements around the focused one.
    private func sidebar() -> ScriptedHost {
        let window = ScriptedHost()
        window.roles[Self.group] = "AXSplitGroup"
        window.add([Self.scrollArea], role: "AXScrollArea", to: Self.group)
        window.add([Self.detail], role: "AXGroup", to: Self.group)
        window.add([Self.outline], role: "AXOutline", to: Self.scrollArea)
        window.add([Self.scrollBar], role: "AXScrollBar", to: Self.scrollArea)
        window.add(Self.rows, role: "AXRow", to: Self.outline)
        return window
    }

    // MARK: - Calls

    /// Before this search the same window cost 5 listing calls and a snapshot of about seven calls for
    /// each of 45 elements, on every poll.
    func test_sidebarOfFortyRows_asksTwoQuestionsPerElementOnceAndSnapshotsNothing() {
        let window = sidebar()
        let search = Search()

        XCTAssertNil(poll(search, around: Self.outline, window))
        XCTAssertEqual(window.snapshots, [])
        // The focused element's attributes, 5 listing calls, and role plus attributes of 44 elements.
        XCTAssertEqual(window.calls.count, 1 + 5 + 44 * 2)

        for _ in 0..<20 {
            window.resetCounts()
            XCTAssertNil(poll(search, around: Self.outline, window))
            XCTAssertEqual(window.snapshots, [])
            XCTAssertLessThanOrEqual(window.calls.count, 1 + 5 + Search.repeatQuestionsPerPoll * 2)
        }
    }

    func test_focusedTextField_costsNothingBeyondItsOwnSnapshot() {
        let window = sidebar()
        window.add([200], role: "AXTextField", to: Self.detail)
        window.fields = [200]
        let search = Search()

        for _ in 0..<3 {
            window.resetCounts()
            XCTAssertEqual(poll(search, around: 200, window), 200)
            XCTAssertEqual(window.calls, [])
            XCTAssertEqual(window.snapshots, [200])
        }
    }

    // MARK: - Fields found

    func test_findsTheFieldThatSnapshottingEverythingWouldFind() {
        /// Where the editor sits, and which element the host reports as focused.
        let cases: [(name: String, editorParent: Int, focused: Int)] = [
            ("inside the focused row", 100, 100),
            ("in the outline, beside the focused row", Self.outline, 100),
            ("in the scroll area, two levels above the focused row", Self.scrollArea, 100),
            ("beside the focused outline", Self.scrollArea, Self.outline),
            ("in the window whose focus is on itself", Self.group, Self.group)
        ]
        for (name, editorParent, focused) in cases {
            for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXWebArea", "AXGroup"] {
                let window = sidebar()
                window.add([200, 201], role: role, to: editorParent)
                if role == "AXGroup" {
                    window.editableFlags = [200: true, 201: true]
                }
                window.fields = [200, 201]
                let search = Search()

                XCTAssertEqual(window.fieldFoundBySnapshottingEverything(around: focused), 200, name)
                for _ in 0..<12 {
                    XCTAssertEqual(poll(search, around: focused, window), 200, "\(role) \(name)")
                }
            }
        }
    }

    func test_editableAncestorOfTheFocusedElementWins() {
        let window = sidebar()
        window.roles[Self.scrollArea] = "AXTextArea"
        window.fields = [Self.scrollArea]

        XCTAssertEqual(poll(Search(), around: Self.outline, window), Self.scrollArea)
    }

    /// Focus stays on the outline while an editor opens in it, long after its rows were ruled out.
    func test_editorThatAppearsUnderAnUnchangedFocusIsFoundOnTheNextPoll() {
        let window = sidebar()
        let search = Search()
        for _ in 0..<30 { poll(search, around: Self.outline, window) }

        window.add([200], role: "AXTextField", to: Self.outline)
        window.fields = [200]
        XCTAssertEqual(poll(search, around: Self.outline, window), 200)

        window.remove(200, from: Self.outline)
        XCTAssertNil(poll(search, around: Self.outline, window))
    }

    func test_elementThatTurnsIntoAFieldInPlaceIsFoundWithinOneRoundOfRepeats() {
        for row in [Self.rows.first!, Self.rows.last!] {
            let window = sidebar()
            let search = Search()
            for _ in 0..<7 { poll(search, around: Self.outline, window) }

            window.roles[row] = "AXTextField"
            window.fields = [row]
            let pollsForOneRound = 44 / Search.repeatQuestionsPerPoll + 1
            let found = (0..<pollsForOneRound).contains { _ in poll(search, around: Self.outline, window) == row }
            XCTAssertTrue(found, "row \(row)")
        }
    }

    func test_elementThatTurnsIntoAFieldInPlaceIsFoundAtOnceWhenFocusMoves() {
        let window = sidebar()
        let search = Search()
        for _ in 0..<7 { poll(search, around: Self.outline, window) }

        window.roles[Self.rows.last!] = "AXTextField"
        window.fields = [Self.rows.last!]
        XCTAssertEqual(poll(search, around: Self.rows.first!, window), Self.rows.last)
    }

    /// Moving through a long list must not spend every repeat on its first rows: one far down that
    /// turns into a field is still reached, without focus ever having to rest.
    func test_elementFarDownALongListIsFoundWhileFocusKeepsMoving() {
        let window = sidebar()
        let laterRows = Array(1_000..<1_250)
        window.add(laterRows, role: "AXRow", to: Self.outline)
        let search = Search()
        for turn in 0..<8 { poll(search, around: Self.rows[turn % 2], window) }

        window.roles[laterRows.last!] = "AXTextField"
        window.fields = [laterRows.last!]
        // 294 elements nearby, up to 100 of them asked again per move.
        let found = (0..<4).contains { poll(search, around: Self.rows[$0 % 2], window) == laterRows.last }
        XCTAssertTrue(found)
    }

    func test_focusedElementThatTurnsIntoAFieldIsFoundOnTheNextPoll() {
        let window = sidebar()
        let search = Search()
        for _ in 0..<30 { poll(search, around: Self.outline, window) }

        window.editableFlags[Self.outline] = true
        window.fields = [Self.outline]
        XCTAssertEqual(poll(search, around: Self.outline, window), Self.outline)
    }

    func test_elementThatDidNotAnswerIsAskedAgainOnTheNextPoll() {
        let window = sidebar()
        window.add([200], role: "AXTextField", to: Self.outline)
        window.fields = [200]
        window.silent = Set(Self.rows + [200])
        let search = Search()
        XCTAssertNil(poll(search, around: Self.outline, window))

        window.silent = []
        XCTAssertEqual(poll(search, around: Self.outline, window), 200)
    }

    // MARK: - The limit per poll

    func test_longList_isSearchedOverSeveralPollsAndItsFieldStaysFound() {
        let window = sidebar()
        window.add(Array(1_000..<1_250), role: "AXRow", to: Self.outline)
        window.add([200], role: "AXTextArea", to: Self.outline)
        window.add(Array(2_000..<2_300), role: "AXRow", to: Self.outline)
        window.fields = [200]
        let search = Search()

        var pollsUntilFound = 0
        while poll(search, around: Self.outline, window) != 200, pollsUntilFound < 10 {
            pollsUntilFound += 1
            XCTAssertLessThanOrEqual(window.calls.count, 6 + (Search.newQuestionsPerPoll + Search.repeatQuestionsPerPoll) * 2)
            window.resetCounts()
        }
        // The editor is the 293rd element nearby.
        XCTAssertEqual(pollsUntilFound, 2)
        for _ in 0..<40 {
            XCTAssertEqual(poll(search, around: Self.outline, window), 200)
        }
        // Rows inserted before a known editor do not hide it while they wait to be asked.
        window.add(Array(3_000..<3_400), role: "AXRow", to: Self.outline, at: 0)
        for _ in 0..<10 {
            XCTAssertEqual(poll(search, around: Self.outline, window), 200)
        }
    }

    /// Nothing can be remembered about a host whose handles change on every poll, so the limit must
    /// not keep the search from ever getting past its first hundred elements.
    func test_hostWithNewHandlesOnEveryPoll_isSearchedWhole() {
        let window = sidebar()
        window.add(Array(1_000..<1_250), role: "AXRow", to: Self.outline)
        window.add([200], role: "AXTextArea", to: Self.outline)
        window.fields = [200]
        window.renewsChildrenOf = Self.outline
        let search = Search()

        for _ in 0..<3 { poll(search, around: Self.outline, window) }
        for _ in 0..<20 {
            XCTAssertEqual(poll(search, around: Self.outline, window), 200)
        }
    }

    func test_elementsThatNeverAnswerDoNotHideAFieldPastTheLimit() {
        let window = sidebar()
        window.add(Array(1_000..<1_250), role: "AXRow", to: Self.outline)
        window.add([200], role: "AXTextArea", to: Self.outline)
        window.fields = [200]
        window.silent = Set(1_000..<1_250)
        let search = Search()

        for _ in 0..<3 { poll(search, around: Self.outline, window) }
        for _ in 0..<20 {
            XCTAssertEqual(poll(search, around: Self.outline, window), 200)
        }
    }

    // MARK: - Verdict

    /// The snapshot calls an element editable on `hasStrongEditabilitySignal` or `isEditableWebArea`.
    /// Whatever it could accept, the cheap verdict must let through.
    func test_verdictNeverRulesOutWhatTheSnapshotCouldAccept() {
        let roles = [
            "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXWebArea", "AXGroup", "AXRow", "AXCell",
            "AXOutline", "AXScrollArea", "AXWindow", "AXStaticText", "AXButton", "AXImage", "AXLink", "AXMenuItem", "Unknown"
        ]
        for role in roles {
            for flag in [nil, true, false] as [Bool?] {
                let couldBeEditable = AXHelper.hasStrongEditabilitySignal(
                    role: role, explicitEditableFlag: flag, isValueSettable: true
                ) || WebContentFieldDetector.isEditableWebArea(
                    role: role,
                    isFocusedElement: true,
                    bundleIdentifier: "com.apple.mail",
                    supportedAttributes: [
                        AXHelper.selectedTextMarkerRangeAttribute as String, HostMarkedTextPolicy.markedRangeAttribute
                    ]
                )
                let verdict = Search.verdict(
                    role: role,
                    attributeNames: { flag == nil ? ["AXRole"] : ["AXRole", "AXEditable"] },
                    editableFlag: { flag }
                )
                let canWin = couldBeEditable && !AXHelper.isKnownReadOnlyRole(role)
                XCTAssertEqual(verdict, canWin ? .mayBeField : .cannotBeField, "\(role) \(String(describing: flag))")
            }
        }
    }

    func test_verdictAsksNoMoreThanItNeeds() {
        func questions(role: String?, names: Set<String>, flag: Bool?) -> (verdict: Search.Verdict, asked: [String]) {
            var asked: [String] = []
            let verdict = Search.verdict(
                role: role,
                attributeNames: { asked.append("attributes"); return names },
                editableFlag: { asked.append("flag"); return flag }
            )
            return (verdict, asked)
        }

        XCTAssertEqual(questions(role: "AXTextArea", names: [], flag: nil).asked, [])
        XCTAssertEqual(questions(role: "AXStaticText", names: [], flag: nil).asked, [])
        XCTAssertEqual(questions(role: "AXRow", names: ["AXRole"], flag: nil).asked, ["attributes"])
        XCTAssertEqual(questions(role: "AXGroup", names: ["AXEditable"], flag: true).asked, ["attributes", "flag"])

        // A call that failed is no evidence against the element.
        XCTAssertEqual(questions(role: "AXRow", names: [], flag: nil).verdict, .unanswered)
        XCTAssertEqual(questions(role: "AXGroup", names: ["AXEditable"], flag: nil).verdict, .unanswered)
        XCTAssertEqual(questions(role: nil, names: ["AXRole"], flag: nil).verdict, .unanswered)
        XCTAssertEqual(questions(role: nil, names: ["AXEditable"], flag: true).verdict, .mayBeField)
    }
}
