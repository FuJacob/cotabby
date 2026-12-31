import CoreGraphics
import Foundation
import XCTest
@testable import Cotabby

/// A terminal's line is only known after a pause, and what is inserted into it may run. These drive
/// real key events through the coordinator to pin that nothing is ever inserted against a line that
/// has changed: a key ends the suggestion, an accept reads the line again first, and the rest of a
/// suggestion waits until the accepted text has been read back.
@MainActor
final class SuggestionCoordinatorTerminalTests: SuggestionCoordinatorRigTestCase {
    private let tab = CapturedInputEvent(kind: .acceptance, keyCode: 48, characters: "\t", flags: [])

    /// Ghostty's snapshot with its caret found after `before`; an empty one while it is not certain.
    private func line(_ before: String) -> FocusedInputSnapshot {
        CotabbyTestFixtures.focusedInputSnapshot(
            applicationName: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty", role: "AXTextArea",
            precedingText: before, isTerminalCaretLine: true
        )
    }

    /// `git ` typed, `status --short` suggested.
    private func makeRig() async -> CoordinatorRig {
        await makeRigWithPredictedSession(
            snapshot: line("$ git "),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(debounceMilliseconds: 1),
            completion: "status --short"
        )
    }

    /// The snapshot still says "git " when the `s` arrives. Neither the suggestion nor a new one may be
    /// accepted against it, or the shell gets `git sstatus`.
    func test_gitSNeverBecomesGitSstatus() async throws {
        let rig = await makeRig()
        XCTAssertTrue(rig.overlayController.state.isVisible)

        XCTAssertFalse(rig.coordinator.handleInputEvent(
            CotabbyTestFixtures.inputEvent(kind: .textMutation, characters: "s")
        ))
        XCTAssertFalse(rig.overlayController.state.isVisible)
        XCTAssertNil(rig.interactionState.activeSession)
        XCTAssertFalse(rig.coordinator.handleInputEvent(tab), "Tab belongs to the shell again")

        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(rig.inserter.insertedChunks, [])
        XCTAssertEqual(rig.engine.requests.count, 1, "nothing is asked for on a line that is not known")
    }

    func test_anAcceptReadsTheLineAgainFirst() async {
        let rig = await makeRig()
        // Output moved the prompt since the last poll, so the caret is withdrawn on the next read.
        rig.focusProvider.millisecondsSinceLastCapture = 5
        rig.focusProvider.onRefresh = { rig.setFocusedInput(self.line("")) }

        XCTAssertFalse(rig.coordinator.handleInputEvent(tab))
        XCTAssertEqual(rig.inserter.insertedChunks, [])
        XCTAssertNil(rig.interactionState.activeSession)
    }

    func test_theRestOfASuggestionWaitsUntilTheAcceptedTextIsReadBack() async {
        let rig = await makeRig()
        var reported: [String] = []
        rig.coordinator.onTerminalTextInserted = { reported.append($0) }

        XCTAssertTrue(rig.coordinator.handleInputEvent(tab))
        XCTAssertEqual(rig.inserter.insertedChunks, ["status"])
        XCTAssertEqual(reported, ["status"])
        XCTAssertNil(rig.interactionState.activeSession)

        // A quick second Tab was meant for the suggestion, not for the shell's own completion.
        XCTAssertTrue(rig.coordinator.handleInputEvent(tab))
        XCTAssertEqual(rig.inserter.insertedChunks, ["status"])

        rig.setFocusedInput(line("$ git status"))
        rig.coordinator.handleTerminalCaretConfirmed()
        await waitUntil { rig.interactionState.activeSession != nil }
        XCTAssertEqual(rig.interactionState.activeSession?.remainingText, " --short")
        XCTAssertEqual(rig.engine.requests.count, 1, "the rest comes back without asking the model again")
        XCTAssertTrue(rig.coordinator.handleInputEvent(tab))
        XCTAssertEqual(rig.inserter.insertedChunks.joined(), "status --short")
    }

    /// `@README.md` opens the program's own file menu, so the next Tab is meant for that.
    func test_aQuickSecondTabAfterATriggerTokenReachesTheTerminal() async {
        let rig = await makeRigWithPredictedSession(
            snapshot: line("> look at "),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
                debounceMilliseconds: 1, suppressedTriggerPrefixes: ["@"]
            ),
            completion: "@README.md"
        )
        XCTAssertTrue(rig.coordinator.acceptEntireSuggestion())
        XCTAssertEqual(rig.inserter.insertedChunks.joined(), "@README.md")
        XCTAssertFalse(rig.coordinator.postExhaustionAcceptanceState.isArmed)
        XCTAssertFalse(rig.coordinator.handleInputEvent(tab))
    }

    /// While the macro preview is open Tab belongs to it, so a suggestion could be seen but not accepted.
    func test_noSuggestionStartsDuringAnInlineCapture() async throws {
        let rig = await makeRig()
        _ = rig.coordinator.handleInputEvent(CotabbyTestFixtures.inputEvent(kind: .textMutation, characters: "s"))
        rig.setFocusedInput(line("cd /usr/loc"))
        var isCapturing = true
        rig.coordinator.isInlineCaptureOpen = { isCapturing }
        rig.coordinator.handleTerminalCaretConfirmed()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(rig.engine.requests.count, 1)

        isCapturing = false
        rig.coordinator.handleTerminalCaretConfirmed()
        await waitUntil { rig.engine.requests.count == 2 }
        XCTAssertEqual(rig.engine.requests.count, 2, "it can still come once the preview has closed")
    }

    func test_aWithdrawnCaretHidesTheSuggestion() async {
        let rig = await makeRig()
        rig.setFocusedInput(line(""))
        rig.coordinator.handleSupportedSnapshot(rig.focusProvider.snapshot)
        XCTAssertFalse(rig.overlayController.state.isVisible)
        XCTAssertNil(rig.interactionState.activeSession)
    }

    func test_onlyAKnownLineStartsAPrediction() async throws {
        let ordinaryField = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Hello")
        for snapshot in [line(""), ordinaryField] {
            let rig = retained(makeCoordinatorRig(snapshot: snapshot))
            rig.coordinator.handleTerminalCaretConfirmed()
            try await Task.sleep(nanoseconds: 60_000_000)
            XCTAssertEqual(rig.engine.requests.count, 0)
        }
    }

    func test_theTerminalIsNeverScreenshotForContext() async {
        let rig = retained(makeCoordinatorRig(snapshot: line("$ git ")))
        rig.coordinator.handleFocusSnapshotChange(rig.focusProvider.snapshot)
        XCTAssertEqual(rig.visualContext.startedSessions, [])
        XCTAssertGreaterThan(rig.visualContext.cancelCount, 0)
    }
}
