import CoreGraphics
import XCTest
@testable import Cotabby

/// Tests for where the permission helper sits relative to System Settings. Coordinates are AppKit's:
/// y grows upward, so "below the window" is a smaller y.
final class PermissionOverlayPlacementTests: XCTestCase {
    private let overlaySize = CGSize(width: 540, height: 112)
    private let screen = CGRect(x: 0, y: 0, width: 1728, height: 1079)

    private func outside(_ settingsFrame: CGRect, visibleFrame: CGRect? = nil) -> CGRect {
        CGRect(
            origin: PermissionOverlayPlacement.outsideWindow(
                settingsFrame: settingsFrame,
                visibleFrame: visibleFrame ?? screen,
                overlaySize: overlaySize
            ),
            size: overlaySize
        )
    }

    func test_outside_sitsBelowTheWindowWhenThereIsRoom() {
        let settings = CGRect(x: 500, y: 300, width: 720, height: 600)
        let overlay = outside(settings)
        XCTAssertLessThan(overlay.maxY, settings.minY)
        XCTAssertEqual(overlay.midX, settings.midX)
    }

    func test_outside_movesAboveTheWindowWhenItIsNearTheBottom() {
        let settings = CGRect(x: 500, y: 40, width: 720, height: 600)
        XCTAssertGreaterThan(outside(settings).minY, settings.maxY)
    }

    func test_outside_movesBesideATallWindowWithRoomOnOneSide() {
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 900)

        let nearTheRight = CGRect(x: 1100, y: 40, width: 720, height: 820)
        let onTheLeft = outside(nearTheRight, visibleFrame: visible)
        XCTAssertLessThan(onTheLeft.maxX, nearTheRight.minX)
        XCTAssertTrue(visible.contains(onTheLeft))

        let nearTheLeft = CGRect(x: 100, y: 40, width: 720, height: 820)
        let onTheRight = outside(nearTheLeft, visibleFrame: visible)
        XCTAssertGreaterThan(onTheRight.minX, nearTheLeft.maxX)
        XCTAssertTrue(visible.contains(onTheRight))
    }

    func test_outside_withNoRoomOnAnySide_staysOnScreenAtTheTop() {
        // A 1280x800 display: the helper cannot clear the window, so it covers the title bar and
        // leaves the lower part, where + and the choices are, alone.
        let visible = CGRect(x: 0, y: 0, width: 1280, height: 775)
        let settings = CGRect(x: 280, y: 60, width: 720, height: 660)
        let overlay = outside(settings, visibleFrame: visible)
        XCTAssertTrue(visible.contains(overlay))
        XCTAssertGreaterThan(overlay.minY, settings.midY)
    }

    func test_outside_staysOnASecondaryDisplayWithNegativeOrigin() {
        let visible = CGRect(x: -1920, y: -200, width: 1920, height: 1055)
        let settings = CGRect(x: -1915, y: 100, width: 720, height: 600)
        XCTAssertTrue(visible.contains(outside(settings, visibleFrame: visible)))
    }

    // MARK: - After the helper is showing

    private let settings = CGRect(x: 500, y: 300, width: 720, height: 600)

    private func surroundings(
        _ settingsFrame: CGRect,
        on visibleFrame: CGRect? = nil,
        displays: [CGRect]? = nil
    ) -> PermissionOverlayPlacement.Surroundings {
        .init(
            settingsFrame: settingsFrame,
            visibleFrame: visibleFrame ?? screen,
            displays: displays ?? [visibleFrame ?? screen]
        )
    }

    private func next(
        from old: PermissionOverlayPlacement.Surroundings,
        to new: PermissionOverlayPlacement.Surroundings,
        currentOrigin: CGPoint
    ) -> CGPoint {
        PermissionOverlayPlacement.outsideWindow(
            from: old, to: new, currentOrigin: currentOrigin, overlaySize: overlaySize
        )
    }

    func test_nothingChanged_leavesTheHelperWhereTheUserPutIt() {
        let here = surroundings(settings)
        // The second spot hangs over the bottom edge, where a user on a small screen may push it.
        for spot in [CGPoint(x: 40, y: 700), CGPoint(x: 600, y: -60)] {
            XCTAssertEqual(next(from: here, to: here, currentOrigin: spot), spot)
        }
    }

    func test_windowMoved_carriesADraggedHelperAlong() {
        let moved = settings.offsetBy(dx: 60, dy: -40)
        XCTAssertEqual(
            next(from: surroundings(settings), to: surroundings(moved), currentOrigin: CGPoint(x: 40, y: 700)),
            CGPoint(x: 100, y: 660)
        )
    }

    func test_windowMoved_placesAHelperNobodyDraggedAfresh() {
        // Near the bottom there is no room below, so following the window would leave it off screen.
        let moved = CGRect(x: 500, y: 40, width: 720, height: 600)
        let automatic = outside(settings).origin
        // AppKit may have rounded the origin it was given.
        for current in [automatic, CGPoint(x: automatic.x + 0.5, y: automatic.y - 0.5)] {
            XCTAssertEqual(
                next(from: surroundings(settings), to: surroundings(moved), currentOrigin: current),
                outside(moved).origin
            )
        }
    }

    func test_windowMovedToAnotherDisplay_neverLeavesADraggedHelperOffScreen() {
        let small = CGRect(x: 1728, y: 0, width: 1280, height: 775)
        let moved = CGRect(x: 1800, y: 60, width: 720, height: 660)
        let displays = [screen, small]

        // Far to the right of the window: following it would end past the edge of the small display.
        let origin = next(
            from: surroundings(CGRect(x: 100, y: 300, width: 720, height: 660), displays: displays),
            to: surroundings(moved, on: small, displays: displays),
            currentOrigin: CGPoint(x: 1100, y: 500)
        )

        XCTAssertEqual(origin, outside(moved, visibleFrame: small).origin)
        XCTAssertTrue(small.contains(CGRect(origin: origin, size: overlaySize)))
    }

    func test_displayUnplugged_bringsAHelperOnItBackEvenIfTheWindowStayed() {
        let external = CGRect(x: 1728, y: 0, width: 1920, height: 1055)
        XCTAssertEqual(
            next(
                from: surroundings(settings, displays: [screen, external]),
                to: surroundings(settings, displays: [screen]),
                currentOrigin: CGPoint(x: 2400, y: 500)
            ),
            outside(settings).origin
        )
    }

    func test_inside_keepsTheDragHelperOverTheListPastTheSidebar() {
        let settings = CGRect(x: 500, y: 300, width: 720, height: 600)
        let origin = PermissionOverlayPlacement.insideWindow(
            settingsFrame: settings,
            visibleFrame: screen,
            overlaySize: overlaySize
        )
        // The spot the drag helper has always used; the drop target has not moved on those releases.
        XCTAssertEqual(origin, CGPoint(x: 667, y: 314))
    }
}
