@testable import Cotabby
import XCTest

/// Times a full rebuild of the typing-history search structures at the archive's real size.
///
/// The store rebuilds `TypingHistoryIndex` and `TypingHistoryPhrasePredictor` from every record
/// whenever history changes, and a full archive holds up to `TypingHistoryStore.maximumRecords`
/// texts of a few kilobytes each (a 54 MB archive was measured for 20,000 records). This builds a
/// synthetic corpus of that shape, mixing English, Dutch, Turkish, and German with the typography
/// real fields carry (curly quotes, non-breaking spaces, CRLF, emoji), and reports how long each
/// initializer takes. It then checks every record's words against the original `Character`
/// splitting, so the speed is never bought with different output.
///
/// Gated like the model evals: compile with
/// `SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) RUN_TYPING_HISTORY_BENCHMARK'` and quote
/// numbers from a Release build (`-configuration Release ENABLE_TESTABILITY=YES`), since Debug
/// inflates per-character Swift work several times over.
final class TypingHistorySearchBenchmarkTests: XCTestCase {
    func test_reportRebuildCostForAFullArchive() throws {
        #if RUN_TYPING_HISTORY_BENCHMARK
        let records = Self.syntheticRecords(count: 20_000, targetBytes: 2_500)
        let totalBytes = records.reduce(0) { $0 + $1.text.utf8.count }
        print("typing-history-benchmark records=\(records.count) bytes=\(totalBytes)")

        // Wall time and this thread's CPU time: on a busy machine the second is the steadier
        // measure of the work itself.
        let clock = ContinuousClock()
        var indexTimes: [(wall: Double, cpu: Double)] = []
        var phraseTimes: [(wall: Double, cpu: Double)] = []
        var index: TypingHistoryIndex?
        var phrases: TypingHistoryPhrasePredictor?
        for _ in 0..<5 {
            var wallStart = clock.now
            var cpuStart = Self.threadCPUMilliseconds()
            index = TypingHistoryIndex(records: records)
            indexTimes.append((Self.milliseconds(clock.now - wallStart), Self.threadCPUMilliseconds() - cpuStart))
            wallStart = clock.now
            cpuStart = Self.threadCPUMilliseconds()
            phrases = TypingHistoryPhrasePredictor(records: records)
            phraseTimes.append((Self.milliseconds(clock.now - wallStart), Self.threadCPUMilliseconds() - cpuStart))
        }
        func describe(_ times: [(wall: Double, cpu: Double)]) -> String {
            "wall_ms=\(times.map { Int($0.wall) }) cpu_ms=\(times.map { Int($0.cpu) })"
        }
        print("typing-history-benchmark index \(describe(indexTimes))")
        print("typing-history-benchmark phrases \(describe(phraseTimes))")
        XCTAssertNotNil(index)
        XCTAssertNotNil(phrases)

        // Same words as the original `Character` walks on every record of the archive.
        var fastPathTexts = 0
        for record in records {
            let text = record.typedText
            XCTAssertEqual(text, LegacyTypingHistorySplitting.typedText(record.text, typedLength: record.typedLength))
            XCTAssertEqual(TypingHistoryIndex.terms(in: text), LegacyTypingHistorySplitting.terms(in: text))
            XCTAssertEqual(TypingHistoryPhrasePredictor.tokens(in: text), LegacyTypingHistorySplitting.tokens(in: text))
            if TypingHistoryTokenizer.whitespaceTokens(in: text, newlineToken: "\n") != nil { fastPathTexts += 1 }
        }
        print("typing-history-benchmark fast_path_texts=\(fastPathTexts)/\(records.count)")
        #else
        throw XCTSkip("Pass SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) RUN_TYPING_HISTORY_BENCHMARK' to time a full rebuild.")
        #endif
    }

    // MARK: - Corpus

    private static let sentences: [String] = [
        "Thanks for the update, I will review the connector plan with the SOC team on Monday.",
        "Could you send me the latest version of the proposal before the steering group meets?",
        "The pilot with Sentinel is going well and the detections look stable today.",
        "Let me know if you have any questions, happy to walk through the dashboard migration.",
        "I’m out of office until Thursday – please reach out to Alex for anything urgent.",
        "We moved the call to 14:30\u{00A0}CET, the invite has the new Teams link.",
        "Bedankt voor je bericht, ik kom er morgen bij je op terug met de planning.",
        "Kun je de offerte nog één keer nakijken voordat we hem naar de klant sturen?",
        "Het overleg is verplaatst naar vrijdag, de agenda volgt nog.",
        "Merhaba, toplantıyı yarın saat onda yapabilir miyiz? İstanbul ofisi de katılacak.",
        "Iğdır ve Şanlıurfa ekipleri için güncel planı paylaştım, gözden geçirebilir misiniz?",
        "Teşekkürler, raporu ÇARŞAMBA gününe kadar tamamlayacağım.",
        "Vielen Dank für die schnelle Rückmeldung, ich schicke die Unterlagen heute Abend.",
        "Die Straße ist wegen Bauarbeiten gesperrt, wir treffen uns daher am Büro.",
        "Great news 🎉 the release shipped and the customer is happy! ❤️",
        "See you tomorrow 👍🏽 and thanks again for the help with the migration.",
        "Best regards,\r\nAlex",
        "Kind regards,\nAlex Morgan\nExample B.V."
    ]

    /// Deterministic pseudo-random records of about `targetBytes` each, with a typed length on most
    /// of them so `typedText` takes its prefix path as recorded fields do.
    static func syntheticRecords(count: Int, targetBytes: Int) -> [TypingHistoryRecord] {
        var generator = SplitMix64(seed: 0xC07A_BB1E)
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        return (0..<count).map { number in
            var text = "Topic \(number): "
            // A few texts carry an emoji ZWJ sequence, which the scalar fast path hands back to the
            // `Character` walk; the benchmark includes that cost at a plausible rate.
            if number % 20 == 0 { text += "👨‍👩‍👧 " }
            while text.utf8.count < targetBytes {
                text += sentences[Int(generator.next() % UInt64(sentences.count))]
                text += generator.next() % 5 == 0 ? "\n\n" : " "
            }
            let typedLength: Int? = generator.next() % 4 == 0 ? nil : text.count * 3 / 4
            return TypingHistoryRecord(
                id: UUID(), bundleIdentifier: number % 3 == 0 ? "com.apple.mail" : "com.tinyspeck.slackmacgap",
                domain: nil, createdAt: now, updatedAt: now, text: text, source: .recorded, typedLength: typedLength
            )
        }
    }

    private static func threadCPUMilliseconds() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) * 1_000 + Double(time.tv_nsec) / 1e6
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }
}

/// A seeded generator, so every benchmark run builds the same corpus.
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
