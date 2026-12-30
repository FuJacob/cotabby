import AppKit
import Combine
import XCTest
@testable import Cotabby

/// Stands in for macOS: answers the managers a test creates, and counts what they ask for.
///
/// Those managers are kept until the process exits (see `TestLifetime`) and read the grant again on
/// every poll and app activation. They hold this object instead of the test case, so they never call
/// into a test that is gone.
@MainActor
private final class FakePermissions {
    var grant = AccessibilityGrant.notGranted
    private(set) var listingRequests = 0
    let systemSettingsLeft = PassthroughSubject<Void, Never>()
    private var managers: [PermissionManager] = []

    func makeManager() -> PermissionManager {
        let manager = TestLifetime.retain(PermissionManager(
            readAccessibilityGrant: { self.grant },
            requestPostEventAccess: { self.listingRequests += 1 },
            systemSettingsLeft: systemSettingsLeft.eraseToAnyPublisher()
        ))
        managers.append(manager)
        return manager
    }

    /// Ends the managers' polling, which goes on for as long as the grant is missing.
    func stop() {
        grant = .full
        managers.forEach { $0.refresh() }
    }
}

/// Tests for how a partial Accessibility grant is published. The grant is injected because a test
/// process cannot change its own macOS permissions.
@MainActor
final class PermissionManagerTests: XCTestCase {
    private let permissions = FakePermissions()

    override func tearDown() {
        permissions.stop()
        super.tearDown()
    }

    func test_chosenAppsOnly_doesNotCountAsGranted() {
        permissions.grant = .chosenAppsOnly
        let manager = permissions.makeManager()

        XCTAssertFalse(manager.accessibilityGranted)
        XCTAssertFalse(manager.isGranted(.accessibility))
        XCTAssertFalse(manager.requiredPermissionsGranted)
        XCTAssertNotNil(manager.limitedAccessNotice(for: .accessibility))
        XCTAssertNil(manager.limitedAccessNotice(for: .screenRecording))
    }

    /// With everything granted nothing polls, so this is what tells the menu bar icon.
    func test_turningAccessibilityOff_isNoticedOnLeavingSystemSettings() {
        permissions.grant = .full
        let manager = permissions.makeManager()
        XCTAssertTrue(manager.accessibilityGranted)

        permissions.grant = .notGranted
        permissions.systemSettingsLeft.send()

        XCTAssertFalse(manager.accessibilityGranted)
    }

    func test_leavingSystemSettings_coversSwitchingAwayAndQuitting() throws {
        let app = NSRunningApplication.current
        let bundleIdentifier = try XCTUnwrap(app.bundleIdentifier)
        let userInfo = [NSWorkspace.applicationUserInfoKey: app]
        for name in [NSWorkspace.didDeactivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let center = NotificationCenter()
            let left = expectation(description: name.rawValue)
            let subscription = PermissionManager.systemSettingsLeft(
                notificationCenter: center, bundleIdentifier: bundleIdentifier
            ).sink { left.fulfill() }
            let otherApp = expectation(description: "another app: \(name.rawValue)")
            otherApp.isInverted = true
            let otherSubscription = PermissionManager.systemSettingsLeft(
                notificationCenter: center, bundleIdentifier: "com.example.other"
            ).sink { otherApp.fulfill() }

            center.post(name: name, object: nil, userInfo: userInfo)

            wait(for: [left], timeout: 5)
            wait(for: [otherApp], timeout: 0.1)
            subscription.cancel()
            otherSubscription.cancel()
        }
    }

    func test_wideningAPartialGrant_isPickedUpOnRefresh() {
        permissions.grant = .chosenAppsOnly
        let manager = permissions.makeManager()

        permissions.grant = .full
        manager.refresh()

        XCTAssertTrue(manager.requiredPermissionsGranted)
        XCTAssertNil(manager.limitedAccessNotice(for: .accessibility))
    }

    func test_grantedPublisher_onlyEmitsWhenTheAnswerForSubscribersChanges() {
        let manager = permissions.makeManager()
        var received: [Bool] = []
        let gotFullGrant = expectation(description: "full grant delivered")
        let subscription = manager.accessibilityGrantedPublisher.sink { value in
            received.append(value)
            // Subscribers re-read the property, so it must already hold the published answer.
            XCTAssertEqual(manager.accessibilityGranted, value)
            if value { gotFullGrant.fulfill() }
        }
        // Deliver the initial value before changing anything.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        permissions.grant = .chosenAppsOnly
        manager.refresh()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        permissions.grant = .full
        manager.refresh()

        wait(for: [gotFullGrant], timeout: 2)
        XCTAssertEqual(received, [false, true])
        subscription.cancel()
    }
}

/// Tests that the helper beside System Settings keeps up with what the user does there while it is
/// showing. The grant and the pane are injected, so the macOS 27.3 steps run on any Mac, and each tick
/// is called directly instead of waiting for the timer.
@MainActor
final class PermissionGuidanceControllerTests: XCTestCase {
    private let permissions = FakePermissions()
    private var controller: PermissionGuidanceController!
    private let hostApp = PermissionHostApp(
        displayName: "Cotabby",
        bundleURL: URL(fileURLWithPath: "/Applications/Cotabby.app"),
        icon: NSImage()
    )

    override func tearDown() {
        controller?.dismiss()
        controller = nil
        permissions.stop()
        super.tearDown()
    }

    private func showHelper(
        for permission: CotabbyPermissionKind = .accessibility,
        grant initialGrant: AccessibilityGrant,
        pane: AccessibilitySettingsPane = .systemAndAppProtectionOverride
    ) {
        permissions.grant = initialGrant
        beginSession(for: permission, hostApp: hostApp, pane: pane)
        controller.refreshOverlay()
    }

    private func beginSession(
        for permission: CotabbyPermissionKind,
        hostApp: PermissionHostApp,
        pane: AccessibilitySettingsPane
    ) {
        controller = TestLifetime.retain(PermissionGuidanceController(
            permissionManager: permissions.makeManager(),
            hostApp: hostApp,
            pane: pane
        ))
        let earlierWindows = NSApp.windows
        controller.beginSession(for: permission)

        // The controller lets go of its helper on `dismiss`, so retain that too. Its window leads to it.
        let helper = NSApp.windows.first { !earlierWindows.contains($0) }?.windowController
        XCTAssertTrue(helper is PermissionOverlayWindowController)
        TestLifetime.retain(helper)
    }

    private func changeGrant(to newGrant: AccessibilityGrant) {
        permissions.grant = newGrant
        controller.refreshOverlay()
    }

    private func steps(
        grant: AccessibilityGrant,
        pane: AccessibilitySettingsPane = .systemAndAppProtectionOverride
    ) -> PermissionGuidanceInstructions {
        .make(for: .accessibility, grant: grant, pane: pane, appName: hostApp.displayName, isInApplications: true)
    }

    func test_aDevBuildIsNotLookedForInApplications() {
        let devBuild = PermissionHostApp(
            displayName: "Cotabby Dev",
            bundleURL: URL(fileURLWithPath: "/Users/sam/cotabby/build/DerivedData/Build/Products/Debug/Cotabby Dev.app"),
            icon: NSImage()
        )
        beginSession(for: .accessibility, hostApp: devBuild, pane: .systemAndAppProtectionOverride)

        XCTAssertEqual(
            controller.shownInstructions,
            .make(
                for: .accessibility,
                grant: .notGranted,
                pane: .systemAndAppProtectionOverride,
                appName: "Cotabby Dev",
                isInApplications: false
            )
        )
    }

    func test_choosingOnlySomeAppsWhileTheHelperIsUp_switchesToRemovingAndAddingAgain() {
        showHelper(grant: .notGranted)
        XCTAssertEqual(controller.shownInstructions, steps(grant: .notGranted))

        // The user followed the first steps but picked "Choose Apps". Clicking + again goes nowhere.
        changeGrant(to: .chosenAppsOnly)

        XCTAssertNotEqual(steps(grant: .chosenAppsOnly), steps(grant: .notGranted))
        XCTAssertEqual(controller.shownInstructions, steps(grant: .chosenAppsOnly))
    }

    func test_removingAPartialGrantWhileTheHelperIsUp_switchesToAdding() {
        showHelper(grant: .chosenAppsOnly)
        XCTAssertEqual(controller.shownInstructions, steps(grant: .chosenAppsOnly))

        // Most likely Cotabby is off the list now, so adding it is what is left. The steps also cover an
        // entry that is still there, see `test_newGrant_worksWhenTheMenuOrTheListIsNotAsExpected`.
        changeGrant(to: .notGranted)

        XCTAssertEqual(controller.shownInstructions, steps(grant: .notGranted))
    }

    func test_removingAPartialGrant_asksOnceToBeOfferedInTheAddMenu() {
        showHelper(grant: .chosenAppsOnly)
        controller.refreshOverlay()
        XCTAssertEqual(permissions.listingRequests, 0, "Asking while Cotabby is still listed could use up the request")

        changeGrant(to: .notGranted)
        controller.refreshOverlay()
        controller.refreshOverlay()

        XCTAssertEqual(permissions.listingRequests, 1)
    }

    func test_onlyTheAccessibilityStepsOnMacOS27Point3AskToBeOfferedInTheAddMenu() {
        for (permission, pane) in [
            (CotabbyPermissionKind.screenRecording, AccessibilitySettingsPane.systemAndAppProtectionOverride),
            (.accessibility, .deviceControlAndDataAccess),
            (.accessibility, .accessibility)
        ] {
            // Screen Recording can already be granted on the Mac running the tests, which ends the flow.
            showHelper(for: permission, grant: .chosenAppsOnly, pane: pane)
            changeGrant(to: .notGranted)

            XCTAssertEqual(permissions.listingRequests, 0, "\(permission) on \(pane)")
            controller.dismiss()
        }
    }

    func test_aDismissedHelperStaysGoneWhenTheGrantChanges() {
        showHelper(grant: .notGranted)
        controller.dismiss()

        changeGrant(to: .chosenAppsOnly)

        XCTAssertNil(controller.shownInstructions)
    }

    func test_beforeMacOS27Point3_theDragStepsNeverChange() {
        for pane in [AccessibilitySettingsPane.accessibility, .deviceControlAndDataAccess] {
            showHelper(grant: .notGranted, pane: pane)
            changeGrant(to: .chosenAppsOnly)

            XCTAssertEqual(controller.shownInstructions, steps(grant: .notGranted, pane: pane))
            controller.dismiss()
        }
    }

    func test_newStepsReplaceTheTextWithoutMovingOrShowingTheWindow() throws {
        let overlay = TestLifetime.retain(PermissionOverlayWindowController(
            hostApp: hostApp,
            instructions: steps(grant: .notGranted),
            onDismiss: {}
        ))
        let window = try XCTUnwrap(overlay.window)
        // Where the user dragged the helper to.
        window.setFrameOrigin(CGPoint(x: 120, y: 90))
        window.layoutIfNeeded()
        let frame = window.frame
        let content = try XCTUnwrap(window.contentView)
        XCTAssertEqual(visibleText(in: content), text(of: steps(grant: .notGranted)))

        overlay.updateInstructions(steps(grant: .chosenAppsOnly))
        window.layoutIfNeeded()

        XCTAssertEqual(visibleText(in: content), text(of: steps(grant: .chosenAppsOnly)))
        XCTAssertIdentical(window.contentView, content, "Rebuilding the content would flash the panel")
        XCTAssertEqual(window.frame, frame)
        XCTAssertFalse(window.isVisible, "New steps must not bring back a hidden helper")
    }

    func test_theStepsAreNeverCutOff() throws {
        for appName in ["Cotabby", "Cotabby Dev"] {
            for permission in CotabbyPermissionKind.allCases {
                for grant in [AccessibilityGrant.notGranted, .chosenAppsOnly] {
                    for isInApplications in [true, false] {
                        try assertNothingIsCutOff(in: .make(
                            for: permission,
                            grant: grant,
                            pane: .systemAndAppProtectionOverride,
                            appName: appName,
                            isInApplications: isInApplications
                        ))
                    }
                }
            }
        }
    }

    private func assertNothingIsCutOff(in instructions: PermissionGuidanceInstructions) throws {
        let overlay = TestLifetime.retain(
            PermissionOverlayWindowController(hostApp: hostApp, instructions: instructions, onDismiss: {})
        )
        let content = try XCTUnwrap(overlay.window?.contentView)
        content.layoutSubtreeIfNeeded()

        for label in textFields(in: content) {
            let needed = try XCTUnwrap(label.cell).cellSize(
                forBounds: CGRect(x: 0, y: 0, width: label.bounds.width, height: .greatestFiniteMagnitude)
            )
            XCTAssertLessThanOrEqual(needed.width, label.bounds.width, label.stringValue)
            XCTAssertLessThanOrEqual(needed.height, label.bounds.height, label.stringValue)
        }
    }

    // MARK: - Where the helper goes

    // Far from any real display, so the panel never shows up on the Mac running the tests. Setting the
    // window's origin directly stands in for the user dragging it.
    private let screen = CGRect(x: 40_000, y: 0, width: 1728, height: 1079)
    private let settingsFrame = CGRect(x: 40_500, y: 300, width: 720, height: 600)
    private let otherScreen = CGRect(x: 41_728, y: 0, width: 1920, height: 1055)
    /// Just above System Settings, clear of its controls.
    private let aboveSettings = CGPoint(x: 40_590, y: 910)

    private func display(_ frame: CGRect, visibleFrame: CGRect? = nil) -> PermissionOverlayPlacement.Display {
        .init(frame: frame, visibleFrame: visibleFrame ?? frame)
    }

    private func automaticOrigin(for settingsFrame: CGRect, visibleFrame: CGRect? = nil) -> CGPoint {
        PermissionOverlayPlacement.outsideWindow(
            settingsFrame: settingsFrame,
            visibleFrame: visibleFrame ?? screen,
            overlaySize: CGSize(width: 540, height: 112)
        )
    }

    private func presentedHelper(
        pane: AccessibilitySettingsPane = .systemAndAppProtectionOverride,
        from source: CGRect? = nil,
        displays: (() -> [PermissionOverlayPlacement.Display])? = nil,
        isMouseButtonDown: @escaping () -> Bool = { false }
    ) throws -> (overlay: PermissionOverlayWindowController, window: NSWindow) {
        let overlay = TestLifetime.retain(PermissionOverlayWindowController(
            hostApp: hostApp,
            instructions: steps(grant: .notGranted, pane: pane),
            displays: displays ?? { [screen = display(screen)] in [screen] },
            isMouseButtonDown: isMouseButtonDown,
            onDismiss: {}
        ))
        addTeardownBlock { @MainActor in overlay.close() }
        overlay.present(from: source, settingsFrame: settingsFrame, visibleFrame: screen)
        return (overlay, try XCTUnwrap(overlay.window))
    }

    func test_aHelperNobodyMovedKeepsToItsAutomaticSpot() throws {
        var displays = [display(screen)]
        let (overlay, window) = try presentedHelper(displays: { displays })
        XCTAssertEqual(window.frame.origin, automaticOrigin(for: settingsFrame))

        // An odd width asks for half a point, which AppKit rounds. That must not look like a drag.
        overlay.updatePosition(with: CGRect(x: 40_500, y: 300, width: 721, height: 600), visibleFrame: screen)

        // Moved near the bottom, then resized so that only the side has room.
        for frame in [
            CGRect(x: 40_500, y: 40, width: 720, height: 600),
            CGRect(x: 40_100, y: 40, width: 720, height: 1000)
        ] {
            overlay.updatePosition(with: frame, visibleFrame: screen)
            XCTAssertEqual(window.frame.origin, automaticOrigin(for: frame))
        }

        // The Dock grows while System Settings stays where it is.
        overlay.updatePosition(with: settingsFrame, visibleFrame: screen)
        let aboveTheDock = CGRect(x: 40_000, y: 200, width: 1728, height: 879)
        displays = [display(screen, visibleFrame: aboveTheDock)]
        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: aboveTheDock)
        XCTAssertEqual(window.frame.origin, automaticOrigin(for: settingsFrame, visibleFrame: aboveTheDock))
        XCTAssertNotEqual(window.frame.origin, automaticOrigin(for: settingsFrame))
    }

    func test_aHelperTheUserMovedComesBackWhereTheyLeftIt() throws {
        var displays = [display(screen)]
        let (overlay, window) = try presentedHelper(displays: { displays })
        window.setFrameOrigin(aboveSettings)

        // Another app, such as the password dialog, comes to the front and goes away again.
        overlay.hide()
        overlay.updatePosition(with: settingsFrame, visibleFrame: screen)

        XCTAssertEqual(window.frame.origin, aboveSettings)
        XCTAssertTrue(window.isVisible)

        // Again, but with a display plugged in meanwhile and no tick between the drag and the switch.
        let elsewhere = CGPoint(x: 40_040, y: 700)
        overlay.present(from: nil, settingsFrame: settingsFrame, visibleFrame: screen)
        window.setFrameOrigin(elsewhere)
        overlay.hide()
        displays.append(display(otherScreen))
        overlay.updatePosition(with: settingsFrame, visibleFrame: screen)

        XCTAssertEqual(window.frame.origin, elsewhere)
    }

    func test_resizingSystemSettings_leavesAHelperTheUserMovedAlone() throws {
        let (overlay, window) = try presentedHelper()
        window.setFrameOrigin(aboveSettings)

        // Dragging the bottom edge down lowers minY although the top of the window stays put.
        let taller = CGRect(x: 40_500, y: 200, width: 720, height: 700)
        overlay.updatePosition(with: taller, visibleFrame: screen)

        XCTAssertEqual(window.frame.origin, aboveSettings)
        XCTAssertFalse(window.frame.intersects(taller))
    }

    func test_aHelperTheUserMovedStaysTheirsWhereverSystemSettingsGoes() throws {
        let (overlay, window) = try presentedHelper()
        window.setFrameOrigin(aboveSettings)

        // The second frame puts the automatic spot exactly where the user left the helper. Being there
        // does not make it automatic again.
        let sameSpot = CGRect(x: 40_500, y: 40, width: 720, height: 860)
        XCTAssertEqual(automaticOrigin(for: sameSpot), aboveSettings)
        for frame in [settingsFrame.offsetBy(dx: 0, dy: -260), sameSpot, settingsFrame] {
            overlay.updatePosition(with: frame, visibleFrame: screen)
        }

        XCTAssertEqual(window.frame.origin, aboveSettings)
    }

    func test_systemSettingsMovedOrResizedUnderAParkedHelper_sendsItToTheAutomaticSpot() throws {
        let moved = settingsFrame.offsetBy(dx: 0, dy: 60)
        let resized = CGRect(x: 40_500, y: 300, width: 720, height: 660)
        for frame in [moved, resized] {
            // Both while the helper is showing and while another app is in front.
            for isHidden in [false, true] {
                let (overlay, window) = try presentedHelper()
                window.setFrameOrigin(aboveSettings)
                if isHidden {
                    overlay.hide()
                }

                overlay.updatePosition(with: frame, visibleFrame: screen)
                XCTAssertEqual(window.frame.origin, automaticOrigin(for: frame))
                XCTAssertFalse(window.frame.intersects(frame))

                // It counts as automatic again, so it goes along with the next move.
                let nearTheBottom = CGRect(x: 40_500, y: 40, width: 720, height: 600)
                overlay.updatePosition(with: nearTheBottom, visibleFrame: screen)
                XCTAssertEqual(window.frame.origin, automaticOrigin(for: nearTheBottom))
            }
        }
    }

    func test_aHelperTheUserParkedOverSystemSettings_staysWhenItMoves() throws {
        var displays = [display(screen)]
        let (overlay, window) = try presentedHelper(displays: { displays })

        // No tick between the drag and the move: the helper was over the window before it moved.
        let overTheTop = CGPoint(x: 40_590, y: 850)
        window.setFrameOrigin(overTheTop)
        let lower = settingsFrame.offsetBy(dx: 0, dy: -20)
        overlay.updatePosition(with: lower, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, overTheTop)

        // Only the displays change.
        displays.append(display(otherScreen))
        overlay.updatePositionIfNeeded(with: lower, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, overTheTop)

        // The window moves clear of the helper, and the user drags the helper over it there. That spot is
        // clear of every earlier frame, so only the latest one shows that the user chose it.
        let farAway = CGRect(x: 40_000, y: 20, width: 720, height: 250)
        overlay.updatePosition(with: farAway, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, overTheTop)
        let overTheBottom = CGPoint(x: 40_100, y: 30)
        window.setFrameOrigin(overTheBottom)
        overlay.hide()
        overlay.updatePosition(with: farAway.offsetBy(dx: 40, dy: 0), visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, overTheBottom)
    }

    func test_systemSettingsDraggedAcrossAParkedHelper_leavesItAlone() throws {
        var isMouseButtonDown = false
        let (overlay, window) = try presentedHelper(isMouseButtonDown: { isMouseButtonDown })
        window.setFrameOrigin(aboveSettings)
        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)

        // Over the helper on the way, clear of it at the end.
        isMouseButtonDown = true
        let end = settingsFrame.offsetBy(dx: 0, dy: -40)
        for frame in [settingsFrame.offsetBy(dx: 0, dy: 60), end] {
            overlay.updatePosition(with: frame, visibleFrame: screen)
        }
        isMouseButtonDown = false
        overlay.updatePositionIfNeeded(with: end, visibleFrame: screen)

        XCTAssertEqual(window.frame.origin, aboveSettings)
    }

    func test_systemSettingsDroppedOnAParkedHelper_sendsItToTheAutomaticSpotOnRelease() throws {
        var isMouseButtonDown = true
        let (overlay, window) = try presentedHelper(isMouseButtonDown: { isMouseButtonDown })
        window.setFrameOrigin(aboveSettings)
        let end = settingsFrame.offsetBy(dx: 0, dy: 60)

        overlay.updatePosition(with: end, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, aboveSettings, "The user has not let go of System Settings yet")

        isMouseButtonDown = false
        overlay.updatePositionIfNeeded(with: end, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, automaticOrigin(for: end))

        // An automatic helper does not wait for the end of a drag.
        isMouseButtonDown = true
        overlay.updatePosition(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, automaticOrigin(for: settingsFrame))
    }

    func test_aHelperParkedOverSystemSettings_staysWhenTheWindowLeavesAndComesBack() throws {
        for isHidden in [false, true] {
            let (overlay, window) = try presentedHelper()
            let overTheTop = CGPoint(x: 40_590, y: 850)
            window.setFrameOrigin(overTheTop)

            overlay.updatePosition(with: settingsFrame.offsetBy(dx: 0, dy: -260), visibleFrame: screen)
            if isHidden {
                overlay.hide()
            }
            overlay.updatePosition(with: settingsFrame, visibleFrame: screen)

            XCTAssertEqual(window.frame.origin, overTheTop)
        }
    }

    func test_aSecondDragDecidesAgainWhetherTheHelperMayCoverSystemSettings() throws {
        let overTheTop = CGPoint(x: 40_590, y: 850)
        let moved = settingsFrame.offsetBy(dx: 0, dy: 60)

        for (first, second, expected) in [
            (aboveSettings, overTheTop, overTheTop),
            (overTheTop, aboveSettings, automaticOrigin(for: moved))
        ] {
            // With the helper showing throughout, and with it hidden right after the second drag.
            for isHidden in [false, true] {
                let (overlay, window) = try presentedHelper()
                window.setFrameOrigin(first)
                overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)

                window.setFrameOrigin(second)
                if isHidden {
                    overlay.hide()
                } else {
                    overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)
                    XCTAssertEqual(window.frame.origin, second)
                }

                overlay.updatePosition(with: moved, visibleFrame: screen)
                XCTAssertEqual(window.frame.origin, expected)
            }
        }
    }

    func test_anUnrelatedDisplayChange_leavesAParkedHelperAlone() throws {
        let aboveTheDock = CGRect(x: 40_000, y: 100, width: 1728, height: 979)
        // Partly past the bottom edge, and the same over a tall Dock.
        for (own, visible) in [(display(screen), screen), (display(screen, visibleFrame: aboveTheDock), aboveTheDock)] {
            var displays = [own]
            let (overlay, window) = try presentedHelper(displays: { displays })
            let parked = CGPoint(x: 40_600, y: -60)
            window.setFrameOrigin(parked)
            overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: visible)

            displays = [own, display(otherScreen)]
            overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: visible)

            XCTAssertEqual(window.frame.origin, parked)
        }
    }

    func test_aHelperDraggedNearlyOffScreen_comesBackOnceTheUserLetsGo() throws {
        var isMouseButtonDown = true
        let (overlay, window) = try presentedHelper(isMouseButtonDown: { isMouseButtonDown })
        let nearlyGone = CGPoint(x: 40_600, y: -90)
        window.setFrameOrigin(nearlyGone)

        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, nearlyGone, "The user is still dragging it")

        isMouseButtonDown = false
        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, automaticOrigin(for: settingsFrame))
    }

    func test_aHelperOnAnUnpluggedDisplayComesBack() throws {
        var displays = [display(screen), display(otherScreen)]
        let (overlay, window) = try presentedHelper(displays: { displays })
        let dragged = CGPoint(x: 42_400, y: 500)
        window.setFrameOrigin(dragged)

        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, dragged, "Nothing changed yet")

        displays = [display(screen)]
        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, automaticOrigin(for: settingsFrame))

        // It is back at the automatic spot, so it keeps to it again.
        let nearTheBottom = CGRect(x: 40_500, y: 40, width: 720, height: 600)
        overlay.updatePosition(with: nearTheBottom, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, automaticOrigin(for: nearTheBottom))
    }

    func test_macOSMovingTheHelperOffALostDisplayDoesNotCountAsAMoveByTheUser() throws {
        var displays = [display(screen), display(otherScreen)]
        let (overlay, window) = try presentedHelper(displays: { displays })

        displays = [display(screen)]
        window.setFrameOrigin(CGPoint(x: 40_700, y: 400))
        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)

        XCTAssertEqual(window.frame.origin, automaticOrigin(for: settingsFrame))
    }

    func test_macOSMovingAParkedHelperOverSystemSettingsDoesNotCountAsAMoveByTheUser() throws {
        var displays = [display(screen), display(otherScreen)]
        var isMouseButtonDown = false
        let (overlay, window) = try presentedHelper(
            displays: { displays },
            isMouseButtonDown: { isMouseButtonDown }
        )
        window.setFrameOrigin(aboveSettings)
        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)

        // The button is down, so the display change alone does not send the helper back yet.
        isMouseButtonDown = true
        displays = [display(screen)]
        window.setFrameOrigin(CGPoint(x: 40_700, y: 400))
        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)
        isMouseButtonDown = false
        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)

        XCTAssertEqual(window.frame.origin, automaticOrigin(for: settingsFrame))
    }

    func test_aFlyInDoesNotCountAsAMoveByTheUserButADragAfterItDoes() throws {
        let button = CGRect(x: 40_040, y: 900, width: 200, height: 44)
        let (overlay, window) = try presentedHelper(from: button)

        // Cut short: the window stops somewhere on the way.
        overlay.hide()
        XCTAssertNotEqual(window.frame.origin, automaticOrigin(for: settingsFrame))
        overlay.updatePosition(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, automaticOrigin(for: settingsFrame))

        // Completed. A display link does not fire for a window that is on no display, so take the last
        // step by hand once the time is up.
        overlay.present(from: button, settingsFrame: settingsFrame, visibleFrame: screen)
        RunLoop.main.run(until: Date().addingTimeInterval(PermissionOverlayLaunchAnimation.duration + 0.05))
        let displayLinkDidFire = Selector(("displayLinkDidFire:"))
        overlay.perform(displayLinkDidFire, with: window.displayLink(target: overlay, selector: displayLinkDidFire))
        XCTAssertEqual(window.frame.origin, automaticOrigin(for: settingsFrame))

        window.setFrameOrigin(aboveSettings)
        overlay.updatePosition(with: settingsFrame.offsetBy(dx: 60, dy: 0), visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, aboveSettings)
    }

    func test_beforeMacOS27Point3_theDragHelperAlwaysReturnsToTheList() throws {
        var displays = [display(screen)]
        let (overlay, window) = try presentedHelper(pane: .accessibility, displays: { displays })
        let overTheList = window.frame.origin
        let elsewhere = CGPoint(x: 40_040, y: 700)
        window.setFrameOrigin(elsewhere)

        displays = []
        overlay.updatePositionIfNeeded(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, elsewhere, "Only the tracker moves the drag helper")

        overlay.updatePosition(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, overTheList)
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(textFields(in:))
    }

    private func visibleText(in view: NSView) -> Set<String> {
        let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
        return view.subviews.reduce(into: Set(own)) { $0.formUnion(visibleText(in: $1)) }
    }

    private func text(of instructions: PermissionGuidanceInstructions) -> Set<String> {
        switch instructions {
        case .dragIntoList(let title): [title]
        case .addWithButton(let title, let detail): [title, detail]
        }
    }
}
