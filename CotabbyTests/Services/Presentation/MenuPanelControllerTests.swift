import AppKit
import XCTest
@testable import Cotabby

/// Opens the real panel over the app's real object graph. The graph starts no services by itself;
/// `AppDelegate` does that, and not in tests. The icon's position is supplied, because macOS keeps the
/// real one off screen whenever the menu bar is hidden.
@MainActor
final class MenuPanelControllerTests: XCTestCase {
    func test_startingPosition_isSetOnce_soADraggedIconStaysPut() throws {
        let suite = "MenuPanelControllerTests.startingPosition"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "NSStatusItem Preferred Position CotabbyMenu"

        MenuPanelController.setStartingPosition(in: defaults)
        XCTAssertEqual(defaults.integer(forKey: key), 260)

        defaults.set(900, forKey: key)
        MenuPanelController.setStartingPosition(in: defaults)
        XCTAssertEqual(defaults.integer(forKey: key), 900)
    }

    func test_opensUnderItsIcon_staysThereWhenItsContentGrows_andCloses() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        // Kept for the whole run, as the app keeps them. Freeing them here crashes on macOS 15.
        let environment = TestLifetime.retain(CotabbyAppEnvironment())
        let controller = TestLifetime.retain(MenuPanelController(
            services: environment.menuPanelServices, coordinator: environment.suggestionCoordinator
        ))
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

    func test_onlyTheClickThatClosedTheMenu_isIgnoredByTheIcon() {
        XCTAssertTrue(MenuPanelController.isSamePress(100, 100))
        XCTAssertFalse(MenuPanelController.isSamePress(100.1, 100), "A quick second click opens the menu")
        XCTAssertFalse(MenuPanelController.isSamePress(100, nil), "No click has closed the menu yet")
    }

    /// Clicks in other apps arrive without a window, clicks in Cotabby's own windows relative to theirs.
    func test_aClicksLocationIsWhereItLanded_notWhereThePointerIs() throws {
        let point = CGPoint(x: 12, y: 34)
        func click(windowNumber: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        XCTAssertEqual(MenuPanelController.screenLocation(of: try click(windowNumber: 0)), point)

        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 300, width: 80, height: 80), styleMask: .borderless,
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let inWindow = try click(windowNumber: window.windowNumber)
        XCTAssertNotNil(inWindow.window)
        XCTAssertEqual(
            MenuPanelController.screenLocation(of: inWindow),
            CGPoint(x: window.frame.minX + point.x, y: window.frame.minY + point.y)
        )
    }
}
