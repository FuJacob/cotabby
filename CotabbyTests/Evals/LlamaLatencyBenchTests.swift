import Foundation
import XCTest
@testable import Cotabby

/// Per-keystroke latency benchmark for the local llama path, with production-sized prompts.
///
/// Why this exists next to `LlamaTypingSessionEvalTests`: those traces use one-line prompts with no
/// surrounding context, so every request is a handful of tokens and the KV cache can never miss.
/// Real requests carry a long field prefix, the text after the caret, screen OCR, the clipboard, and
/// history examples, and the latency a writer feels is dominated by how much of that prompt each
/// keystroke has to re-decode. This bench types realistic scenarios one character at a time through
/// the real focus-capture window, `SuggestionRequestFactory` and `LlamaRuntimeCore`, and attributes
/// every request's wall time to the prompt tokens it decoded versus reused.
///
/// In `testReportKeystrokeLatency` each keystroke waits for its suggestion to finish (a writer
/// pausing after every character), so the numbers are the settled time-to-ghost of the engine.
/// `testReportTypingThroughColdPrompt` covers what that hides: keys that keep arriving, each
/// cancelling the request before it, while a new field's prompt is still decoding. Focus polling,
/// the host-publish wait, debounce, and overlay drawing are outside the scope of both.
///
/// Run (Release, a real GGUF required):
/// ```
/// TEST_RUNNER_COTABBY_EVAL_MODEL_PATH=/abs/model.gguf xcodebuild test-without-building ... \
///   -only-testing:CotabbyTests/LlamaLatencyBenchTests
/// ```
/// after a `build-for-testing` with `SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) RUN_LLAMA_EVAL'`.
/// The JSON report lands in `build/eval/` unless `COTABBY_LATENCY_OUTPUT` names another path, and
/// `COTABBY_LATENCY_SCENARIOS` (comma-separated ids) narrows the run.
/// Main-actor isolated because it borrows `LlamaSuggestionEngine`'s request-to-options mapping;
/// generation itself runs synchronously on the calling thread, which is fine for a benchmark.
@MainActor
final class LlamaLatencyBenchTests: XCTestCase {
    func testReportKeystrokeLatency() throws {
        #if RUN_LLAMA_EVAL
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["COTABBY_EVAL_MODEL_PATH"], path.hasPrefix("/"),
              FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Set COTABBY_EVAL_MODEL_PATH to an absolute GGUF path to run the latency bench.")
        }
        let modelURL = URL(fileURLWithPath: path)
        let core = LlamaRuntimeCore()
        let loadStart = ContinuousClock.now
        // The shipping runtime configuration, so prompt budgets and KV capacity match the app.
        let runtimeDefaults = LlamaRuntimeConfiguration.default
        _ = try core.prepare(
            resolvedRuntime: ResolvedLlamaRuntime(modelFileURL: modelURL, modelDisplayName: modelURL.lastPathComponent),
            configuration: LlamaRuntimeConfiguration(
                runtimeDirectoryPath: nil, preferredModelNames: [],
                contextWindowTokens: runtimeDefaults.contextWindowTokens,
                batchSize: runtimeDefaults.batchSize,
                gpuLayerCount: runtimeDefaults.gpuLayerCount
            )
        )
        let loadMilliseconds = Self.milliseconds(loadStart.duration(to: .now))
        defer { core.shutdown() }

        let filter = environment["COTABBY_LATENCY_SCENARIOS"].flatMap { $0.isEmpty ? nil : Set($0.split(separator: ",").map(String.init)) }
        var reports: [LatencyBenchReport.Scenario] = []
        for scenario in LatencyBenchScenario.standard where filter?.contains(scenario.id) ?? true {
            reports.append(try run(scenario, core: core))
        }
        let report = LatencyBenchReport(
            modelFilename: modelURL.lastPathComponent,
            modelLoadMilliseconds: loadMilliseconds,
            scenarios: reports
        )
        print(report.rendered())
        // Same gitignored `build/eval/` home as the typing suite's report.
        let artifact = environment["COTABBY_LATENCY_OUTPUT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("build/eval/latency-bench-\(modelURL.lastPathComponent).json")
        try FileManager.default.createDirectory(
            at: artifact.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: artifact)
        print("Latency bench artifact: \(artifact.path)")
        #else
        throw XCTSkip("Pass SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) RUN_LLAMA_EVAL' to run the latency bench.")
        #endif
    }

    /// Focuses a field with nothing cached, then types at a fixed cadence without waiting. Every key
    /// cancels the request before it, as the coordinator's keystroke-time speculation does, so this
    /// shows whether a prompt that takes longer than one key to decode ever yields a suggestion.
    func testReportTypingThroughColdPrompt() async throws {
        #if RUN_LLAMA_EVAL
        guard let path = ProcessInfo.processInfo.environment["COTABBY_EVAL_MODEL_PATH"], path.hasPrefix("/"),
              FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Set COTABBY_EVAL_MODEL_PATH to an absolute GGUF path to run the latency bench.")
        }
        let modelURL = URL(fileURLWithPath: path)
        let core = LlamaRuntimeCore()
        _ = try core.prepare(
            resolvedRuntime: ResolvedLlamaRuntime(modelFileURL: modelURL, modelDisplayName: modelURL.lastPathComponent),
            configuration: .default
        )
        defer { core.shutdown() }
        var lines = ["Typing through a cold prompt — \(modelURL.lastPathComponent)",
                     "scenario        key(ms) | keys with text | first text(ms) | text after last key(ms)"]
        for scenario in LatencyBenchScenario.standard where ["chat-reply", "email-body", "long-doc-screen"].contains(scenario.id) {
            for interval in [120, 200] {
                var runs: [ColdTypingRun] = []
                for _ in 0 ..< 3 { runs.append(await typeThroughColdPrompt(scenario, core: core, intervalMilliseconds: interval)) }
                func median(_ value: (ColdTypingRun) -> Double?) -> String {
                    LatencyBenchReport.percentile(runs.compactMap(value), 0.5).map { String(format: "%.0f", $0) } ?? "never"
                }
                lines.append(
                    scenario.id.padding(toLength: 15, withPad: " ", startingAt: 0)
                    + " \(interval) | \(runs.map(\.keysWithText).reduce(0, +))/\(runs.map(\.keys).reduce(0, +))"
                    + " | \(median(\.firstTextMilliseconds)) | \(median(\.textAfterLastKeyMilliseconds))"
                )
            }
        }
        print(lines.joined(separator: "\n"))
        #else
        throw XCTSkip("Pass SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) RUN_LLAMA_EVAL' to run the latency bench.")
        #endif
    }

    /// Decode-only throughput: the same warm prompt generates 48 tokens with every early stop off,
    /// once with the shipping sampler chain and once greedy, so the per-token cost of CPU-side
    /// sampling over the full vocabulary can be separated from the model's own decode step.
    /// Opt in with `COTABBY_DECODE_MICROBENCH=1`.
    func testReportDecodeThroughput() throws {
        #if RUN_LLAMA_EVAL
        let environment = ProcessInfo.processInfo.environment
        guard environment["COTABBY_DECODE_MICROBENCH"] == "1",
              let path = environment["COTABBY_EVAL_MODEL_PATH"], path.hasPrefix("/") else {
            throw XCTSkip("Set COTABBY_DECODE_MICROBENCH=1 and COTABBY_EVAL_MODEL_PATH to run.")
        }
        let modelURL = URL(fileURLWithPath: path)
        let core = LlamaRuntimeCore()
        let runtimeDefaults = LlamaRuntimeConfiguration.default
        let batchSize = environment["COTABBY_BENCH_BATCH_SIZE"].flatMap(Int32.init) ?? runtimeDefaults.batchSize
        _ = try core.prepare(
            resolvedRuntime: ResolvedLlamaRuntime(modelFileURL: modelURL, modelDisplayName: modelURL.lastPathComponent),
            configuration: LlamaRuntimeConfiguration(
                runtimeDirectoryPath: nil, preferredModelNames: [],
                contextWindowTokens: runtimeDefaults.contextWindowTokens,
                batchSize: batchSize, gpuLayerCount: runtimeDefaults.gpuLayerCount
            )
        )
        defer { core.shutdown() }
        // Cold prefill: a reset cache decodes the whole prompt before the first token.
        var prefillLines: [String] = []
        for characters in [2_000, 6_000, 12_000] {
            let coldPrompt = LatencyBenchCorpus.document(characters: characters, seed: 4)
            var samples: [Double] = []
            for _ in 0 ..< 3 {
                core.resetPromptCache()
                let start = ContinuousClock.now
                try core.prefill(prompt: coldPrompt, options: LlamaGenerationOptions(
                    maxPredictionTokens: 1, temperature: 0, topK: 1, topP: 1, minP: 0, repetitionPenalty: 1
                ))
                samples.append(Self.milliseconds(start.duration(to: .now)))
            }
            let median = LatencyBenchReport.percentile(samples, 0.5) ?? 0
            let tokens = core.lastPromptTokenCount
            prefillLines.append("cold prefill \(tokens) tokens: \(Int(median)) ms (\(Int(Double(tokens) / median * 1_000)) tok/s)")
        }
        print("Prefill — batch \(batchSize)\n" + prefillLines.joined(separator: "\n"))
        let prompt = LatencyBenchCorpus.document(characters: 4_000, seed: 2) + "\n\nThe next thing we need to"
        let shipping = SuggestionConfiguration.standard
        func options(temperature: Double) -> LlamaGenerationOptions {
            var options = LlamaGenerationOptions(
                maxPredictionTokens: 48, temperature: temperature, topK: shipping.topK, topP: shipping.topP,
                minP: shipping.minP, repetitionPenalty: shipping.repetitionPenalty, seed: 7
            )
            options.sentenceStopMinimumTokens = 10_000
            options.stopAtArgmaxEOG = false
            return options
        }
        var lines: [String] = []
        for (label, temperature) in [("shipping", shipping.temperature), ("greedy", 0.0)] {
            var perToken: [Double] = []
            for _ in 0 ..< 6 {
                _ = try core.generate(prompt: prompt, options: options(temperature: temperature))
                let start = ContinuousClock.now
                _ = try core.generate(prompt: prompt, options: options(temperature: temperature))
                let elapsed = Self.milliseconds(start.duration(to: .now))
                let tokens = core.lastSampledTokenCount
                if tokens > 0 { perToken.append(elapsed / Double(tokens)) }
            }
            lines.append("\(label): \(String(format: "%.2f", LatencyBenchReport.percentile(perToken, 0.5) ?? 0)) ms/token (p50 of \(perToken.count) warm runs)")
        }
        print("Decode throughput — \(modelURL.lastPathComponent), prompt \(core.lastPromptTokenCount) tokens\n" + lines.joined(separator: "\n"))
        #else
        throw XCTSkip("Pass SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) RUN_LLAMA_EVAL' to run.")
        #endif
    }

    #if RUN_LLAMA_EVAL
    private struct ColdTypingRun {
        /// Keys whose request was superseded by a later key, and how many of them showed text first.
        let keys: Int
        let keysWithText: Int
        /// From the first key to the first text shown while still typing.
        let firstTextMilliseconds: Double?
        let textAfterLastKeyMilliseconds: Double?
    }

    /// One request's raw text and when each version arrived. Written on the decode thread; judged
    /// after the run, because the gates that decide what the app would show run on the main actor.
    private final class PartialLog: @unchecked Sendable {
        private let lock = NSLock()
        private var versions: [(text: String, isFinal: Bool, at: ContinuousClock.Instant)] = []

        func record(_ text: String, isFinal: Bool = false) {
            lock.withLock { versions.append((text, isFinal, .now)) }
        }

        /// When the app would first show this request's text: the first version to pass the
        /// normalizer and the seam guard, which holds back a first word until it is complete, plus
        /// what is left of the quiet window the coordinator waits after a letter inside a word
        /// (`TypingCadence`). A final result that arrives inside that window replaces the waiting
        /// partial, as `SuggestionCoordinator.apply` does, so a rejected one means nothing is shown.
        /// `cadence` holds the keys typed up to this request, timed from `start`.
        /// Drawing the text is not included.
        @MainActor func firstVisibleText(
            for request: SuggestionRequest, spellChecker: CurrentWordSpellChecker,
            cadence: TypingCadence, start: ContinuousClock.Instant
        ) -> ContinuousClock.Instant? {
            let knownWords = Set(WordCompletionFallback.referenceWords(
                precedingText: request.context.precedingText, trailingText: request.context.trailingText, glossary: ""
            ).map { $0.lowercased() })
            typealias Version = (text: String, isFinal: Bool, at: ContinuousClock.Instant)
            func isShowable(_ version: Version) -> Bool {
                let decision = CompletionSeamGuard.presentation(
                    precedingText: request.context.precedingText,
                    completion: SuggestionTextNormalizer.normalizeDetailed(version.text, for: request).text,
                    isFinal: version.isFinal,
                    spellingAssessment: { word in
                        guard !knownWords.contains(word.lowercased()), spellChecker.isTypo(word) else { return .known }
                        return spellChecker.bestCorrection(for: word) == nil ? .uncorrectableTypo : .correctableTypo
                    }
                )
                if case .show = decision { return true }
                return false
            }
            func afterQuietWindow(_ arrival: ContinuousClock.Instant) -> ContinuousClock.Instant {
                let delay = cadence.remainingDelay(
                    identityKey: LlamaLatencyBenchTests.cadenceFieldKey, precedingText: request.context.precedingText,
                    at: LlamaLatencyBenchTests.milliseconds(start.duration(to: arrival)) / 1_000
                )
                return arrival.advanced(by: .seconds(delay))
            }
            let recorded = lock.withLock { versions }
            guard let first = recorded.first(where: isShowable) else { return nil }
            let shownAt = afterQuietWindow(first.at)
            guard !first.isFinal, let final = recorded.last(where: \.isFinal), final.at < shownAt else { return shownAt }
            return isShowable(final) ? afterQuietWindow(final.at) : nil
        }
    }

    /// The bench types into one field, so any constant identifies it to `TypingCadence`.
    private nonisolated static let cadenceFieldKey: UInt64 = 1

    private func typeThroughColdPrompt(
        _ scenario: LatencyBenchScenario, core: LlamaRuntimeCore, intervalMilliseconds: Int
    ) async -> ColdTypingRun {
        core.resetPromptCache()
        let typed = Array(scenario.typedText.prefix(15))
        // Built up front so request construction does not disturb the typing cadence.
        let requests = (0 ... typed.count).map { index in
            let request = Self.request(
                for: scenario, documentPrecedingText: scenario.precedingText + String(typed[..<index]),
                generation: UInt64(index + 1)
            )
            return (request: request, options: LlamaSuggestionEngine.makeGenerationOptions(for: request))
        }
        let focused = requests[0]
        var operationID = UUID()
        let prewarmID = operationID
        var inFlight = Task.detached {
            _ = try? core.prefill(prompt: focused.request.prompt, options: focused.options, operationID: prewarmID)
        }
        // The first key follows the focus change closely enough to catch the prewarm mid-prompt.
        try? await Task.sleep(for: .milliseconds(60))

        let start = ContinuousClock.now
        var cadence = TypingCadence()
        // Each key keeps the rhythm as it was when its request started, as the app would read it.
        var keys: [(pressed: ContinuousClock.Instant, partials: PartialLog, cadence: TypingCadence)] = []
        for (index, keystroke) in requests.dropFirst().enumerated() {
            try? await Task.sleep(until: start.advanced(by: .milliseconds(intervalMilliseconds * index)), clock: .continuous)
            inFlight.cancel()
            core.abortInFlightGeneration(operationID: operationID)
            let partials = PartialLog()
            let pressed = ContinuousClock.now
            cadence.record(identityKey: Self.cadenceFieldKey, characters: String(typed[index]),
                           at: Self.milliseconds(start.duration(to: pressed)) / 1_000)
            keys.append((pressed, partials, cadence))
            let id = UUID()
            operationID = id
            inFlight = Task.detached {
                let output = try? core.generate(
                    prompt: keystroke.request.prompt, options: keystroke.options, operationID: id
                ) { partials.record($0) }
                if let output, !Task.isCancelled { partials.record(output.text, isFinal: true) }
            }
        }
        await inFlight.value
        let spellChecker = CurrentWordSpellChecker()
        let firstTexts = zip(keys, requests.dropFirst()).map {
            $0.partials.firstVisibleText(for: $1.request, spellChecker: spellChecker, cadence: $0.cadence, start: start)
        }
        // A decode step already running when the next key lands can still deliver a partial for the
        // superseded request, and text can still be waiting out the quiet window. The app drops both,
        // so neither counts as shown.
        let whileTyping = zip(firstTexts, keys.dropFirst()).compactMap { text, nextKey in
            text.flatMap { $0 < nextKey.pressed ? $0 : nil }
        }
        return ColdTypingRun(
            keys: keys.count - 1,
            keysWithText: whileTyping.count,
            firstTextMilliseconds: whileTyping.min().map { Self.milliseconds(start.duration(to: $0)) },
            textAfterLastKeyMilliseconds: keys.last.flatMap { last in
                firstTexts.last?.map { Self.milliseconds(last.pressed.duration(to: $0)) }
            }
        )
    }

    /// Types the scenario's text one character at a time. The first request is the field's cold
    /// prefill; every later one is what the writer waits for after a keystroke.
    private func run(_ scenario: LatencyBenchScenario, core: LlamaRuntimeCore) throws -> LatencyBenchReport.Scenario {
        core.resetPromptCache()
        var samples: [LatencyBenchReport.Sample] = []
        var previousPrompt = ""
        let typed = Array(scenario.typedText)
        for index in 0 ... typed.count {
            let preceding = scenario.precedingText + String(typed[..<index])
            let request = Self.request(for: scenario, documentPrecedingText: preceding, generation: UInt64(index + 1))
            let options = LlamaSuggestionEngine.makeGenerationOptions(for: request)
            let start = ContinuousClock.now
            var firstTextMilliseconds: Double?
            let output = try core.generate(prompt: request.prompt, options: options) { partial in
                guard firstTextMilliseconds == nil,
                      !SuggestionTextNormalizer.normalizeDetailed(partial, for: request).text.isEmpty else { return }
                firstTextMilliseconds = Self.milliseconds(start.duration(to: .now))
            }
            let total = Self.milliseconds(start.duration(to: .now))
            // Where this prompt first differs from the previous keystroke's: everything after it
            // had to be re-decoded, so a miss far from the caret names the section that moved.
            let firstChange = zip(previousPrompt, request.prompt).prefix { $0 == $1 }.count
            previousPrompt = request.prompt
            samples.append(.init(
                keystroke: index,
                promptCharacters: request.prompt.count,
                promptTokens: core.lastPromptTokenCount,
                reusedTokens: core.lastReusedPromptTokens,
                firstTextMilliseconds: firstTextMilliseconds,
                totalMilliseconds: total,
                completion: output.text,
                firstChangedCharacter: firstChange,
                changeExcerpt: String(request.prompt.dropFirst(max(0, firstChange - 30)).prefix(60))
            ))
        }
        return .init(id: scenario.id, summary: scenario.summary, samples: samples)
    }

    /// Builds the request from what focus capture would hand the pipeline for this field, not the
    /// whole document: the app never sees more than the caret window, whose front is the start of
    /// the prompt.
    private static func request(
        for scenario: LatencyBenchScenario, documentPrecedingText: String, generation: UInt64
    ) -> SuggestionRequest {
        let window = captured(preceding: documentPrecedingText, trailing: scenario.trailingText)
        return SuggestionRequestFactory.buildRequest(
            context: CotabbyTestFixtures.focusedInputContext(
                applicationName: scenario.applicationName,
                bundleIdentifier: scenario.bundleIdentifier,
                precedingText: window.preceding,
                trailingText: window.trailing,
                generation: generation
            ),
            settings: CotabbyTestFixtures.settingsSnapshot(
                selectedEngine: .llamaOpenSource,
                selectedWordCountPreset: SuggestionConfiguration.standard.defaultWordCountPreset,
                isClipboardContextEnabled: scenario.clipboard != nil,
                isSurfaceContextEnabled: true,
                isMultiLineEnabled: scenario.isMultiLine,
                streamSuggestionsWhileGenerating: true
            ),
            configuration: .standard,
            clipboardContext: scenario.clipboard,
            visualContextSummary: scenario.screen,
            historyExamples: scenario.historyExamples(documentPrecedingText)
        ).request
    }

    /// The production `AXStringForRange` capture (`FocusSnapshotResolver.windowedTextSelection`)
    /// run over the document, split back into the text before and after the caret.
    private static func captured(preceding: String, trailing: String) -> (preceding: String, trailing: String) {
        let document = (preceding + trailing) as NSString
        guard let window = FocusSnapshotResolver.windowedTextSelection(
            selection: NSRange(location: (preceding as NSString).length, length: 0),
            documentLength: document.length,
            contextWindow: FocusedInputSnapshot.textWindowUTF16,
            readRange: { document.substring(with: $0) }
        ) else {
            return (preceding, trailing)
        }
        let text = window.text as NSString
        return (text.substring(to: window.selection.location), text.substring(from: window.selection.location))
    }
    #endif

    fileprivate nonisolated static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1_000_000_000_000_000
    }
}

/// One realistic writing situation: what is already in the field and around it, and what is typed.
struct LatencyBenchScenario {
    let id: String
    let summary: String
    let applicationName: String
    let bundleIdentifier: String
    let precedingText: String
    let typedText: String
    var trailingText = ""
    var screen: String?
    var clipboard: String?
    var isMultiLine = true
    /// Models production retrieval cadence: `TypingHistoryStore` ranks once per block of whole
    /// words (`TypingHistoryQuery.stableText`) and keeps the examples already shown while they still
    /// rank, so the examples in the prompt change at most once per block. Keyed on completed words
    /// so the bench charges one example change per block, as the app intends.
    var historyPool: [String] = []

    func historyExamples(_ precedingText: String) -> [String] {
        guard !historyPool.isEmpty else { return [] }
        let completedWords = precedingText.last?.isWhitespace == true
            ? precedingText
            : String(precedingText[..<(precedingText.lastIndex(where: \.isWhitespace) ?? precedingText.startIndex)])
        let key = TypingHistoryQuery.stableText(from: completedWords)
        guard !key.isEmpty else { return [] }
        let seed = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return (0 ..< 2).map { historyPool[(seed + $0 * 7) % historyPool.count] }
    }

    static let standard: [LatencyBenchScenario] = [
        LatencyBenchScenario(
            id: "chat-reply",
            summary: "Short chat reply with a long thread on screen, clipboard, and history",
            applicationName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap",
            precedingText: "Hey Sam, ",
            typedText: "thanks for pulling the numbers together. I think we should move the launch",
            screen: LatencyBenchCorpus.chatThread,
            clipboard: "Q3 launch checklist: finalize pricing page, confirm support coverage, schedule the press briefing for the 14th.",
            isMultiLine: false,
            historyPool: LatencyBenchCorpus.historyPool
        ),
        LatencyBenchScenario(
            id: "email-body",
            summary: "Email body (~1.5k chars) with screen context and history",
            applicationName: "Mail", bundleIdentifier: "com.apple.mail",
            precedingText: LatencyBenchCorpus.document(characters: 1_500, seed: 3) + "\n\n",
            typedText: "Could you send me the updated schedule before our meeting on Thursday so",
            screen: String(LatencyBenchCorpus.chatThread.prefix(1_500)),
            historyPool: LatencyBenchCorpus.historyPool
        ),
        LatencyBenchScenario(
            id: "email-clipboard",
            summary: "Email reply with multi-line notes on the clipboard (relevance-distilled)",
            applicationName: "Mail", bundleIdentifier: "com.apple.mail",
            precedingText: "Hi Priya,\n\nThanks for the notes from today. ",
            typedText: "I agree the pricing page should launch before the support coverage is confirmed, and Thursday",
            clipboard: """
            Launch review notes
            - Pricing page copy needs a final pass from marketing
            - Support coverage for the weekend is still unconfirmed
            - Press briefing moved to Thursday at 10am
            - Vendor contract renewal is due at the end of the month
            - Dashboard numbers must match the board deck
            - Toronto pilot expansion planned for the fall
            """
        ),
        LatencyBenchScenario(
            id: "clip-and-screen",
            summary: "Long document with a copied block of short lines and screen context (the clipboard leads both)",
            applicationName: "Notes", bundleIdentifier: "com.apple.Notes",
            precedingText: LatencyBenchCorpus.document(characters: 6_000, seed: 9) + "\n\n",
            typedText: "My flight to Denver departs early, so meet me at the gate or find my seat",
            screen: LatencyBenchCorpus.chatThread,
            clipboard: """
            Flight to Denver
            UA 2217
            Departs 6:45
            Gate B22
            Seat 14C
            """
        ),
        LatencyBenchScenario(
            id: "long-document",
            summary: "Appending to a 30k-character document (the capture window is full)",
            applicationName: "Notes", bundleIdentifier: "com.apple.Notes",
            precedingText: LatencyBenchCorpus.document(characters: 30_000, seed: 11) + "\n\n",
            typedText: "The main risk for the next quarter is that the vendor contract renews before"
        ),
        LatencyBenchScenario(
            id: "long-doc-screen",
            summary: "Appending to a long document while screen context shares the token budget",
            applicationName: "Notes", bundleIdentifier: "com.apple.Notes",
            precedingText: LatencyBenchCorpus.document(characters: 30_000, seed: 13) + "\n\n",
            typedText: "We agreed to revisit the pricing page after the pilot, and the next step is",
            screen: LatencyBenchCorpus.chatThread
        ),
        LatencyBenchScenario(
            id: "mid-document",
            summary: "Editing in the middle of a document with text after the caret",
            applicationName: "TextEdit", bundleIdentifier: "com.apple.TextEdit",
            precedingText: LatencyBenchCorpus.document(characters: 4_000, seed: 5) + " ",
            typedText: "In addition, the support team asked whether we could extend",
            trailingText: " " + LatencyBenchCorpus.document(characters: 3_000, seed: 7)
        )
    ]
}

/// Deterministic synthetic prose. Varied sentences keep token counts realistic; content quality
/// is irrelevant to latency.
enum LatencyBenchCorpus {
    static let sentences = [
        "The team reviewed the quarterly plan and agreed to revisit the hiring targets next month.",
        "Customer feedback on the new onboarding flow has been mostly positive, with a few notes on pricing.",
        "We still need to confirm the venue for the offsite and book travel for the remote staff.",
        "Engineering estimates the migration will take three sprints if the API freeze holds.",
        "Marketing wants a short demo video before the conference, ideally under two minutes.",
        "Finance flagged that the cloud bill grew faster than usage, mostly from idle staging clusters.",
        "The design review surfaced two accessibility issues that should block the release.",
        "Support volume dropped after the help center update, but response times are still uneven.",
        "Legal approved the revised terms, so the partner agreement can go out this week.",
        "Please make sure the dashboard numbers match the board deck before Friday.",
        "Our retention cohort from March is outperforming the previous two quarters.",
        "The vendor promised a fix for the sync bug, although they have missed two deadlines already.",
        "I would like everyone to read the proposal and leave comments by the end of the day.",
        "Several customers asked for a way to export their history as a spreadsheet.",
        "The pilot in the Toronto office went well, and the managers want to expand it in the fall."
    ]

    static func document(characters: Int, seed: Int) -> String {
        var text = ""
        var index = seed
        var sentencesInParagraph = 0
        while text.count < characters {
            text += sentences[index % sentences.count]
            index = (index * 7 + 3) % sentences.count
            sentencesInParagraph += 1
            if sentencesInParagraph == 4 {
                text += "\n\n"
                sentencesInParagraph = 0
            } else {
                text += " "
            }
        }
        return String(text.prefix(characters)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let chatThread: String = (0 ..< 24).map { index in
        let names = ["Sam Rivera", "Priya Shah", "Jordan Lee", "Alex Kim"]
        return "\(names[index % names.count]) 10:\(String(format: "%02d", index * 2)) AM \(sentences[(index * 5 + 2) % sentences.count])"
    }.joined(separator: "\n")

    static let historyPool = [
        "Thanks for the quick turnaround, this looks great.",
        "Let me check with the team and get back to you by tomorrow.",
        "Can we push the sync to Thursday afternoon instead?",
        "I added a few comments in the doc, mostly small wording changes.",
        "Sounds good to me, let's ship it once QA signs off.",
        "Could you share the latest numbers before the meeting?",
        "I'm out on Friday, so please loop in Priya if anything comes up.",
        "Happy to help with the rollout plan if you need another pair of hands."
    ]
}

struct LatencyBenchReport: Codable {
    struct Sample: Codable {
        let keystroke: Int
        let promptCharacters: Int
        let promptTokens: Int
        let reusedTokens: Int
        let firstTextMilliseconds: Double?
        let totalMilliseconds: Double
        let completion: String
        /// Offset of the first character that differs from the previous keystroke's prompt.
        let firstChangedCharacter: Int
        let changeExcerpt: String

        var decodedPromptTokens: Int { promptTokens - reusedTokens }
    }

    struct Scenario: Codable {
        let id: String
        let summary: String
        let samples: [Sample]
    }

    let modelFilename: String
    let modelLoadMilliseconds: Double
    let scenarios: [Scenario]

    static func percentile(_ values: [Double], _ fraction: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((fraction * Double(sorted.count - 1)).rounded())
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }

    func rendered() -> String {
        func format(_ value: Double?) -> String { value.map { String(format: "%6.1f", $0) } ?? "     -" }
        var lines = ["Latency bench — \(modelFilename) (load \(Int(modelLoadMilliseconds)) ms)",
                     "Warm keystrokes only (the cold first request is reported separately).",
                     "scenario        cold(ms) | first-text p50  p95 | total p50   p95   max | decoded-tok p50 p95 | misses"]
        var allFirst: [Double] = [], allTotal: [Double] = []
        for scenario in scenarios {
            guard let cold = scenario.samples.first else { continue }
            let warm = scenario.samples.dropFirst()
            let first = warm.compactMap(\.firstTextMilliseconds)
            let total = warm.map(\.totalMilliseconds)
            let decoded = warm.map { Double($0.decodedPromptTokens) }
            // A "miss" re-decoded more than 64 prompt tokens for a one-character edit.
            let misses = warm.filter { $0.decodedPromptTokens > 64 }.count
            allFirst += first
            allTotal += total
            lines.append(
                scenario.id.padding(toLength: 15, withPad: " ", startingAt: 0)
                + " \(format(cold.totalMilliseconds)) | \(format(Self.percentile(first, 0.5))) \(format(Self.percentile(first, 0.95)))"
                + " | \(format(Self.percentile(total, 0.5))) \(format(Self.percentile(total, 0.95))) \(format(total.max()))"
                + " | \(format(Self.percentile(decoded, 0.5))) \(format(Self.percentile(decoded, 0.95)))"
                + " | \(misses)/\(warm.count)  (prompt \(cold.promptTokens) tok)"
            )
        }
        lines.append(
            "ALL             " + "      " + " | \(format(Self.percentile(allFirst, 0.5))) \(format(Self.percentile(allFirst, 0.95)))"
            + " | \(format(Self.percentile(allTotal, 0.5))) \(format(Self.percentile(allTotal, 0.95))) \(format(allTotal.max()))"
        )
        return lines.joined(separator: "\n")
    }
}
