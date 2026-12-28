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

    // MARK: - A helper the user moved

    private func isReachable(x: CGFloat, y: CGFloat, on frames: [CGRect]) -> Bool {
        PermissionOverlayPlacement.isReachable(
            CGRect(origin: CGPoint(x: x, y: y), size: overlaySize),
            on: frames.map { .init(frame: $0, visibleFrame: $0) }
        )
    }

    func test_reachable_whileEnoughOfItIsOnADisplay() {
        XCTAssertTrue(isReachable(x: 600, y: 300, on: [screen]))
        XCTAssertTrue(isReachable(x: 600, y: -72, on: [screen]), "40 points still show at the bottom")
        XCTAssertTrue(isReachable(x: -500, y: 300, on: [screen]), "40 points still show on the left")
    }

    func test_notReachable_withOnlyASliverLeftOrNoDisplayUnderIt() {
        XCTAssertFalse(isReachable(x: 600, y: -73, on: [screen]))
        XCTAssertFalse(isReachable(x: -501, y: 300, on: [screen]))
        XCTAssertFalse(isReachable(x: 2400, y: 500, on: [screen]))
        XCTAssertFalse(isReachable(x: 600, y: 300, on: []))
    }

    func test_reachable_overTheDock() {
        // The helper floats above the Dock, so the user can park it there and still use it.
        let display = PermissionOverlayPlacement.Display(
            frame: screen,
            visibleFrame: CGRect(x: 0, y: 100, width: 1728, height: 979)
        )
        let overTheDock = CGRect(origin: CGPoint(x: 600, y: -20), size: overlaySize)
        XCTAssertTrue(PermissionOverlayPlacement.isReachable(overTheDock, on: [display]))
    }

    func test_windowMovedUnder_onlyWhenTheHelperWasClearOfItBefore() {
        let settings = CGRect(x: 500, y: 300, width: 720, height: 600)
        let justAbove = CGRect(origin: CGPoint(x: 590, y: 900), size: overlaySize)
        let onTop = CGRect(origin: CGPoint(x: 590, y: 500), size: overlaySize)
        let movedUp = settings.offsetBy(dx: 0, dy: 60)
        let taller = CGRect(x: 500, y: 300, width: 720, height: 660)

        for newFrame in [movedUp, taller] {
            XCTAssertTrue(PermissionOverlayPlacement.windowMovedUnder(justAbove, from: settings, to: newFrame))
            XCTAssertFalse(PermissionOverlayPlacement.windowMovedUnder(onTop, from: settings, to: newFrame))
        }
        XCTAssertFalse(PermissionOverlayPlacement.windowMovedUnder(justAbove, from: settings, to: settings))
        XCTAssertFalse(PermissionOverlayPlacement.windowMovedUnder(justAbove, from: movedUp, to: settings))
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
