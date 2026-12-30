import AppKit
import XCTest
@testable import Cotabby

/// Opens the real panel over the app's real object graph. The graph starts no services by itself;
/// `AppDelegate` does that, and not in tests. The icon's position is supplied, because macOS keeps the
/// real one off screen whenever the menu bar is hidden.
@MainActor
final class MenuPanelControllerTests: XCTestCase {
    func test_opensUnderItsIcon_staysThereWhenItsContentGrows_andCloses() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let environment = CotabbyAppEnvironment()
        let controller = MenuPanelController(
            services: environment.menuPanelServices, coordinator: environment.suggestionCoordinator
        )
        defer { controller.close() }
        let icon = CGRect(x: screen.frame.midX, y: screen.visibleFrame.maxY, width: 34, height: 24)
        let anchor = MenuPanelController.Anchor(icon: icon, visibleFrame: screen.visibleFrame)
        controller.open(at: anchor)
        XCTAssertTrue(controller.panel.isVisible)
        // Time for the hosted view to size the window. Any app switch on this machine meanwhile closes
        // the menu, as it should, so visibility is only checked right after opening.
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        let panel = controller.panel
        let top = icon.minY - MenuPanelPlacement.gapBelowIcon
        XCTAssertTrue(panel.canBecomeKey, "Escape and Tab need the keyboard")
        XCTAssertEqual(panel.frame.width, MenuPanelView.width)
        XCTAssertEqual(panel.frame.minX, icon.minX, accuracy: 1)
        XCTAssertEqual(panel.frame.maxY, top, accuracy: 1)

        // As when a problem appears while the menu is open.
        panel.setContentSize(NSSize(width: panel.frame.width, height: panel.frame.height + 60))
        XCTAssertEqual(panel.frame.maxY, top, accuracy: 1)

        controller.open(at: anchor)
        panel.cancelOperation(nil)
        XCTAssertFalse(panel.isVisible)

        controller.open(at: anchor)
        XCTAssertTrue(panel.isVisible)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertFalse(panel.isVisible, "Its place on screen is out of date")
    }
}
