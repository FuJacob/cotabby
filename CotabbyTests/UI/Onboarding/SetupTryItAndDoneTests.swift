import AppKit
import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class SetupTryItAndDoneTests: XCTestCase {
    // MARK: - The field

    func test_theFieldIsOnlyOpenToCotabbyAfterTheScript() throws {
        let view = makeField()
        XCTAssertEqual(view.accessibilityIdentifier(), SetupTryItTextView.sampleIdentifier)
        XCTAssertTrue(view.handleKey(try tab()))
        XCTAssertEqual(view.string, "Thanks for the update. I'll have")
        XCTAssertNotEqual(view.accessibilityIdentifier(), ContextLivePreview.accessibilityIdentifier)
        XCTAssertTrue(view.handleKey(try key("`", code: 50)))
        XCTAssertEqual(view.string, "Thanks for the update. I'll have the draft ready by Friday")
        XCTAssertEqual(view.accessibilityIdentifier(), ContextLivePreview.accessibilityIdentifier)
    }

    func test_typingSomethingElseHandsTheFieldOver() {
        let view = makeField()
        var reported: SetupTryItScript?
        view.onScriptChange = { reported = $0 }
        view.insertText("x", replacementRange: view.selectedRange())
        XCTAssertEqual(reported?.hasDeparted, true)
        XCTAssertEqual(view.accessibilityIdentifier(), ContextLivePreview.accessibilityIdentifier)
    }

    func test_typingTheSuggestionKeepsTheScript() {
        let view = makeField()
        view.insertText(" ", replacementRange: view.selectedRange())
        XCTAssertTrue(view.script.isRunning)
        XCTAssertEqual(view.script.remaining, "have the draft ready by Friday")
    }

    func test_theSampleIsOnlyAcceptedAtTheEndOfTheText() throws {
        let view = makeField()
        let before = view.string
        view.setSelectedRange(NSRange(location: 2, length: 3))
        XCTAssertFalse(view.accessibilityHelp()?.contains("Cotabby suggests") ?? true)
        _ = view.handleKey(try tab())
        XCTAssertEqual(view.string, before)
        XCTAssertFalse(view.script.hasAccepted)
        view.setSelectedRange(NSRange(location: (before as NSString).length, length: 0))
        _ = view.handleKey(try tab())
        XCTAssertTrue(view.script.hasAccepted)
    }

    func test_tabNeverTypesATab() throws {
        let view = makeField()
        view.keys = SetupTryItKeys(shortcuts: .init(acceptWord: .unbound, acceptEntireSuggestion: .unbound))
        XCTAssertTrue(view.handleKey(try tab()))
        XCTAssertEqual(view.string, SetupTryItScript.opening)
        view.insertText("x", replacementRange: view.selectedRange())
        XCTAssertTrue(view.handleKey(try tab()))
        XCTAssertFalse(view.string.contains("\t"))
    }

    func test_returnIsKeptAndEscapeLetsGo() throws {
        let view = makeField()
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        TestLifetime.retain(window)
        window.contentView = view
        window.makeFirstResponder(view)
        XCTAssertTrue(view.handleKey(try key("\r", code: 36)))
        XCTAssertEqual(view.string, SetupTryItScript.opening)
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertTrue(view.handleKey(try key("\u{1b}", code: 53)))
        XCTAssertFalse(window.firstResponder === view)
        window.contentView = nil
    }

    func test_keysAreLeftAloneWhileComposingOrRecording() throws {
        let view = makeField()
        view.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        XCTAssertFalse(view.handleKey(try tab()))
        XCTAssertFalse(view.handleKey(try key("\r", code: 36)))
        XCTAssertTrue(view.script.isRunning)

        let recording = makeField()
        recording.setRecordingKey(true)
        XCTAssertFalse(recording.handleKey(try tab()))
        XCTAssertEqual(recording.string, SetupTryItScript.opening)
    }

    func test_aKeyThatTurnsCotabbyOffIsNotGivenBackToAccepting() throws {
        let settings = try SetupModelFixture.make(directory: makeTemporaryDirectory()).services.settings
        settings.setAcceptanceKey(keyCode: 49, modifiers: .command, label: "⌘ Space")
        XCTAssertTrue(settings.canResetAcceptWordInSetup)
        settings.setGlobalToggleKey(keyCode: 48, modifiers: [], label: "Tab")
        XCTAssertFalse(settings.canResetAcceptWordInSetup)
    }

    func test_offInCotabbyItselfPromisesNothingHere() {
        let line = { (readiness: SetupReadiness) in
            SetupTryItWording.line(
                SetupTryItScript(), keys: SetupTryItKeys(), readiness: readiness.whereTurnedOff, usesEndpoint: true
            )
        }
        for readiness in [SetupReadiness.ready, .connecting] {
            XCTAssertTrue(line(readiness).contains("off in its own windows"))
            XCTAssertFalse(line(readiness).contains("endpoint"), "Nothing is sent from here")
        }
        // Until a model is there, no app gets suggestions, so that is what the page says.
        for readiness in [SetupReadiness.turnedOff, .loadingModel, .downloading(percent: 64)] {
            XCTAssertEqual(readiness.whereTurnedOff, readiness)
        }
    }

    // MARK: - Finishing

    func test_someoneNewStartsWithTheLanguagesOfTheirMac() throws {
        XCTAssertEqual(try languagesAfterFinishing(), ["German", "English"])
        XCTAssertEqual(try languagesAfterFinishing(isReturning: true), LanguageCatalog.defaultLanguages)
        XCTAssertEqual(try languagesAfterFinishing(chosen: ["French"]), ["French"])
    }

    func test_theDownloadRemembersWhereItStopped() throws {
        let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .done)
        model.downloadStateChanged(to: .downloading(progress: 0.42))
        model.downloadStateChanged(to: .failed("Offline"))
        XCTAssertEqual(model.lastDownloadProgress, 0.42)
        model.downloadStateChanged(to: .downloading(progress: nil))
        XCTAssertNil(model.lastDownloadProgress)
    }

    // MARK: - Drawing

    func test_tryItDraws() throws {
        var accepted = SetupTryItScript()
        _ = accepted.acceptNext(.word, at: 0, isRepeat: false, doubleTapTakesAll: false)
        _ = accepted.acceptNext(.word, at: 5, isRepeat: false, doubleTapTakesAll: false)
        var finished = accepted
        _ = finished.acceptAll()
        let states = [
            TryItState(name: "sample"), TryItState(name: "accepted", script: accepted),
            TryItState(name: "downloading", readiness: .downloading(percent: 64)),
            TryItState(name: "predictions", hasPredictions: true), TryItState(name: "finished", script: finished),
            TryItState(
                name: "finished-downloading", readiness: .downloading(percent: 64), script: finished, hasPredictions: true
            ),
            TryItState(name: "off", readiness: .turnedOff, hasPredictions: true),
            TryItState(name: "off-here", readiness: .turnedOffHere, hasPredictions: true),
            TryItState(name: "not-set-up", readiness: .notSetUp, hasPredictions: true)
        ]
        for state in states {
            let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .tryIt)
            let monitor = TestLifetime.retain(SystemInlinePredictionMonitor(readIsEnabled: { state.hasPredictions }))
            try assertDraws(
                SetupTryItView(
                    model: model, readiness: state.readiness, script: state.script, inlinePrediction: monitor
                ),
                name: "setup-tryit-\(state.name)"
            )
        }
    }

    func test_tryItDrawsWithoutKeysAndWithADoubleTap() throws {
        for (name, change) in [
            ("no-keys", { $0.clearAcceptanceKey(); $0.clearFullAcceptanceKey() }),
            ("double-tap", { $0.setDoubleTapFullAcceptance() })
        ] as [(String, (SuggestionSettingsModel) -> Void)] {
            let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .tryIt)
            change(model.services.settings)
            let monitor = TestLifetime.retain(SystemInlinePredictionMonitor(readIsEnabled: { true }))
            try assertDraws(
                SetupTryItView(model: model, readiness: .ready, inlinePrediction: monitor), name: "setup-tryit-\(name)"
            )
        }
    }

    func test_doneDraws() throws {
        let states: [String: SetupDoneFacts] = [
            "ready": facts(.ready), "downloading": facts(.downloading(percent: 80), .downloading(progress: 0.8)),
            "starting": facts(.downloading(percent: nil), .downloading(progress: nil)),
            "paused": facts(.downloadPaused, .paused(progress: 0.42)), "downloaded": facts(.ready, .downloaded),
            "failed": facts(.downloadFailed, .failed("The network connection was lost."), stoppedAt: 0.42),
            "failed-early": facts(.downloadFailed, .failed("The Internet connection appears to be offline.")),
            "not-set-up": facts(.notSetUp), "off": facts(.turnedOff),
            "trouble": facts(.trouble("Endpoint refused the request"))
        ]
        for (name, state) in states {
            for isIconVisible in [true, false] {
                var facts = state
                facts.isMenuBarIconVisible = isIconVisible
                try assertDraws(
                    SetupDoneView(facts: facts, retry: {}, finish: {}),
                    name: "setup-done-\(name)\(isIconVisible ? "" : "-no-icon")"
                )
            }
        }
    }

    func test_bothPagesDrawInTheWindow() throws {
        for (name, step) in [("tryit", SetupStep.tryIt), ("done", .done)] {
            let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: step)
            model.services.settings.selectEngine(.appleIntelligence)
            for dark in [true, false] {
                let image = try ViewSnapshot.capture(SetupWindowView(model: model), dark: dark, name: "setup-window-\(name)")
                XCTAssertEqual(image.size, SetupWindowView.size)
                XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5)
            }
        }
    }

    // MARK: - Helpers

    @MainActor
    private struct TryItState {
        let name: String
        var readiness = SetupReadiness.ready
        var script = SetupTryItScript()
        var hasPredictions = false
    }

    private func facts(
        _ readiness: SetupReadiness, _ download: ModelDownloadState? = nil, stoppedAt: Double? = nil
    ) -> SetupDoneFacts {
        SetupDoneFacts(
            readiness: readiness, download: download, modelName: "Everyday", stoppedAt: stoppedAt,
            features: [.typo(key: "Tab"), .emoji(key: "Tab"), .math(key: "Tab")]
        )
    }

    /// Draws the page at the window's size, after checking that it needs no more height than that. A fixed
    /// frame alone would hide a page that pushes its buttons out.
    private func assertDraws(
        _ page: some View, name: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let ideal = NSHostingView(rootView: page.frame(width: SetupWindowView.size.width).fixedSize())
        XCTAssertLessThanOrEqual(ideal.fittingSize.height, SetupWindowView.size.height, name, file: file, line: line)
        let window = page
            .frame(width: SetupWindowView.size.width, height: SetupWindowView.size.height)
            .background(DesignColor.background)
        for dark in [true, false] {
            let image = try ViewSnapshot.capture(window, dark: dark, name: name)
            XCTAssertEqual(image.size, SetupWindowView.size, name, file: file, line: line)
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5, name, file: file, line: line)
        }
    }

    private func makeField() -> SetupTryItTextView {
        let view = SetupTryItTextView(frame: NSRect(x: 0, y: 0, width: 560, height: SetupTryItField.height))
        view.configure()
        view.begin(SetupTryItScript())
        return TestLifetime.retain(view)
    }

    private func tab() throws -> NSEvent { try key("\t", code: 48) }

    private func key(_ characters: String, code: UInt16) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    private func languagesAfterFinishing(isReturning: Bool = false, chosen: [String]? = nil) throws -> [String] {
        let fixture = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .done)
        if let chosen { fixture.services.settings.setLanguages(chosen) }
        var hasFinished = false
        let model = TestLifetime.retain(SetupModel(
            services: fixture.services, startingAt: .done, isReturningUser: isReturning, hardware: fixture.hardware,
            preferredLanguages: ["de-DE", "en-DE"], onStepChange: { _ in }, onFinish: { hasFinished = true }
        ))
        model.finish()
        XCTAssertTrue(hasFinished)
        return model.services.settings.responseLanguages
    }
}
