import CoreGraphics
import XCTest
@testable import Cotabby

/// Checks the key events Cotabby types with. They are built and read but never posted, so nothing
/// here reaches the Mac running the tests. What the system does with an event after it is posted,
/// while the user still holds the accept shortcut, can only be seen in the running app.
@MainActor
final class SuggestionInserterTests: XCTestCase {
    /// The accept shortcut is still held when these are posted. A Control or Option left on them
    /// turns typed text into Control-A and a Backspace into "delete word".
    func test_typedTextAndBackspacesCarryNoModifiers() throws {
        let source = SuggestionInserter.makeKeyEventSource()
        for virtualKey in [CGKeyCode(0), 0x33] {
            for keyDown in [true, false] {
                let event = try XCTUnwrap(
                    SuggestionInserter.makeUnmodifiedKeyEvent(virtualKey: virtualKey, keyDown: keyDown, source: source)
                )
                XCTAssertTrue(event.flags.isEmpty, "key \(virtualKey), down \(keyDown)")
                XCTAssertEqual(event.type, keyDown ? .keyDown : .keyUp)
            }
        }
    }

    func test_keySourceSharesNoStateWithTheKeyboard() throws {
        let source = try XCTUnwrap(SuggestionInserter.makeKeyEventSource())
        let event = try XCTUnwrap(
            SuggestionInserter.makeUnmodifiedKeyEvent(virtualKey: 0, keyDown: true, source: source)
        )

        let stateID = event.getIntegerValueField(.eventSourceStateID)
        XCTAssertNotEqual(stateID, Int64(CGEventSourceStateID.combinedSessionState.rawValue))
        XCTAssertNotEqual(stateID, Int64(CGEventSourceStateID.hidSystemState.rawValue))
    }

    /// Secure input is reported as on, so nothing is posted even if the check for the line break were gone.
    func test_aLineBreakIsNeverTypedIntoGhostty() {
        let inserter = TestLifetime.retain(SuggestionInserter(suppressionController: InputSuppressionController()))
        inserter.insertionTargetObservationProvider = {
            InsertionTargetObservation(
                isSecureEventInputEnabled: true, focusedProcessIdentifier: nil, focusedBundleIdentifier: nil,
                frontmostProcessIdentifier: nil, frontmostBundleIdentifier: nil
            )
        }
        func error(inserting text: String, into bundleIdentifier: String) -> String? {
            let target = InsertionTarget(processIdentifier: 0, bundleIdentifier: bundleIdentifier)
            XCTAssertFalse(inserter.insert(text, into: target))
            return inserter.lastErrorMessage
        }
        let refusal = "Suggestion had a line break, which a terminal would run."
        XCTAssertEqual(error(inserting: "status\nrm x", into: "com.mitchellh.ghostty"), refusal)
        XCTAssertNotEqual(error(inserting: "status", into: "com.mitchellh.ghostty"), refusal)
        XCTAssertNotEqual(error(inserting: "status\nrm x", into: "dev.bybee.herdrm"), refusal)
    }

    /// Typing on right after an accept must not lose keys to the source's suppression interval.
    func test_keySourceLetsRealKeysThrough() throws {
        let source = try XCTUnwrap(SuggestionInserter.makeKeyEventSource())
        let filter = source.getLocalEventsFilterDuringSuppressionState(.eventSuppressionStateSuppressionInterval)
        XCTAssertTrue(filter.contains(.permitLocalKeyboardEvents))
    }
}
