import XCTest
@testable import Cotabby

/// Covers when `ActivationIndicatorController` builds its panel. Launch hides the indicator while
/// SwiftUI may still be assembling the app's scenes, and building SwiftUI content at that moment is
/// the likely cause of the launch crash on macOS 14 and early macOS 15 (#767).
///
/// CI has no Mac old enough to crash, so these guard the cause rather than the crash itself.
@MainActor
final class ActivationIndicatorControllerTests: XCTestCase {
    private let caretRect = CGRect(x: 200, y: 200, width: 1, height: 18)

    func test_hideBeforeAnythingWasShown_buildsNoPanel() {
        let controller = ActivationIndicatorController()

        controller.hide()

        XCTAssertNil(controller.panel)
    }

    func test_showThatIsTurnedOff_buildsNoPanel() {
        let controller = ActivationIndicatorController()

        controller.show(enabled: false, caretRect: caretRect, inputFrameRect: nil)

        XCTAssertNil(controller.panel)
    }

    func test_showThenHideThenShow_reusesOnePanel() throws {
        let controller = ActivationIndicatorController()
        defer { controller.hide() }

        controller.show(enabled: true, caretRect: caretRect, inputFrameRect: nil)
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertTrue(panel.isVisible)

        controller.hide()
        XCTAssertFalse(panel.isVisible)

        controller.show(enabled: true, caretRect: caretRect, inputFrameRect: nil)
        XCTAssertTrue(controller.panel === panel)
        XCTAssertTrue(panel.isVisible)
    }
}
