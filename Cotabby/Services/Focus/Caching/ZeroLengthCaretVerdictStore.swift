import CoreGraphics
import Foundation

/// Remembers, per field, whether its host's zero-length caret box is a line too high, so the
/// characters that prove it are asked about once a second at most instead of on every focus poll.
///
/// Only a proven shift is acted on. An honest field keeps the caller's line-query path, which can
/// still move the box onto the host's line; it is remembered only so that it is never asked again.
///
/// Only what characters testified is kept, and only until the next look is due. A field without a
/// witness gets no default verdict: assuming the usual AppKit fault would push the caret of every
/// healthy field one line down, so the caller keeps its line-query path there. An emptied field is
/// such a field too. It is still shifted, but the zoom may have changed since its text was measured,
/// and with it the caret's height; nothing is lost, because blank text gets no suggestion.
///
/// Several candidate elements can be resolved in one refresh, hence one entry per element, and within
/// it one per height the host reports for the caret: characters testify only about lines as tall as
/// their own (`ZeroLengthCaretClassifier.isSameLineHeight`), so what they said must not follow the caret
/// into a paragraph with another line height. Entries live for one focus session
/// (`FocusSessionScopedCache`), whose handful of candidates and line heights bounds their number.
/// Owned by `FocusSnapshotResolver`, which hands it to `AXTextGeometryResolver` for native fields only.
@MainActor
final class ZeroLengthCaretVerdictStore {
    /// How long a proven shift is used before looking again. The shift itself belongs to the host's
    /// code and does not change while the element lives, but the height scale follows a magnified
    /// view's zoom, which raises no focus change. The same second paces fields that settle nothing.
    static let refreshInterval: TimeInterval = 1

    private struct Entry {
        /// Nil while the characters asked about have settled nothing.
        let finding: ZeroLengthCaretFinding?
        /// Seconds since boot at the last look that cost calls.
        let lookedAt: TimeInterval
    }

    /// What each field's characters said, by the caret height they were asked about (`heightKey`).
    private let fields = FocusSessionScopedCache<[Int: Entry]>()
    /// Seconds since boot. Injected so tests can step time.
    private let uptime: () -> TimeInterval

    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    // Value-typed storage only; see `FieldStyleCache` for why the deinit is nonisolated.
    nonisolated deinit {}

    /// Whether this focus session has resolved the field before, noting it if not.
    ///
    /// `FocusTracker.capture` resolves a newly focused field, starts a focus session because the field
    /// is new, and resolves it again. A look taken the first time would be dropped with the old session
    /// and paid for twice in one click. So the caller leaves a field it has not met to the line queries,
    /// and the next poll looks once.
    func hasMet(elementKey: String, focusChangeSequence: UInt64) -> Bool {
        if fields.cachedValue(forKey: elementKey, focusChangeSequence: focusChangeSequence) != nil { return true }
        fields.store([:], forKey: elementKey, focusChangeSequence: focusChangeSequence)
        return false
    }

    /// The caret's real box for the host's zero-length answer, or nil when this field is not proven
    /// to be shifted.
    func correctedCaretBox(
        _ caretBox: CGRect,
        probe: ZeroLengthCaretProbe,
        elementKey: String,
        focusChangeSequence: UInt64
    ) -> CGRect? {
        // Asking about characters is pointless when the answer to correct is not a caret.
        guard ZeroLengthCaretClassifier.isCaretBox(caretBox) else { return nil }
        let height = Self.heightKey(caretBox)
        var entries = fields.cachedValue(forKey: elementKey, focusChangeSequence: focusChangeSequence) ?? [:]
        // An honest field has no height scale to follow, and honesty is the host's, not the line's: one
        // look lasts the focus session.
        if entries.values.contains(where: { $0.finding?.verdict == .honest }) { return nil }

        var entry: Entry
        if let known = entries[height], uptime() - known.lookedAt < Self.refreshInterval {
            entry = known
        } else if let latest = look(probe, for: caretBox) {
            entry = latest
        } else {
            return nil
        }
        var corrected: CGRect?
        if let finding = entry.finding, finding.verdict == .shifted {
            corrected = probe.correctedCaretBox(caretBox, finding: finding)
            // The line break before the caret did not confirm the box. That question costs a call, and
            // an unanswered one the whole messaging timeout, so the field is left alone until the next
            // look is due instead of being asked again on every poll.
            if corrected == nil { entry = Entry(finding: nil, lookedAt: uptime()) }
        }
        entries[height] = entry
        fields.store(entries, forKey: elementKey, focusChangeSequence: focusChangeSequence)
        return corrected
    }

    /// Asks the characters, or returns nil when there was none to ask. That costs nothing, so it is not
    /// remembered: the next poll may already have text.
    private func look(_ probe: ZeroLengthCaretProbe, for caretBox: CGRect) -> Entry? {
        let now = uptime()
        switch probe.run(for: caretBox) {
        case .witnessed(let finding):
            return Entry(finding: finding.verdict == .unknown ? nil : finding, lookedAt: now)
        case .noWitness(asked: false):
            return nil
        case .noWitness(asked: true), .declined:
            // What characters said before does not carry over. They may have stood on other lines or
            // at another zoom, and a finding kept without a fresh witness would never expire.
            return Entry(finding: nil, lookedAt: now)
        }
    }

    /// Tenths of a point: finer than any real difference between line heights, coarser than rounding.
    private static func heightKey(_ caretBox: CGRect) -> Int {
        Int((min(caretBox.height, 100_000) * 10).rounded())
    }
}
