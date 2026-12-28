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
/// Several candidate elements can be resolved in one refresh, hence one entry per element. Entries
/// live for one focus session (`FocusSessionScopedCache`), whose handful of candidates is the bound
/// on their number. Owned by `FocusSnapshotResolver`, which hands it to `AXTextGeometryResolver` for
/// native fields only.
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

    private let entries = FocusSessionScopedCache<Entry>()
    /// Seconds since boot. Injected so tests can step time.
    private let uptime: () -> TimeInterval

    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    // Value-typed storage only; see `FieldStyleCache` for why the deinit is nonisolated.
    nonisolated deinit {}

    /// The caret's real box for the host's zero-length answer, or nil when this field is not proven
    /// to be shifted.
    func correctedCaretBox(
        _ caretBox: CGRect,
        probe: ZeroLengthCaretProbe,
        elementKey: String,
        focusChangeSequence: UInt64
    ) -> CGRect? {
        // Asking about characters is pointless when the answer to correct is not a caret.
        guard ZeroLengthCaretClassifier.isCaretBox(caretBox),
              let finding = finding(probe: probe, elementKey: elementKey, focusChangeSequence: focusChangeSequence),
              finding.verdict == .shifted
        else {
            return nil
        }
        if let corrected = probe.correctedCaretBox(caretBox, finding: finding) { return corrected }
        // The line break before the caret did not confirm the box. That question costs a call, and an
        // unanswered one the whole messaging timeout, so the field is left alone until the next look
        // is due instead of being asked again on every poll.
        entries.store(
            Entry(finding: nil, lookedAt: uptime()), forKey: elementKey, focusChangeSequence: focusChangeSequence
        )
        return nil
    }

    private func finding(
        probe: ZeroLengthCaretProbe,
        elementKey: String,
        focusChangeSequence: UInt64
    ) -> ZeroLengthCaretFinding? {
        let now = uptime()
        let known = entries.cachedValue(forKey: elementKey, focusChangeSequence: focusChangeSequence)
        // An honest field has no height scale to follow, so one look lasts the focus session.
        if let known, known.finding?.verdict == .honest || now - known.lookedAt < Self.refreshInterval {
            return known.finding
        }

        let finding: ZeroLengthCaretFinding?
        switch probe.run() {
        case .witnessed(let latest):
            finding = latest.verdict == .unknown ? nil : latest
        case .noWitness(asked: false):
            // Nothing was asked, so nothing needs pacing: the next poll may already have text.
            return nil
        case .noWitness(asked: true), .declined:
            // What characters said before does not carry over. They may have stood on other lines or
            // at another zoom, and a finding kept without a fresh witness would never expire.
            finding = nil
        }
        entries.store(
            Entry(finding: finding, lookedAt: now), forKey: elementKey, focusChangeSequence: focusChangeSequence
        )
        return finding
    }
}
