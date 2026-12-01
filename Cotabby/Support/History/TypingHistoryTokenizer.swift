import Foundation

/// Splits typing-history text into words on Unicode scalars, as a fast path for the
/// `Character`-based splitters in `TypingHistoryIndex` and `TypingHistoryPhrasePredictor`.
///
/// Why it exists: the store rebuilds the index and phrase table from every stored text (up to
/// `TypingHistoryStore.maximumRecords` texts of a few kilobytes each) whenever history changes.
/// Walking those texts `Character` by `Character` runs grapheme breaking at every position and
/// builds each word one `Character` append at a time; a sample of a live rebuild spent nearly all
/// its time in `Character.isWhitespace`/`isLetter`, `String.lowercased()`, and grapheme breaking.
/// Real writing is almost entirely made of scalars whose grapheme boundaries are known without
/// running the full algorithm, and for such text a scalar walk splits exactly where the
/// `Character` walk does, at a fraction of the cost.
///
/// The contract is exact parity with the originals, never "close enough": the words decide which
/// examples and phrase shortcuts the user sees. A text is handled here only when every scalar is
/// either one that never joins a neighbor (`standsAlone`) or a mark that always attaches to the
/// scalar before it (`attachesToPrevious`: combining accents, emoji variation selectors, skin
/// tones). Anything else (a zero-width joiner, a flag, a Hangul jamo, an Indic vowel sign) makes the
/// function return nil, and the caller runs its `Character`-based original for that one text.
/// `TypingHistoryTokenizerTests` proves the parity, including an exhaustive check of every scalar
/// this type accepts.
///
/// A caseless `enum` is a namespace: nothing here has state, so there is nothing to instantiate.
nonisolated enum TypingHistoryTokenizer {
    /// Whether `scalar` never joins a grapheme with any other scalar this type accepts, other than
    /// taking an `attachesToPrevious` mark after it.
    ///
    /// The ranges cover Latin (with Turkish, Dutch, and German letters), Greek, Cyrillic, Armenian,
    /// general punctuation and symbols (curly quotes, dashes, the non-breaking spaces), CJK, kana,
    /// precomposed Hangul syllables, fullwidth forms, and single-scalar emoji. They leave out every
    /// scalar whose grapheme-break property lets it join a neighbor on its own terms: ZWJ (U+200D),
    /// U+200C, Prepend, SpacingMark, Regional_Indicator, the Hangul L/V/T jamo, and the Extend marks
    /// not listed in `attachesToPrevious`. Two accepted scalars still join in one case, CR followed
    /// by LF; both are separators to every caller, so the split is unchanged. An emoji only joins
    /// another across a ZWJ, which is not accepted.
    static func standsAlone(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0000...0x02FF, 0x0370...0x0482, 0x048A...0x058F, 0x1E00...0x1FFF,
             0x2000...0x200B, 0x200E...0x20CF, 0x2100...0x2BFF,
             0x3000...0x3029, 0x3030...0x3098, 0x309B...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xAC00...0xD7A3, 0xFF01...0xFF9D, 0x1F300...0x1F3FA, 0x1F400...0x1FAFF:
            return true
        default:
            return false
        }
    }

    /// Marks with the grapheme-break property Extend: each joins the grapheme before it, unless that
    /// grapheme is a control (see `blocksAttachment`) or there is none, in which case the mark
    /// starts a grapheme of its own.
    ///
    /// U+0300-036F are the combining diacritics: a decomposed "é", and the U+0307 that a capital
    /// dotted "İ" lowercases to after its "i". U+FE00-FE0F are variation selectors ("❤️" is U+2764
    /// U+FE0F) and U+1F3FB-1F3FF the emoji skin tones ("👍🏽").
    static func attachesToPrevious(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0300...0x036F, 0xFE00...0xFE0F, 0x1F3FB...0x1F3FF:
            return true
        default:
            return false
        }
    }

    /// The accepted scalars with the grapheme-break property Control, CR, or LF: no mark attaches
    /// to them (grapheme rules GB4 and GB5). The C0 and C1 controls (tab and line breaks among
    /// them), the soft hyphen, and the invisible format characters of General Punctuation.
    static func blocksAttachment(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F, 0xAD, 0x200B, 0x200E, 0x200F, 0x2028...0x202E, 0x2060...0x206F:
            return true
        default:
            return false
        }
    }

    /// The same words as `text.lowercased().split { !($0.isLetter || $0.isNumber) }`, keeping those
    /// of at least `minimumLength` characters that are not in `excluded`; nil when `text` needs the
    /// `Character` path.
    ///
    /// `String.lowercased()` maps each scalar on its own through its full lowercase mapping (no
    /// context rules such as Greek final sigma), so lowercasing scalar by scalar here gives the same
    /// text, and the graphemes are those of the *lowercased* scalars: "İ" becomes "i" plus U+0307,
    /// one `Character` that counts once toward `minimumLength`. `Character.isLetter` and `isNumber`
    /// read a grapheme's first scalar, so an attached mark only extends the word or separator it
    /// joins.
    static func lowercasedWords(in text: String, minimumLength: Int, excluding excluded: Set<String>) -> [String]? {
        var builder = WordBuilder(minimumLength: minimumLength, excluded: excluded)
        for scalar in text.unicodeScalars {
            if scalar.isASCII {
                // ASCII needs no table lookups: only A-Z change case, only letters and digits are
                // alphabetic or numeric, and every ASCII control blocks attachment.
                var byte = UInt8(truncatingIfNeeded: scalar.value)
                if byte >= 0x41, byte <= 0x5A { byte += 0x20 }
                if (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39) {
                    builder.appendASCIIWordByte(byte)
                } else {
                    builder.endWord(blocksAttachment: byte < 0x20 || byte == 0x7F)
                }
                continue
            }
            guard standsAlone(scalar) || attachesToPrevious(scalar) else { return nil }
            let properties = scalar.properties
            // `changesWhenLowercased` is a flag lookup; only scalars it marks pay for the mapping
            // string. The tests confirm every unmarked accepted scalar maps to itself.
            guard properties.changesWhenLowercased else {
                builder.consume(scalar)
                continue
            }
            for lowered in properties.lowercaseMapping.unicodeScalars {
                guard standsAlone(lowered) || attachesToPrevious(lowered) else { return nil }
                builder.consume(lowered)
            }
        }
        builder.endWord(blocksAttachment: true)
        return builder.words
    }

    /// The same tokens as `TypingHistoryPhrasePredictor`'s `Character` walk: runs of anything but
    /// whitespace, with each line break (or run of them) as one `newlineToken`; nil when `text`
    /// needs the `Character` path.
    ///
    /// `Character.isNewline` is true for U+000A-000D, U+0085, U+2028, and U+2029, and a CR LF pair
    /// is one `Character`; here it is two newline scalars, and the second adds nothing because a
    /// newline token never follows another. A mark joins the token or the space before it, or,
    /// after a tab or line break, starts a token (it is not whitespace). Tokens are sliced from
    /// `text` rather than built a character at a time.
    static func whitespaceTokens(in text: String, newlineToken: String) -> [String]? {
        let scalars = text.unicodeScalars
        var tokens: [String] = []
        var tokenStart: String.UnicodeScalarView.Index?
        // Whether a mark here would join the previous grapheme: false at the start and after a
        // control (tab, line breaks).
        var markAttaches = false
        var index = scalars.startIndex
        while index != scalars.endIndex {
            guard let kind = tokenKind(of: scalars[index], markAttaches: &markAttaches) else { return nil }
            switch kind {
            case .tokenCharacter:
                if tokenStart == nil { tokenStart = index }
            case .attachedMark:
                // Extends the token or the space it joined; a space is dropped along with it.
                break
            case .space, .newline:
                if let start = tokenStart {
                    tokens.append(String(scalars[start..<index]))
                    tokenStart = nil
                }
                if kind == .newline, tokens.last != newlineToken { tokens.append(newlineToken) }
            }
            scalars.formIndex(after: &index)
        }
        if let start = tokenStart { tokens.append(String(scalars[start..<scalars.endIndex])) }
        return tokens
    }

    private enum TokenScalarKind {
        case tokenCharacter
        case attachedMark
        case space
        case newline
    }

    /// What one scalar is to the token walk, updating whether a mark could attach after it; nil
    /// for a scalar this fast path does not accept.
    private static func tokenKind(of scalar: Unicode.Scalar, markAttaches: inout Bool) -> TokenScalarKind? {
        if scalar.isASCII {
            let value = scalar.value
            markAttaches = value >= 0x20 && value != 0x7F
            if value >= 0x0A && value <= 0x0D { return .newline }
            return value == 0x20 || value == 0x09 ? .space : .tokenCharacter
        }
        if attachesToPrevious(scalar) {
            // Starting its own grapheme (after a control or at the start), a mark is a
            // non-whitespace character.
            defer { markAttaches = true }
            return markAttaches ? .attachedMark : .tokenCharacter
        }
        guard standsAlone(scalar) else { return nil }
        markAttaches = !blocksAttachment(scalar)
        switch scalar.value {
        case 0x85, 0x2028, 0x2029: return .newline
        default: return scalar.properties.isWhitespace ? .space : .tokenCharacter
        }
    }

    /// Collects one word's UTF-8 bytes in a reused buffer and makes a `String` only for a word that
    /// is kept, so short and excluded words cost no allocation. Also tracks whether the grapheme
    /// just ended can take an attached mark, and whether that grapheme belongs to the word.
    private struct WordBuilder {
        let minimumLength: Int
        let excluded: Set<String>
        var words: [String] = []
        private var bytes: [UInt8] = []
        /// Graphemes in the current word.
        private var length = 0
        /// Whether the previous grapheme was part of the current word, so a mark joining it joins
        /// the word too.
        private var previousIsWord = false
        /// Whether a mark would join the previous grapheme: false at the start and after a control.
        private var markAttaches = false

        init(minimumLength: Int, excluded: Set<String>) {
            self.minimumLength = minimumLength
            self.excluded = excluded
            bytes.reserveCapacity(64)
        }

        mutating func appendASCIIWordByte(_ byte: UInt8) {
            bytes.append(byte)
            length += 1
            previousIsWord = true
            markAttaches = true
        }

        /// Takes one lowercased non-ASCII scalar that `standsAlone` or `attachesToPrevious`.
        mutating func consume(_ scalar: Unicode.Scalar) {
            if attachesToPrevious(scalar), markAttaches {
                // Same grapheme as the previous scalar: a word stays a word (its length unchanged),
                // a separator stays a separator.
                if previousIsWord { for byte in scalar.utf8 { bytes.append(byte) } }
                return
            }
            // A grapheme of its own: a lone scalar, or a mark after a control or at the start.
            let properties = scalar.properties
            guard properties.isAlphabetic || properties.numericType != nil else {
                endWord(blocksAttachment: blocksAttachment(scalar))
                return
            }
            for byte in scalar.utf8 { bytes.append(byte) }
            length += 1
            previousIsWord = true
            markAttaches = true
        }

        /// A separator grapheme ends the current word.
        mutating func endWord(blocksAttachment: Bool) {
            previousIsWord = false
            markAttaches = !blocksAttachment
            defer {
                bytes.removeAll(keepingCapacity: true)
                length = 0
            }
            guard length >= minimumLength else { return }
            // The bytes were encoded from whole scalars, so they are valid UTF-8 and decoding them
            // cannot repair anything.
            // swiftlint:disable:next optional_data_string_conversion
            let word = String(decoding: bytes, as: UTF8.self)
            if !excluded.contains(word) { words.append(word) }
        }
    }
}
