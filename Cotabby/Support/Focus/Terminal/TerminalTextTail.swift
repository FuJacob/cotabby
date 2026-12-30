import Foundation

/// File overview:
/// Reads the end of a terminal's Accessibility text when the terminal does not say where it ends.
///
/// Ghostty reports its length in characters (`content.count`) but answers ranges in UTF-16 units
/// (`Range(range, in: content)`), so every emoji anywhere in the scrollback makes the reported length
/// fall short of the real end by one unit or more. Reading "the last N units before the reported
/// length" then silently loses the bottom of the screen, which is where the user types.
///
/// A range reaching past the end is answered with nothing, and so may be one that cuts a character in
/// two. The end is therefore found by asking: from the reported length forward, in steps that shrink
/// until not even one more character is there. Most screens hold no such characters, and there the
/// first question settles it.
///
/// Every question blocks the main actor until the terminal answers. A busy terminal does not, and each
/// question then takes the whole Accessibility timeout and comes back as empty as one past the end. So
/// an empty answer that took long ends the search, and all of it together has a time budget.
///
/// Pure: `TerminalCursorTracker` passes the reads and the clock in. Built once per measurement, never
/// per poll.
nonisolated struct TerminalTextTail: Equatable, Sendable {
    let text: String
    /// Where `text` lies in the terminal's whole text, in UTF-16 units; its upper bound is the end.
    let range: NSRange

    /// Whether `text` is everything the terminal holds, so its first line is not cut.
    var isComplete: Bool { range.location == 0 }

    /// A screen's worth of text: the caret's line and everything under it must lie inside.
    static let maximumLength = 16_384
    /// Bounds the round trips. Text that takes more of them gets no caret.
    static let maximumReads = 160
    /// Seconds for the whole search, counted before each question. One more can still be on its way.
    static let timeBudget: TimeInterval = 0.15
    /// An empty answer that took this long is a timeout (`AXHelper` allows 50 ms), not "past the end".
    static let noAnswerAfter: TimeInterval = 0.04
    /// Longest single character looked for (a family emoji is 11 units), so the end is not taken to be
    /// in front of one.
    private static let longestCharacter = 16
    private static let steps = [8192, 2048, 512, 128, 32]
    /// A step that would end inside an emoji is tried a little shorter as well.
    private static let shortenings = [0, 3, 7, 12]

    static func read(
        characterCount: Int, now: () -> TimeInterval, string: (NSRange) -> String?
    ) -> TerminalTextTail? {
        guard characterCount > 0 else { return nil }
        let deadline = now() + timeBudget
        var reads = 0
        var hasGivenUp = false
        func answer(_ range: NSRange) -> String? {
            let askedAt = now()
            guard !hasGivenUp, reads < maximumReads, askedAt < deadline else {
                hasGivenUp = true
                return nil
            }
            reads += 1
            let text = string(range)
            if text == nil, now() - askedAt >= noAnswerAfter { hasGivenUp = true }
            return text
        }
        func canRead(_ location: Int, _ length: Int) -> Bool {
            answer(NSRange(location: location, length: length)) != nil
        }

        // The reported length may itself fall inside an emoji: step back to the end of a character.
        guard let anchor = (max(1, characterCount - longestCharacter)...characterCount).reversed().first(where: { end in
            (1...min(3, end)).contains { canRead(end - $0, $0) }
        }) else { return nil }

        var end = anchor
        func advanceOneCharacter() -> Bool {
            guard let length = (1...longestCharacter).first(where: { canRead(end, $0) }) else { return false }
            end += length
            return true
        }
        var isBeforeEnd = advanceOneCharacter()
        while isBeforeEnd {
            for step in steps {
                while let jump = shortenings.first(where: { canRead(end, step - $0) }).map({ step - $0 }) { end += jump }
            }
            // Less than the smallest step is left, or every try ended inside an emoji: then go again.
            for _ in 0..<steps[steps.count - 1] where isBeforeEnd { isBeforeEnd = advanceOneCharacter() }
        }
        guard !hasGivenUp else { return nil }

        let start = max(0, end - maximumLength)
        for shift in 0...min(longestCharacter, end - start - 1) {
            let range = NSRange(location: start + shift, length: end - start - shift)
            if let text = answer(range) { return TerminalTextTail(text: text, range: range) }
        }
        return nil
    }
}
