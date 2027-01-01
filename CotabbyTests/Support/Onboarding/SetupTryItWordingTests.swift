import XCTest
@testable import Cotabby

@MainActor
final class SetupTryItWordingTests: XCTestCase {
    private let tab = SetupTryItKeys()
    private let doubleTap = SetupTryItKeys(
        shortcuts: .init(acceptWord: .defaultAcceptWord, acceptEntireSuggestion: .doubleTapOfAcceptWord)
    )
    private let onlyAll = SetupTryItKeys(
        shortcuts: .init(acceptWord: .unbound, acceptEntireSuggestion: .key(.defaultAcceptEntireSuggestion))
    )
    private let none = SetupTryItKeys(shortcuts: .init(acceptWord: .unbound, acceptEntireSuggestion: .unbound))

    func test_theTitleNamesTheKey() {
        XCTAssertEqual(title(.init(), tab), "Try it. Press Tab")
        XCTAssertEqual(title(.init(), onlyAll), "Try it. Press `")
        XCTAssertEqual(title(.init(), none), "Try it. Set a key first")
        XCTAssertEqual(title(accepted(), tab), "That's all there is to it")
        XCTAssertEqual(title(departed(), tab), "Try it. Press Tab")
        XCTAssertEqual(title(departed(), tab, .loadingModel), "Now it's your turn")
    }

    func test_whenSuggestionsAreReady() {
        XCTAssertEqual(line(.init(), tab), "Tab takes the next word. You can also type your own.")
        XCTAssertEqual(line(.init(), onlyAll), "` takes all of it. You can also type your own.")
        XCTAssertEqual(line(.init(), none), "No key accepts suggestions yet. Set one below.")
        XCTAssertEqual(line(finished(), tab), "Type anything. Tab takes the next word.")
    }

    func test_afterTheFirstWordTheLineNamesTheOtherKey() {
        XCTAssertEqual(line(accepted(), tab), "Keep pressing Tab, or press ` to take the rest at once.")
        XCTAssertEqual(line(accepted(), doubleTap), "Keep pressing Tab, or press it twice quickly to take the rest.")
        XCTAssertEqual(line(accepted(), tab, .notSetUp), "Keep pressing Tab, or press ` to take the rest at once.")
        XCTAssertEqual(line(accepted(), none), "Set a key below to keep going.")
    }

    func test_whileTheModelDownloads() {
        XCTAssertEqual(
            line(.init(), tab, .downloading(percent: 64)),
            "This one is a sample. Yours start when your model finishes downloading (64%)."
        )
        XCTAssertEqual(
            line(finished(), tab, .downloading(percent: nil)),
            "That was a sample. Yours start when your model finishes downloading."
        )
    }

    func test_everyReasonIsExplainedAndNothingIsPromised() {
        let waiting: [SetupReadiness] = [
            .downloading(percent: 1), .downloadPaused, .downloadFailed, .loadingModel, .connecting, .turnedOff,
            .paused, .lowPower, .needsAccessibility, .notSetUp, .trouble("Endpoint error")
        ]
        for readiness in waiting {
            let line = line(.init(), tab, readiness)
            XCTAssertTrue(line.hasPrefix("This one is a sample. "), line)
            XCTAssertGreaterThan(line.count, 35, line)
            XCTAssertLessThan(line.count, 100, line)
        }
    }

    func test_anEndpointIsMentioned() {
        XCTAssertEqual(
            SetupTryItWording.line(.init(), keys: tab, readiness: .ready, usesEndpoint: true),
            "Tab takes the next word. What you type here goes to your endpoint."
        )
    }

    func test_voiceOverHearsTheSuggestionAndTheKeys() {
        XCTAssertEqual(
            SetupTryItWording.spokenSuggestion(.init(), keys: tab),
            "Cotabby suggests: have the draft ready by Friday. Press Tab for the next word. Press ` for all of it."
        )
        XCTAssertTrue(
            SetupTryItWording.spokenSuggestion(.init(), keys: doubleTap).hasSuffix("Press Tab twice quickly for all of it.")
        )
        XCTAssertEqual(
            SetupTryItWording.spokenSuggestion(.init(), keys: none), "Cotabby suggests: have the draft ready by Friday."
        )
    }

    func test_phrasesAreCalledPhrases() {
        let phrases = SetupTryItKeys(granularity: .phrase)
        XCTAssertEqual(SetupTryItWording.acceptTitle(phrases), "Accept a phrase")
        XCTAssertEqual(line(.init(), phrases), "Tab takes the next phrase. You can also type your own.")
    }

    func test_theEndpointIsNamedWheneverTypingWouldReachIt() {
        let notice = "What you type here goes to your endpoint."
        for readiness in [SetupReadiness.ready, .connecting, .trouble("Endpoint refused the request")] {
            for keys in [tab, none] {
                for script in [SetupTryItScript(), departed()] {
                    XCTAssertTrue(
                        SetupTryItWording.line(script, keys: keys, readiness: readiness, usesEndpoint: true)
                            .hasSuffix(notice), "\(readiness)"
                    )
                }
            }
        }
        for readiness in [SetupReadiness.turnedOff, .paused, .notSetUp, .trouble("Endpoint error", isAsked: false)] {
            XCTAssertFalse(
                SetupTryItWording.line(departed(), keys: tab, readiness: readiness, usesEndpoint: true).contains(notice)
            )
        }
    }

    // MARK: - Helpers

    private func title(_ script: SetupTryItScript, _ keys: SetupTryItKeys, _ readiness: SetupReadiness = .ready) -> String {
        SetupTryItWording.title(script, keys: keys, readiness: readiness)
    }

    private func line(_ script: SetupTryItScript, _ keys: SetupTryItKeys, _ readiness: SetupReadiness = .ready) -> String {
        SetupTryItWording.line(script, keys: keys, readiness: readiness, usesEndpoint: false)
    }

    private func accepted() -> SetupTryItScript {
        var script = SetupTryItScript()
        _ = script.acceptNext(.word, at: 0, isRepeat: false, doubleTapTakesAll: false)
        return script
    }

    private func finished() -> SetupTryItScript {
        var script = SetupTryItScript()
        _ = script.acceptAll()
        return script
    }

    private func departed() -> SetupTryItScript {
        var script = SetupTryItScript()
        script.textChanged(to: "Hello")
        return script
    }
}
