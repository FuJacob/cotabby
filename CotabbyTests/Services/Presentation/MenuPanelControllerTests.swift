import AppKit
import XCTest
@testable import Cotabby

/// Opens the real panel over the app's real object graph. The graph starts no services by itself;
/// `AppDelegate` does that, and not in tests. The icon's position is supplied, because macOS keeps the
/// real one off screen whenever the menu bar is hidden.
@MainActor
final class MenuPanelControllerTests: XCTestCase {
    func test_opensUnderItsIcon_staysThereWhenItsContentGrows_andClosesOnEscape() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let environment = CotabbyAppEnvironment()
        let controller = MenuPanelController(
            services: environment.menuPanelServices, coordinator: environment.suggestionCoordinator
        )
        defer { controller.close() }
        let icon = CGRect(x: screen.frame.midX, y: screen.visibleFrame.maxY, width: 34, height: 24)
        controller.open(at: .init(icon: icon, visibleFrame: screen.visibleFrame))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        let panel = controller.panel
        let top = icon.minY - MenuPanelPlacement.gapBelowIcon
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.canBecomeKey, "Escape and Tab need the keyboard")
        XCTAssertEqual(panel.frame.width, MenuPanelView.width)
        XCTAssertEqual(panel.frame.minX, icon.minX, accuracy: 1)
        XCTAssertEqual(panel.frame.maxY, top, accuracy: 1)

        // As when a problem appears while the menu is open.
        panel.setContentSize(NSSize(width: panel.frame.width, height: panel.frame.height + 60))
        XCTAssertEqual(panel.frame.maxY, top, accuracy: 1)

        panel.cancelOperation(nil)
        XCTAssertFalse(panel.isVisible)
    }
}
