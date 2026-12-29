import Foundation

/// What a retrieval looks for: the stable part of the text being written plus where it is written.
nonisolated struct TypingHistoryQuery: Equatable, Sendable {
    /// Words that characterize the current writing (see `TypingHistoryQuery.stableText`).
    let text: String
    let bundleIdentifier: String
    let domain: String?
    /// The live field text. A history entry that contains its tail is the same document (an older
    /// snapshot of this very field), and showing the model its own draft would only make it echo.
    let currentFieldText: String

    /// Builds the query text from the caret prefix, rounded down to a whole block of words.
    ///
    /// The llama runtime reuses its KV cache for the unchanged head of the prompt, and examples sit
    /// in that head. Querying on every keystroke would change the examples, and with them the cached
    /// prefix, on nearly every request. Rounding to blocks of `wordsPerBlock` words keeps the
    /// examples fixed while a few words are typed and refreshes them as the topic moves on.
    ///
    /// Short blocks apply until `laterWordsPerBlock` words so a brief message still gets examples
    /// early; after that the query moves in `laterWordsPerBlock` steps (8, 16, 24, 48, ...). Each
    /// step re-decodes the examples section and everything
    /// after it (~100 ms on a 4B-class model), so refreshing every 8 words throughout a long text
    /// was the most frequent cache miss left while typing.
    static func stableText(
        from precedingText: String, wordsPerBlock: Int = 8, laterWordsPerBlock: Int = 24, maxWords: Int = 48
    ) -> String {
        let words = precedingText.split(whereSeparator: \.isWhitespace)
        let step = max(wordsPerBlock, laterWordsPerBlock)
        let completeBlocks = words.count < step
            ? (words.count / wordsPerBlock) * wordsPerBlock
            : (words.count / step) * step
        guard completeBlocks > 0 else { return "" }
        let window = words[..<completeBlocks].suffix(maxWords)
        return window.joined(separator: " ")
    }
}

/// An immutable, searchable view of typing history for prompt examples.
///
/// Built off the main actor; queried synchronously on the main actor while a request is assembled,
/// so lookups must stay cheap. It is a plain inverted index with IDF weighting: a past text scores
/// by how many of the query's informative words it shares, with a boost for the same app or site.
/// No embeddings or model calls, so it is fast, deterministic, and testable.
///
/// Two layers. `base` is built from every record at once, which reads all of them (seconds for a
/// full history). `patched(adding:removing:)` puts a small layer of recently changed records on
/// top of an existing base without touching it: the base's documents for those records are masked
/// out and their new versions indexed on their own. A field switch then costs a few records'
/// worth of work instead of a rebuild of everything (measured 2026-12-02: full rebuilds of 15,000
/// records, 2.4 to 5.8 s each, every few seconds while switching fields). Word weights are
/// computed from both layers at query time, so a patched index scores exactly as a full rebuild of
/// the same records would.
nonisolated struct TypingHistoryIndex: Sendable {
    private struct Document: Sendable {
        let recordID: UUID
        let bundleIdentifier: String
        let domain: String?
        let text: String
    }

    /// One set of indexed documents and the postings that point into it.
    private struct Corpus: Sendable {
        var documents: [Document] = []
        var postings: [String: [Int32]] = [:]
        var documentByRecord: [UUID: Int32] = [:]

        init() {}

        init(records: [TypingHistoryRecord]) {
            // Only what the user typed becomes an example; the rest of the field is often someone
            // else's writing (a quoted email thread).
            for record in records {
                let text = record.typedText
                guard TypingHistoryIndex.hasAtLeastCharacters(text, TypingHistoryIndex.minimumDocumentCharacters) else {
                    continue
                }
                let index = Int32(documents.count)
                documents.append(Document(
                    recordID: record.id, bundleIdentifier: record.bundleIdentifier, domain: record.domain, text: text
                ))
                documentByRecord[record.id] = index
                for term in Set(TypingHistoryIndex.terms(in: text)) {
                    postings[term, default: []].append(index)
                }
            }
        }
    }

    /// Documents shorter than this rarely carry enough wording to be a useful example.
    private static let minimumDocumentCharacters = 40
    /// A match must share at least this much IDF weight with the query; below it, examples are
    /// coincidental and only add noise to the prompt.
    private static let minimumScore = 6.0
    private static let sameAppBoost = 1.3
    private static let sameDomainBoost = 1.6

    /// Built from every record; shared, never copied, by every patched index made from it.
    private let base: Corpus
    /// Versions of records that changed after `base` was built.
    private let overlay: Corpus
    /// Which base documents had their record change or go away since; those are never scored. One
    /// flag per base document rather than a set, because a lookup checks it for every match on the
    /// main actor. Empty when nothing is masked.
    private let isMasked: [Bool]
    private let maskedCount: Int
    /// For each word, how many masked base documents contain it, taken off its document frequency.
    private let maskedFrequency: [String: Int]

    init(records: [TypingHistoryRecord]) {
        base = Corpus(records: records)
        overlay = Corpus()
        isMasked = []
        maskedCount = 0
        maskedFrequency = [:]
    }

    private init(base: Corpus, overlay: Corpus, masked: Set<Int32>, maskedFrequency: [String: Int]) {
        self.base = base
        self.overlay = overlay
        var isMasked = masked.isEmpty ? [] : [Bool](repeating: false, count: base.documents.count)
        for documentID in masked { isMasked[Int(documentID)] = true }
        self.isMasked = isMasked
        maskedCount = masked.count
        self.maskedFrequency = maskedFrequency
    }

    /// This index's base with `adding` layered on top and every record in `removing` left out.
    ///
    /// Any layer from an earlier patch is replaced, not stacked: the caller passes every record
    /// that changed since the base was built, so the cost grows with that set, which the store keeps
    /// small by rebuilding the base once it grows. A record whose new version is in `adding` must
    /// also be in `removing`, or its base version would be found as well.
    func patched(adding: [TypingHistoryRecord], removing: Set<UUID>) -> TypingHistoryIndex {
        var masked = Set<Int32>()
        var maskedFrequency: [String: Int] = [:]
        for recordID in removing {
            guard let document = base.documentByRecord[recordID] else { continue }
            masked.insert(document)
            for term in Set(Self.terms(in: base.documents[Int(document)].text)) {
                maskedFrequency[term, default: 0] += 1
            }
        }
        return TypingHistoryIndex(
            base: base, overlay: Corpus(records: adding), masked: masked, maskedFrequency: maskedFrequency
        )
    }

    /// Documents that can match, across both layers.
    var documentCount: Int {
        base.documents.count - maskedCount + overlay.documents.count
    }

    /// Scored document IDs: base documents keep their own IDs, overlay documents follow them.
    private func document(_ id: Int32) -> Document {
        let baseCount = base.documents.count
        return Int(id) < baseCount ? base.documents[Int(id)] : overlay.documents[Int(id) - baseCount]
    }

    /// A ranked match: the passage that would be shown, and the whole past text it came from so it
    /// can be checked against the field as the field grows.
    struct Candidate: Equatable, Sendable {
        let documentText: String
        let passage: String
    }

    /// The best `limit` passages among `candidates` that are not another version of the field's
    /// own text, without repeats.
    ///
    /// Kept apart from `candidates(for:)` so a caller can rank once per block of words and still
    /// re-run this cheap check on every keystroke: the field's text grows inside a block, and a
    /// passage it now contains would only teach the model to echo the user's draft.
    static func examples(from candidates: [Candidate], currentFieldText: String, limit: Int = 2) -> [String] {
        let currentTail = tail(of: currentFieldText)
        var passages: [String] = []
        for candidate in candidates where passages.count < limit {
            if isSameDocument(candidate.documentText, currentText: currentFieldText, currentTail: currentTail) { continue }
            if passages.contains(candidate.passage) { continue }
            passages.append(candidate.passage)
        }
        return passages
    }

    /// Ranks past writing against the query and returns the best `maxCandidates` matches with their
    /// passages, best first. Earlier versions of the field's own text (the field already contains
    /// their opening, which stays true as it grows) are skipped here, so they never take a slot
    /// from a usable example. Whether the field's latest words appear in a match changes with
    /// every keystroke, so that half of the check is left to `examples(from:currentFieldText:limit:)`,
    /// which re-runs both halves on every request; a few spare candidates cover what it drops.
    func candidates(for query: TypingHistoryQuery, maxCandidates: Int = 6, maxCharacters: Int = 320) -> [Candidate] {
        let queryTerms = Set(Self.terms(in: query.text))
        guard !queryTerms.isEmpty, maxCandidates > 0 else { return [] }

        var candidates: [Candidate] = []
        for (documentID, _) in rankedDocuments(terms: queryTerms, query: query) {
            let text = document(documentID).text
            if Self.isEarlierVersion(text, of: query.currentFieldText) { continue }
            let passage = Self.bestPassage(in: text, terms: queryTerms, maxCharacters: maxCharacters)
            guard !passage.isEmpty else { continue }
            candidates.append(Candidate(documentText: text, passage: passage))
            if candidates.count == maxCandidates { break }
        }
        return candidates
    }

    /// Every document scoring at least `minimumScore` against the query, best first, with its
    /// score. Internal so tests can check that a patched index scores exactly as a full rebuild.
    func rankedMatches(for query: TypingHistoryQuery) -> [(text: String, score: Double)] {
        rankedDocuments(terms: Set(Self.terms(in: query.text)), query: query).map { (document($0.id).text, $0.score) }
    }

    /// The ranking behind both, by document ID. It runs on the main actor and a common word matches
    /// thousands of documents, so texts are only looked up for the few matches a caller reads.
    private func rankedDocuments(terms queryTerms: Set<String>, query: TypingHistoryQuery) -> [(id: Int32, score: Double)] {
        let count = Double(documentCount)
        let overlayOffset = Int32(base.documents.count)
        var scores: [Int32: Double] = [:]
        for term in queryTerms {
            let basePostings = base.postings[term] ?? []
            let overlayPostings = overlay.postings[term] ?? []
            let frequency = basePostings.count - maskedFrequency[term, default: 0] + overlayPostings.count
            guard frequency > 0 else { continue }
            // Smoothed IDF: every shared word counts at least 1, rarer words count more. Unsmoothed
            // log(N/df) drops to zero for a word in every document, which in a small history made
            // even a close match score nothing. Computed here rather than stored per word, because
            // a patch changes both N and the frequencies.
            let weight = log((count + 1) / Double(frequency)) + 1
            for documentID in basePostings where isMasked.isEmpty || !isMasked[Int(documentID)] {
                scores[documentID, default: 0] += weight
            }
            for documentID in overlayPostings {
                scores[overlayOffset + documentID, default: 0] += weight
            }
        }

        return scores
            .map { documentID, score -> (id: Int32, score: Double) in
                let document = document(documentID)
                var boosted = score
                if document.bundleIdentifier == query.bundleIdentifier { boosted *= Self.sameAppBoost }
                if let domain = query.domain, document.domain == domain { boosted *= Self.sameDomainBoost }
                return (documentID, boosted)
            }
            .filter { $0.score >= Self.minimumScore }
            .sorted { $0.score > $1.score }
    }

    /// The field's latest words, for spotting a history entry that already contains them.
    private static func tail(of currentText: String) -> String {
        String(currentText.suffix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when a history entry is another version of the text being typed: an earlier snapshot
    /// (the field now contains its opening) or a later one (it contains the field's latest words).
    private static func isSameDocument(_ text: String, currentText: String, currentTail: String) -> Bool {
        isEarlierVersion(text, of: currentText) || (currentTail.count >= 20 && text.contains(currentTail))
    }

    /// The field already contains this entry's opening: an earlier snapshot of the same writing.
    private static func isEarlierVersion(_ text: String, of currentText: String) -> Bool {
        let opening = String(text.prefix(60))
        return opening.count >= 20 && currentText.contains(opening)
    }

    // MARK: - Text helpers

    private static let stopWords: Set<String> = Set("""
    a an the and or but if then so to of in on at for with from by as is are was were be been being it its \
    this that these those i you he she we they me my your our their them us do does did not no yes can could \
    will would should have has had just also very more most some any all what which who when where why how \
    there here than too up out about into over after before again only own same other such each few both \
    one get got make made like well back still even way go going know think see want need please thanks \
    thank hi hello ok okay im dont ive ill let lets sure yeah
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Lowercased words of two or more letters or digits, minus stop words.
    ///
    /// Runs for every stored text on each rebuild, so it takes the scalar fast path when the text
    /// allows it (see `TypingHistoryTokenizer`) and the `Character` split otherwise; both give the
    /// same words.
    static func terms(in text: String) -> [String] {
        TypingHistoryTokenizer.lowercasedWords(in: text, minimumLength: 2, excluding: stopWords)
            ?? characterTerms(in: text)
    }

    /// The original split, for text whose graphemes span several scalars (combining marks, joined
    /// emoji, a capital dotted I that lowercases to two scalars).
    private static func characterTerms(in text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .filter { $0.count >= 2 }
            .map(String.init)
            .filter { !stopWords.contains($0) }
    }

    /// `text.count >= minimum` without counting every grapheme of a long text: at most `minimum`
    /// characters are walked, and a UTF-8 length below `minimum` (each character is at least one
    /// byte) answers without walking any.
    fileprivate static func hasAtLeastCharacters(_ text: String, _ minimum: Int) -> Bool {
        text.utf8.count >= minimum && text.index(text.startIndex, offsetBy: minimum, limitedBy: text.endIndex) != nil
    }

    /// Picks the sentence with the most query terms and grows it with its neighbors while it fits,
    /// so the example reads as the user's own sentence rather than a mid-word cut.
    private static func bestPassage(in text: String, terms: Set<String>, maxCharacters: Int) -> String {
        let sentences = splitSentences(text)
        guard !sentences.isEmpty else { return "" }
        let hits = sentences.map { sentence in Self.terms(in: sentence).filter(terms.contains).count }
        guard let best = hits.indices.max(by: { hits[$0] < hits[$1] }) else { return "" }

        var lower = best
        var upper = best
        var length = sentences[best].count
        while true {
            let canGrowDown = lower > 0 && length + sentences[lower - 1].count + 1 <= maxCharacters
            let canGrowUp = upper < sentences.count - 1 && length + sentences[upper + 1].count + 1 <= maxCharacters
            if canGrowUp, !canGrowDown || hits[upper + 1] >= hits[lower - 1] {
                upper += 1
                length += sentences[upper].count + 1
            } else if canGrowDown {
                lower -= 1
                length += sentences[lower].count + 1
            } else {
                break
            }
        }
        let passage = sentences[lower...upper].joined(separator: " ")
        guard passage.count > maxCharacters else { return passage }
        // One very long sentence: keep whole words up to the cap.
        var clipped = String(passage.prefix(maxCharacters))
        if let lastSpace = clipped.lastIndex(of: " ") {
            clipped = String(clipped[..<lastSpace])
        }
        return clipped
    }

    private static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        for character in text {
            if character.isNewline {
                appendTrimmed(current, to: &sentences)
                current = ""
                continue
            }
            current.append(character)
            if ".!?".contains(character) {
                appendTrimmed(current, to: &sentences)
                current = ""
            }
        }
        appendTrimmed(current, to: &sentences)
        return sentences
    }

    private static func appendTrimmed(_ sentence: String, to sentences: inout [String]) {
        let trimmed = sentence.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { sentences.append(trimmed) }
    }
}
