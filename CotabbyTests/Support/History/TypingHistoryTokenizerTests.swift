@testable import Cotabby
import XCTest

/// Proves the scalar fast path in `TypingHistoryTokenizer` splits text exactly as the `Character`
/// walks it replaced, so faster rebuilds never change which examples or phrase shortcuts appear.
///
/// `LegacyTypingHistorySplitting` below is a verbatim copy of the original implementations, kept
/// here as the reference rather than reusing the production fallback, so a later edit to the
/// fallback cannot make the comparison agree with itself.
final class TypingHistoryTokenizerTests: XCTestCase {
    /// Real-world shapes the fast path must handle, and the edge cases it must hand back.
    private static let corpus: [String] = [
        "Thanks for the update, I'll review the connector plan with the SOC team on Monday.",
        "Let me know if you have ANY questions!! See you at 14:30 (CET) — or 15:00?",
        "I’m out of office until Thursday – reach out to “Alex” for anything urgent…",
        // Turkish: dotted and dotless i in both cases.
        "İstanbul İZMİR Iğdır ılık ISPARTA iyi akşamlar, ılgın İı Iı",
        "Teşekkürler, raporu ÇARŞAMBA gününe kadar tamamlayacağım. Görüşürüz!",
        "ıI iİ",
        // Dutch, including the ĳ ligature and accented capitals.
        "Bedankt voor je bericht, ik kom er morgen bij je op terug. Één ĲSSELMEER ĳs.",
        // German, with both sharp s forms.
        "Vielen Dank für die Rückmeldung. Die STRAẞE und die Straße sind gesperrt. Größe GRÖSSE",
        // Greek: Swift's lowercased() maps Σ to σ even at a word end.
        "ΟΔΟΣ ΟΔΟΣ. Καλημέρα ΣΑΣ",
        // Emoji: single scalars, a ZWJ family, a skin tone, a variation selector, a flag.
        "Great news 🎉 shipped 🚀 today",
        "Family 👨‍👩‍👧 photo, thumbs 👍🏽 up, love ❤️ it, from 🇳🇱 with ✓ and ☺",
        // Combining marks: decomposed é, and a mark right after a space.
        "Cafe\u{301} cre\u{300}me bru\u{302}le\u{301}e",
        "word \u{301}accent and e\u{301}",
        // CJK, kana, Hangul syllables, and decomposed Hangul jamo.
        "日本語のテキストと漢字、カタカナ。中文文本也是。",
        "한국어 텍스트입니다 그리고 \u{1100}\u{1161}\u{11A8} 자모",
        "ﾃｽﾄ ｶﾞｷﾞ ＦＵＬＬ　ｗｉｄｔｈ",
        // Digits and numeric forms.
        "Order 12345 costs €1.299,00 or ½ of 3² Ⅻ and ٣ ٤",
        // Whitespace and line breaks of every kind.
        "Best regards,\r\nAlex\r\n\r\nSent from my Mac",
        "tab\tseparated\tvalues\nnext\u{000B}line\u{000C}feed\u{0085}nel\u{2028}ls\u{2029}ps",
        "non\u{00A0}breaking narrow\u{202F}nbsp ideographic\u{3000}space em\u{2003}space",
        "zero\u{200B}width soft\u{00AD}hyphen bom\u{FEFF}mark joiner\u{200D}text nonjoiner\u{200C}text",
        // Scripts whose marks join graphemes: Devanagari, Arabic (with a Prepend number sign), Hebrew.
        "नमस्ते दुनिया क्षत्रिय",
        "مرحبا بالعالم \u{0600}١٢٣",
        "שָׁלוֹם עולם",
        "",
        " ",
        "\n\n\n",
        "a",
        "ab",
        "A1 b2 c33"
    ]

    // MARK: - Parity

    func test_termsMatchTheCharacterSplitOnRealWorldText() {
        for text in Self.corpus {
            XCTAssertEqual(TypingHistoryIndex.terms(in: text), LegacyTypingHistorySplitting.terms(in: text), text)
        }
    }

    func test_phraseTokensMatchTheCharacterSplitOnRealWorldText() {
        for text in Self.corpus {
            XCTAssertEqual(
                TypingHistoryPhrasePredictor.tokens(in: text), LegacyTypingHistorySplitting.tokens(in: text), text
            )
        }
    }

    /// Random mixes of the scalars most likely to break parity: case pairs that lowercase to two
    /// scalars, joiners, marks, line breaks, and the spaces between them.
    func test_randomMixesOfTrickyScalarsMatchTheCharacterSplit() {
        let pool: [String] = [
            "a", "Z", "İ", "ı", "I", "i", "ß", "ẞ", "Σ", "é", "e", "\u{301}", "\u{200D}", "\u{FE0F}", "👨", "👍",
            "🏽", "🇳", "🇱", "日", "한", "\u{1100}", "\u{1161}", "\r", "\n", "\r\n", " ", "\t", "\u{00A0}",
            "\u{2028}", "\u{0085}", ",", ".", "1", "½", "Ⅻ", "’", "—", "ĳ", "Ĳ", "\u{0600}", "क", "\u{093F}"
        ]
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<3_000 {
            let length = Int.random(in: 0...24, using: &generator)
            let text = (0..<length).map { _ in pool.randomElement(using: &generator)! }.joined()
            XCTAssertEqual(TypingHistoryIndex.terms(in: text), LegacyTypingHistorySplitting.terms(in: text), text.debugDescription)
            XCTAssertEqual(
                TypingHistoryPhrasePredictor.tokens(in: text), LegacyTypingHistorySplitting.tokens(in: text),
                text.debugDescription
            )
        }
    }

    // MARK: - The fast path's own guarantees

    /// Every scalar the fast path accepts behaves as the tokenizer assumes, which (with the
    /// grapheme-break rules) covers every sequence of accepted scalars: a lone scalar is a grapheme
    /// of its own beside letters, Hangul, and itself (CR LF aside); an attaching mark joins the
    /// grapheme before it exactly when that is not a control; and in context each one splits as the
    /// `Character` walk does.
    func test_everyAcceptedScalarStandsAloneAndSplitsLikeACharacter() {
        var accepted = 0
        for value in UInt32(0)...0x10FFFF {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let label = "U+\(String(value, radix: 16))"
            let alone = String(scalar)
            if TypingHistoryTokenizer.standsAlone(scalar) {
                accepted += 1
                XCTAssertFalse(TypingHistoryTokenizer.attachesToPrevious(scalar), label)
                if value != 0x0D {
                    XCTAssertEqual(("a" + alone).count, 2, label)
                    XCTAssertEqual((alone + "a").count, 2, label)
                    XCTAssertEqual((alone + alone).count, 2, label)
                    XCTAssertEqual(("한" + alone).count, 2, label)
                    XCTAssertEqual((alone + "한").count, 2, label)
                }
                XCTAssertEqual(
                    (alone + "\u{301}").count, TypingHistoryTokenizer.blocksAttachment(scalar) ? 2 : 1, label
                )
            } else if TypingHistoryTokenizer.attachesToPrevious(scalar) {
                accepted += 1
                XCTAssertEqual(("a" + alone).count, 1, label)
                XCTAssertEqual((alone + alone).count, 1, label)
                XCTAssertEqual((alone + "a").count, 2, label)
                XCTAssertEqual(("\n" + alone).count, 2, label)
            } else {
                XCTAssertFalse(TypingHistoryTokenizer.blocksAttachment(scalar), "\(label) is never accepted")
                continue
            }
            // `changesWhenLowercased` is trusted to skip the mapping lookup.
            if !scalar.properties.changesWhenLowercased {
                XCTAssertEqual(scalar.properties.lowercaseMapping, alone, label)
            }
            let texts = [
                "Ab\(alone)cD \(alone)\(alone) x\(alone)\ny \(alone)",
                "\(alone)\u{301}a \(alone)\u{301}\u{301}\t\u{301}\(alone)\r\n\u{301}b\(alone)\u{FE0F}",
                "İ\(alone)İ \(alone)\u{307}"
            ]
            for text in texts
            where TypingHistoryIndex.terms(in: text) != LegacyTypingHistorySplitting.terms(in: text)
                || TypingHistoryPhrasePredictor.tokens(in: text) != LegacyTypingHistorySplitting.tokens(in: text) {
                XCTFail("Split differs around \(label): \(text.debugDescription)")
            }
        }
        XCTAssertGreaterThan(accepted, 40_000)
    }

    func test_commonWritingTakesTheFastPath() {
        let fastTexts = [
            "Thanks for the update, I’ll review it on Monday.\r\nBest regards,\nAlex",
            "Teşekkürler, ılık bir gün. İstanbul ISPARTA",
            "Één ĳsje, alsjeblieft. Cafe\u{301}",
            "Größe und STRAẞE",
            "日本語のテキスト 한국어",
            "Great news 🎉 shipped 🚀 👍🏽 ❤️"
        ]
        for text in fastTexts {
            XCTAssertNotNil(TypingHistoryTokenizer.lowercasedWords(in: text, minimumLength: 2, excluding: []), text)
            XCTAssertNotNil(TypingHistoryTokenizer.whitespaceTokens(in: text, newlineToken: "\n"), text)
        }
    }

    /// The cases that stay on the `Character` path, so their output cannot change.
    func test_textThatCanJoinGraphemesFallsBackToTheCharacterPath() {
        for text in ["👨‍👩‍👧", "🇳🇱", "\u{1100}\u{1161}", "नमस्ते", "bom\u{FEFF}", "keycap 1\u{FE0F}\u{20E3}"] {
            XCTAssertNil(TypingHistoryTokenizer.lowercasedWords(in: text, minimumLength: 2, excluding: []), text)
            XCTAssertNil(TypingHistoryTokenizer.whitespaceTokens(in: text, newlineToken: "\n"), text)
        }
    }

    // MARK: - typedText

    func test_typedTextMatchesThePrefixRuleForEveryLength() {
        let texts = ["Hello world, this is typed.", "Café\r\nnext 👨‍👩‍👧 line", "İı ß 日本", ""]
        for text in texts {
            for typedLength in [nil] + (0...(text.count + 3)).map(Optional.some) {
                let record = TypingHistoryRecord(
                    id: UUID(), bundleIdentifier: "com.apple.mail", domain: nil, createdAt: Date(), updatedAt: Date(),
                    text: text, source: .recorded, typedLength: typedLength
                )
                XCTAssertEqual(record.typedText, LegacyTypingHistorySplitting.typedText(text, typedLength: typedLength))
            }
        }
    }
}

/// The original `Character`-based implementations, copied verbatim as the parity reference (also
/// used by `TypingHistorySearchBenchmarkTests` on its synthetic archive).
enum LegacyTypingHistorySplitting {
    private static let stopWords: Set<String> = Set("""
    a an the and or but if then so to of in on at for with from by as is are was were be been being it its \
    this that these those i you he she we they me my your our their them us do does did not no yes can could \
    will would should have has had just also very more most some any all what which who when where why how \
    there here than too up out about into over after before again only own same other such each few both \
    one get got make made like well back still even way go going know think see want need please thanks \
    thank hi hello ok okay im dont ive ill let lets sure yeah
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func terms(in text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .filter { $0.count >= 2 }
            .map(String.init)
            .filter { !stopWords.contains($0) }
    }

    static func tokens(in text: String) -> [String] {
        let newlineToken = "\n"
        var tokens: [String] = []
        var current = ""
        for character in text {
            if character.isNewline {
                if !current.isEmpty { tokens.append(current); current = "" }
                if tokens.last != newlineToken { tokens.append(newlineToken) }
            } else if character.isWhitespace {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    static func typedText(_ text: String, typedLength: Int?) -> String {
        guard let typedLength, typedLength < text.count else { return text }
        return String(text.prefix(typedLength))
    }
}
