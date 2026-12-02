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
        imperum sentinel pilot soc connector rollout invoice budget quarter offsite lisbon review \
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
            records[index].text = "edited lisbon offsite review for the imperum pilot rollout, marker-edit\(index)."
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
            "lisbon offsite review imperum pilot",
            "sentinel soc connector rollout",
            "invoice budget quarter contract renewal",
            "cluster latency release migration roadmap"
        ])
    }

    func test_aSecondPatchReplacesTheFirstInsteadOfStacking() {
        let records = corpus(count: 50, seed: 3)
        let base = TypingHistoryIndex(records: records)
        let extra = record("A brand new note about the Lisbon offsite agenda and the Imperum pilot review.")

        let first = base.patched(adding: [extra], removing: [extra.id])
        let second = base.patched(adding: [extra], removing: [extra.id])
        XCTAssertEqual(first.documentCount, records.count + 1)
        XCTAssertEqual(second.documentCount, records.count + 1, "Patching again from the same base counts the record once")
        assertSameRanking(second, TypingHistoryIndex(records: records + [extra]), queries: ["lisbon offsite agenda imperum"])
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
            "Best regards, Senad", "Kind regards,\nMarta Kowalczyk", "Talk soon and thanks for the quick reply."
        ]
        var records = (0..<40).map { index in
            record("Update \(index) on the Imperum pilot. \(signOffs[index % signOffs.count])")
        }
        let base = TypingHistoryPhrasePredictor(records: records)
        let original = records

        // Every fourth record edited to a different sign-off, every seventh removed, ten added.
        for index in stride(from: 0, to: records.count, by: 4) {
            records[index].text = "Update \(index) on the Imperum pilot. Speak tomorrow at the standup, cheers."
        }
        let removedIDs = Set(stride(from: 0, to: records.count, by: 7).map { records[$0].id })
        records.removeAll { removedIDs.contains($0.id) }
        let added = (0..<10).map { record("Follow-up \($0) on the Imperum pilot. Speak tomorrow at the standup, cheers.") }
        records.append(contentsOf: added)

        let changedIDs = Set(stride(from: 0, to: original.count, by: 4).map { original[$0].id }).union(removedIDs)
        let patched = base.patched(
            adding: records.filter { changedIDs.contains($0.id) } + added,
            removing: original.filter { changedIDs.contains($0.id) }
        )
        let full = TypingHistoryPhrasePredictor(records: records)

        for prompt in [
            "Thanks. Best ", "Thanks. Kind regards,\n", "Talk soon and ", "on the Imperum ",
            "Speak tomorrow at the ", "Thanks. Speak tomorrow ", "Update 9 on the "
        ] {
            XCTAssertEqual(
                patched.continuation(after: prompt, limits: limits),
                full.continuation(after: prompt, limits: limits),
                "Continuation after '\(prompt)'"
            )
        }
    }
}
