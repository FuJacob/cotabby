import CoreGraphics
import XCTest
@testable import Cotabby

/// `TerminalCursorTracker`'s cache: which text area and which text a measured cursor may answer for.
/// Measurements are injected, so nothing here captures the screen. The tracker is `@MainActor`, so
/// instances are kept through `TestLifetime`.
@MainActor
final class TerminalCursorTrackerTests: XCTestCase {
    /// The scripted world a tracker sees, changed by a test between polls.
    private final class World {
        var now: TimeInterval = 100
        var secondsSinceKeyDown: TimeInterval = 30
        var isSecureInputOn = false
        var measuredAreas: [TerminalTextArea] = []
    }

    private let frame = CGRect(x: 0, y: 0, width: 800, height: 600)

    private func area(_ elementIdentity: String) -> TerminalTextArea {
        TerminalTextArea(processIdentifier: 42, elementIdentity: elementIdentity, frame: frame)
    }

    /// A tracker whose every measurement succeeds, with the cursor in the column that numbers it.
    private func makeTracker(_ world: World) -> TerminalCursorTracker {
        TestLifetime.retain(world)
        return TestLifetime.retain(TerminalCursorTracker(
            loadConfiguration: { GhosttyConfiguration.parse("") },
            now: { world.now },
            secondsSinceKeyDown: { world.secondsSinceKeyDown },
            isSecureInputOn: { world.isSecureInputOn },
            measure: { textArea, _ in
                world.measuredAreas.append(textArea)
                return .success(TerminalCursorFix(
                    elementFrame: textArea.frame, caretRect: .zero, rowsAboveLastInk: 0,
                    column: world.measuredAreas.count, measuredAt: Date()
                ))
            }
        ))
    }

    /// Polls once, waits for the measurement that poll starts, and returns the fix then in the cache.
    private func measuredFix(
        _ tracker: TerminalCursorTracker, _ textArea: TerminalTextArea, textLength: Int
    ) async -> TerminalCursorFix? {
        let updated = expectation(description: "a measurement finished")
        tracker.onFixUpdated = { updated.fulfill() }
        XCTAssertNil(tracker.cursorFix(for: textArea, textLength: textLength), "nothing is measured yet")
        await fulfillment(of: [updated], timeout: 5)
        tracker.onFixUpdated = nil
        return tracker.cursorFix(for: textArea, textLength: textLength)
    }

    func test_anotherTabWithTheSameFrameNeverGetsThisTabsCursor() async {
        let world = World()
        let tracker = makeTracker(world)
        let first = await measuredFix(tracker, area("tab-1"), textLength: 10)
        XCTAssertEqual(first?.column, 1)

        // Same process, same frame, nobody typing: still a text area of its own, measured afresh.
        let second = await measuredFix(tracker, area("tab-2"), textLength: 10)
        XCTAssertEqual(second?.column, 2)
        XCTAssertEqual(world.measuredAreas.map(\.elementIdentity), ["tab-1", "tab-2"])
    }

    func test_outputNobodyTypedDropsTheCursorWithoutACapture() async {
        let world = World()
        let tracker = makeTracker(world)
        let fix = await measuredFix(tracker, area("tab-1"), textLength: 10)
        XCTAssertNotNil(fix)

        world.now += 60
        XCTAssertNotNil(tracker.cursorFix(for: area("tab-1"), textLength: 10), "the same text keeps its cursor")
        XCTAssertNil(tracker.cursorFix(for: area("tab-1"), textLength: 500), "an agent printed output")
        XCTAssertEqual(world.measuredAreas.count, 1, "output alone is no reason to capture")
    }

    func test_aPasswordPromptIsNeitherCapturedNorGivenACaret() async {
        let world = World()
        let tracker = makeTracker(world)
        _ = await measuredFix(tracker, area("tab-1"), textLength: 10)

        world.now += 60
        world.secondsSinceKeyDown = 0.1
        world.isSecureInputOn = true
        XCTAssertNil(tracker.cursorFix(for: area("tab-1"), textLength: 30))
        XCTAssertNil(tracker.cursorFix(for: area("tab-2"), textLength: 30))
        world.isSecureInputOn = false
        world.secondsSinceKeyDown = 30
        XCTAssertNil(tracker.cursorFix(for: area("tab-1"), textLength: 30), "the caret from before the prompt is gone")
        XCTAssertEqual(world.measuredAreas.count, 1)
    }
}
