@testable import Cotabby
import XCTest

/// Pins that patching a full build with changed records (`patched(adding:removing:)`) answers the
/// way a full build of the same records does. The store relies on it: after the first build, a
/// field switch only patches, so any drift here would show up as examples or shortcuts that differ
/// from what the history really holds.
final class TypingHistoryPatchTests: XCTestCase {
    private let limits = TypingHistoryPhrasePredictor.Limits(maxWords: 12, allowsNewlines: false)

    private func record(_ text: String, id: UUID = UUID(), app: String = "com.microsoft.Outlook") -> TypingHistoryRecord {
        TypingHistoryRecord(
            id: id, bundleIdentifier: app, domain: nil,
            createdAt: Date(), updatedAt: Date(), text: text, source: .imported
        )
    }

    /// A deterministic corpus: each text draws words from a small vocabulary, so words repeat
    /// across documents and IDF weights matter, and carries a unique marker so texts never collide.
    private func corpus(count: Int, seed: UInt64) -> [TypingHistoryRecord] {
        let words = """
        contoso sentinel pilot soc connector rollout invoice budget quarter offsite lisbon review \
        deadline contract renewal onboarding dashboard alert playbook incident customer partner \
        meeting agenda summary roadmap migration cluster latency release
        """.split(separator: " ").map(String.init)
        var state = seed
        func next() -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33)
        }
        return (0..<count).map { index in
            let length = 8 + next() % 10
            let text = (0..<length).map { _ in words[next() % words.count] }.joined(separator: " ")
            return record("marker\(seed)x\(index) \(text).", app: index % 3 == 0 ? "com.apple.mail" : "com.microsoft.Outlook")
        }
    }

    private func assertSameRanking(
        _ patched: TypingHistoryIndex, _ full: TypingHistoryIndex, queries: [String], file: StaticString = #filePath, line: UInt = #line
    ) {
        for text in queries {
            let query = TypingHistoryQuery(text: text, bundleIdentifier: "com.microsoft.Outlook", domain: nil, currentFieldText: "")
            let patchedScores = Dictionary(uniqueKeysWithValues: patched.rankedMatches(for: query).map { ($0.text, $0.score) })
            let fullScores = Dictionary(uniqueKeysWithValues: full.rankedMatches(for: query).map { ($0.text, $0.score) })
            XCTAssertEqual(Set(patchedScores.keys), Set(fullScores.keys), "Matches for '\(text)'", file: file, line: line)
            for (document, score) in fullScores {
                XCTAssertEqual(patchedScores[document] ?? -1, score, accuracy: 1e-9, "Score for '\(text)'", file: file, line: line)
            }
        }
    }

    // MARK: - Index

    func test_patchedIndexScoresExactlyAsAFullBuildAfterAddsEditsAndRemovals() {
        var records = corpus(count: 200, seed: 7)
        let base = TypingHistoryIndex(records: records)
        let original = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })

        // Edit every 10th record, remove every 15th, and add 30 new ones.
        for index in stride(from: 0, to: records.count, by: 10) {
            records[index].text = "edited lisbon offsite review for the contoso pilot rollout, marker-edit\(index)."
        }
        let removedIDs = Set(stride(from: 0, to: records.count, by: 15).map { records[$0].id })
        records.removeAll { removedIDs.contains($0.id) }
        let added = corpus(count: 30, seed: 99)
        records.append(contentsOf: added)

        let changedIDs = removedIDs
            .union(records.filter { current in original[current.id].map { $0.text != current.text } ?? true }.map(\.id))
        let adding = records.filter { changedIDs.contains($0.id) }

        let patched = base.patched(adding: adding, removing: changedIDs)
        let full = TypingHistoryIndex(records: records)

        XCTAssertEqual(patched.documentCount, full.documentCount)
        assertSameRanking(patched, full, queries: [
            "lisbon offsite review contoso pilot",
            "sentinel soc connector rollout",
            "invoice budget quarter contract renewal",
            "cluster latency release migration roadmap"
        ])
    }

    func test_aSecondPatchReplacesTheFirstInsteadOfStacking() {
        let records = corpus(count: 50, seed: 3)
        let base = TypingHistoryIndex(records: records)
        let extra = record("A brand new note about the Lisbon offsite agenda and the Contoso pilot review.")

        let first = base.patched(adding: [extra], removing: [extra.id])
        let second = base.patched(adding: [extra], removing: [extra.id])
        XCTAssertEqual(first.documentCount, records.count + 1)
        XCTAssertEqual(second.documentCount, records.count + 1, "Patching again from the same base counts the record once")
        assertSameRanking(second, TypingHistoryIndex(records: records + [extra]), queries: ["lisbon offsite agenda contoso"])
    }

    // MARK: - Phrase predictor

    func test_patchedPredictorLearnsAPhraseFromNewRecords() {
        let baseRecords = Array(repeating: "Thanks again, please let me know if you have any questions.", count: 4).map { record($0) }
        let newRecords = Array(repeating: "Ping me before the Lisbon offsite starts.", count: 4).map { record($0) }

        let patched = TypingHistoryPhrasePredictor(records: baseRecords).patched(adding: newRecords, removing: [])
        let full = TypingHistoryPhrasePredictor(records: baseRecords + newRecords)

        let prompt = "Sure. Ping me before the "
        XCTAssertEqual(full.continuation(after: prompt, limits: limits), "Lisbon offsite starts.")
        XCTAssertEqual(patched.continuation(after: prompt, limits: limits), full.continuation(after: prompt, limits: limits))
        XCTAssertEqual(
            patched.continuation(after: "Sure, please let me know ", limits: limits),
            "if you have any questions.", "The base's own phrases still answer"
        )
    }

    func test_patchedPredictorForgetsAPhraseWhoseRecordsWereRemovedOrEdited() {
        let phrase = "Thanks again, please let me know if you have any questions."
        let baseRecords = Array(repeating: phrase, count: 4).map { record($0) }
        let base = TypingHistoryPhrasePredictor(records: baseRecords)
        let prompt = "Sure, please let me know "
        XCTAssertNotNil(base.continuation(after: prompt, limits: limits))

        // One removed, one edited to other wording: two of four left, below the three needed.
        var edited = baseRecords[1]
        edited.text = "Thanks again, see you on Monday at the office."
        let remaining = [edited, baseRecords[2], baseRecords[3]]
        let patched = base.patched(adding: [edited], removing: [baseRecords[0], baseRecords[1]])
        let full = TypingHistoryPhrasePredictor(records: remaining)

        XCTAssertNil(full.continuation(after: prompt, limits: limits))
        XCTAssertNil(patched.continuation(after: prompt, limits: limits))
        XCTAssertEqual(
            patched.continuation(after: "Thanks again, see you ", limits: limits),
            full.continuation(after: "Thanks again, see you ", limits: limits)
        )
    }

    func test_patchedPredictorMatchesAFullBuildAcrossAChangedCorpus() {
        let signOffs = [
            "Best regards, Robin", "Kind regards,\nAlex Morgan", "Talk soon and thanks for the quick reply."
        ]
        var records = (0..<40).map { index in
            record("Update \(index) on the Contoso pilot. \(signOffs[index % signOffs.count])")
        }
        let base = TypingHistoryPhrasePredictor(records: records)
        let original = records

        // Every fourth record edited to a different sign-off, every seventh removed, ten added.
        for index in stride(from: 0, to: records.count, by: 4) {
            records[index].text = "Update \(index) on the Contoso pilot. Speak tomorrow at the standup, cheers."
        }
        let removedIDs = Set(stride(from: 0, to: records.count, by: 7).map { records[$0].id })
        records.removeAll { removedIDs.contains($0.id) }
        let added = (0..<10).map { record("Follow-up \($0) on the Contoso pilot. Speak tomorrow at the standup, cheers.") }
        records.append(contentsOf: added)

        let changedIDs = Set(stride(from: 0, to: original.count, by: 4).map { original[$0].id }).union(removedIDs)
        let patched = base.patched(
            adding: records.filter { changedIDs.contains($0.id) } + added,
            removing: original.filter { changedIDs.contains($0.id) }
        )
        let full = TypingHistoryPhrasePredictor(records: records)

        for prompt in [
            "Thanks. Best ", "Thanks. Kind regards,\n", "Talk soon and ", "on the Contoso ",
            "Speak tomorrow at the ", "Thanks. Speak tomorrow "
        ] {
            XCTAssertEqual(
                patched.continuation(after: prompt, limits: limits),
                full.continuation(after: prompt, limits: limits),
                "Continuation after '\(prompt)'"
            )
        }

        // "9 on the" is in one record of the base, too rare for its tables, and in one added record.
        // The patched table cannot rule out earlier occurrences that ended differently, so it leaves
        // the answer to the model until the next full build.
        XCTAssertEqual(full.continuation(after: "Update 9 on the ", limits: limits), "Contoso pilot.")
        XCTAssertNil(patched.continuation(after: "Update 9 on the ", limits: limits))
    }

    /// The base drops a two-word context it saw fewer than five times without a trace. Four earlier
    /// "receipt." endings are such a context, so five new "invoice." ones are not a clear winner,
    /// and the patched table must not treat them as the only evidence there is.
    func test_patchedPredictorDoesNotOfferAPhraseThatDroppedBaseWordingCompetesWith() {
        let openers = ["kindly", "tomorrow", "just", "then", "also", "maybe", "today", "again", "soon"]
        let baseRecords = openers.prefix(4).map { record("\($0) please send receipt.") }
        let newRecords = openers.suffix(5).map { record("\($0) please send invoice.") }

        let patched = TypingHistoryPhrasePredictor(records: baseRecords).patched(adding: newRecords, removing: [])
        let full = TypingHistoryPhrasePredictor(records: baseRecords + newRecords)

        XCTAssertNil(full.continuation(after: "Could you please send ", limits: limits), "Five of nine is too close")
        XCTAssertNil(patched.continuation(after: "Could you please send ", limits: limits))
    }

    // MARK: - Randomized comparison

    /// Random adds, edits, and removals, patched over one base several times and compared with a
    /// full build of the same records each time. A handful of words makes almost every context
    /// repeat a few times, right around the counts where the tables decide, which hand-written
    /// examples rarely hit. The index must match exactly; the phrase table may stay silent or stop
    /// early, but may never offer anything a full build would not. Seeded, so a failure repeats.
    func test_randomPatchesNeverDisagreeWithAFullBuild() {
        var offeredByBoth = 0
        for seed in 0..<40 {
            var generator = SeededGenerator(state: UInt64(seed) &* 7_919 &+ 1)
            let vocabularySize = Int.random(in: 6...12, using: &generator)
            var records = (0..<Int.random(in: 5...50, using: &generator)).map { _ in
                record(Self.randomText(vocabularySize: vocabularySize, using: &generator))
            }
            let built = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            let baseIndex = TypingHistoryIndex(records: records)
            let basePhrases = TypingHistoryPhrasePredictor(records: records)
            var changed: Set<UUID> = []

            for _ in 0..<3 {
                for _ in 0..<Int.random(in: 1...10, using: &generator) {
                    let text = Self.randomText(vocabularySize: vocabularySize, using: &generator)
                    let choice = Int.random(in: 0..<4, using: &generator)
                    if choice < 2, let index = records.indices.randomElement(using: &generator) {
                        changed.insert(records[index].id)
                        if choice == 0 { records.remove(at: index) } else { records[index].text = text }
                    } else {
                        let added = record(text)
                        changed.insert(added.id)
                        records.append(added)
                    }
                }
                let adding = records.filter { changed.contains($0.id) }
                let index = baseIndex.patched(adding: adding, removing: changed)
                let phrases = basePhrases.patched(adding: adding, removing: changed.compactMap { built[$0] })
                let fullIndex = TypingHistoryIndex(records: records)
                let fullPhrases = TypingHistoryPhrasePredictor(records: records)

                XCTAssertEqual(index.documentCount, fullIndex.documentCount, "Seed \(seed)")
                assertSameRanking(index, fullIndex, queries: (0..<3).map { _ in
                    Self.randomText(vocabularySize: vocabularySize, using: &generator)
                })
                for prompt in Self.prompts(vocabularySize: vocabularySize) {
                    guard let offered = phrases.continuation(after: prompt, limits: limits) else { continue }
                    let expected = fullPhrases.continuation(after: prompt, limits: limits)
                    XCTAssertTrue(
                        expected?.hasPrefix(offered) == true,
                        "Seed \(seed), after '\(prompt)': patched '\(offered)', full '\(expected ?? "nothing")'"
                    )
                    offeredByBoth += 1
                }
            }
        }
        XCTAssertGreaterThan(offeredByBoth, 200, "The comparison has to see real offers to mean anything")
    }

    private static func randomText(vocabularySize: Int, using generator: inout SeededGenerator) -> String {
        var words = (0..<Int.random(in: 9...16, using: &generator)).map { _ in
            "word\(Int.random(in: 0..<vocabularySize, using: &generator))"
        }
        // A phrase common enough to be offered, and now and then a word the base may never have seen.
        if Bool.random(using: &generator) { words += ["word1", "word2", "word3", "word4"] }
        if Int.random(in: 0..<6, using: &generator) == 0 { words.append("fresh\(Int.random(in: 0..<3, using: &generator))") }
        // A number of its own keeps texts distinct, which `assertSameRanking` relies on.
        return words.joined(separator: " ") + " \(generator.next())"
    }

    /// Every pair of words before the caret, after a few different third words, whole and cut
    /// inside the next word.
    private static func prompts(vocabularySize: Int) -> [String] {
        (0..<vocabularySize).flatMap { second in
            (0..<vocabularySize).flatMap { third in
                [0, 1, second].map { "word\($0) word\(second) word\(third) " } + ["word\(second) word\(third) wo"]
            }
        }
    }
}

/// SplitMix64: a small generator with a fixed seed, so a randomized test repeats exactly.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
