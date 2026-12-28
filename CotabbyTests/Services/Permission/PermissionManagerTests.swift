import AppKit
import Combine
import XCTest
@testable import Cotabby

/// Tests for how a partial Accessibility grant is published. The grant is injected because a test
/// process cannot change its own macOS permissions.
@MainActor
final class PermissionManagerTests: XCTestCase {
    private var grant = AccessibilityGrant.notGranted

    private func makeManager() -> PermissionManager {
        PermissionManager(readAccessibilityGrant: { [unowned self] in self.grant })
    }

    func test_chosenAppsOnly_doesNotCountAsGranted() {
        grant = .chosenAppsOnly
        let manager = makeManager()

        XCTAssertFalse(manager.accessibilityGranted)
        XCTAssertFalse(manager.isGranted(.accessibility))
        XCTAssertFalse(manager.requiredPermissionsGranted)
        XCTAssertNotNil(manager.limitedAccessNotice(for: .accessibility))
        XCTAssertNil(manager.limitedAccessNotice(for: .screenRecording))
    }

    func test_wideningAPartialGrant_isPickedUpOnRefresh() {
        grant = .chosenAppsOnly
        let manager = makeManager()

        grant = .full
        manager.refresh()

        XCTAssertTrue(manager.requiredPermissionsGranted)
        XCTAssertNil(manager.limitedAccessNotice(for: .accessibility))
    }

    func test_grantedPublisher_onlyEmitsWhenTheAnswerForSubscribersChanges() {
        let manager = makeManager()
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

        grant = .chosenAppsOnly
        manager.refresh()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        grant = .full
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
    private var grant = AccessibilityGrant.notGranted
    private var listingRequests = 0
    private var controller: PermissionGuidanceController!
    private let hostApp = PermissionHostApp(displayName: "Cotabby", bundleURL: Bundle.main.bundleURL, icon: NSImage())

    override func tearDown() {
        controller?.dismiss()
        controller = nil
        super.tearDown()
    }

    private func showHelper(
        for permission: CotabbyPermissionKind = .accessibility,
        grant initialGrant: AccessibilityGrant,
        pane: AccessibilitySettingsPane = .systemAndAppProtectionOverride
    ) {
        grant = initialGrant
        listingRequests = 0
        let manager = PermissionManager(
            readAccessibilityGrant: { [unowned self] in self.grant },
            requestPostEventAccess: { [unowned self] in self.listingRequests += 1 }
        )
        controller = PermissionGuidanceController(permissionManager: manager, hostApp: hostApp, pane: pane)
        controller.beginSession(for: permission)
        controller.refreshOverlay()
    }

    private func changeGrant(to newGrant: AccessibilityGrant) {
        grant = newGrant
        controller.refreshOverlay()
    }

    private func steps(
        grant: AccessibilityGrant,
        pane: AccessibilitySettingsPane = .systemAndAppProtectionOverride
    ) -> PermissionGuidanceInstructions {
        .make(for: .accessibility, grant: grant, pane: pane, appName: hostApp.displayName)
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
        XCTAssertEqual(listingRequests, 0, "Asking while Cotabby is still listed could use up the request")

        changeGrant(to: .notGranted)
        controller.refreshOverlay()
        controller.refreshOverlay()

        XCTAssertEqual(listingRequests, 1)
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

            XCTAssertEqual(listingRequests, 0, "\(permission) on \(pane)")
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
        let overlay = PermissionOverlayWindowController(
            hostApp: hostApp,
            instructions: steps(grant: .notGranted),
            onDismiss: {}
        )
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
                    let overlay = PermissionOverlayWindowController(
                        hostApp: hostApp,
                        instructions: .make(
                            for: permission, grant: grant, pane: .systemAndAppProtectionOverride, appName: appName
                        ),
                        onDismiss: {}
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
            }
        }
    }

    // MARK: - Where the helper goes

    // Far from any real display, so the panel never shows up on the Mac running the tests.
    private let screen = CGRect(x: 40_000, y: 0, width: 1728, height: 1079)
    private let settingsFrame = CGRect(x: 40_500, y: 300, width: 720, height: 600)

    private func presentedHelper(
        pane: AccessibilitySettingsPane = .systemAndAppProtectionOverride,
        displays: @escaping () -> [CGRect]
    ) throws -> (overlay: PermissionOverlayWindowController, window: NSWindow) {
        let overlay = PermissionOverlayWindowController(
            hostApp: hostApp,
            instructions: steps(grant: .notGranted, pane: pane),
            displays: displays,
            onDismiss: {}
        )
        addTeardownBlock { @MainActor in overlay.close() }
        overlay.present(from: nil, settingsFrame: settingsFrame, visibleFrame: screen)
        return (overlay, try XCTUnwrap(overlay.window))
    }

    func test_aHelperTheUserMovedComesBackWhereTheyLeftIt() throws {
        let (overlay, window) = try presentedHelper(displays: { [screen] in [screen] })
        let dragged = CGPoint(x: 40_040, y: 700)
        window.setFrameOrigin(dragged)

        // Another app, such as the password dialog, comes to the front and goes away again.
        overlay.hide()
        overlay.updatePosition(with: settingsFrame, visibleFrame: screen)

        XCTAssertEqual(window.frame.origin, dragged)
        XCTAssertTrue(window.isVisible)
    }

    func test_aHelperTheUserMovedFollowsTheSettingsWindow() throws {
        let (overlay, window) = try presentedHelper(displays: { [screen] in [screen] })
        window.setFrameOrigin(CGPoint(x: 40_040, y: 700))

        for step in 1...3 {
            let distance = CGFloat(step * 20)
            overlay.updatePosition(with: settingsFrame.offsetBy(dx: distance, dy: 0), visibleFrame: screen)
            XCTAssertEqual(window.frame.origin, CGPoint(x: 40_040 + distance, y: 700))
        }
    }

    func test_aHelperOnAnUnpluggedDisplayComesBack() throws {
        let external = CGRect(x: 41_728, y: 0, width: 1920, height: 1055)
        var displays = [screen, external]
        let (overlay, window) = try presentedHelper(displays: { displays })
        let automatic = window.frame.origin
        let dragged = CGPoint(x: 42_400, y: 500)
        window.setFrameOrigin(dragged)

        overlay.updatePositionIfDisplaysChanged(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, dragged, "Nothing changed yet")

        displays = [screen]
        overlay.updatePositionIfDisplaysChanged(with: settingsFrame, visibleFrame: screen)
        XCTAssertEqual(window.frame.origin, automatic)
    }

    func test_aFlyInCutShortDoesNotCountAsAMoveByTheUser() throws {
        let (overlay, window) = try presentedHelper(displays: { [screen] in [screen] })
        let automatic = window.frame.origin
        let button = CGRect(x: 40_040, y: 900, width: 200, height: 44)

        overlay.present(from: button, settingsFrame: settingsFrame, visibleFrame: screen)
        overlay.hide()
        overlay.updatePosition(with: settingsFrame, visibleFrame: screen)

        XCTAssertEqual(window.frame.origin, automatic)
    }

    func test_beforeMacOS27Point3_theDragHelperAlwaysReturnsToTheList() throws {
        var displays = [screen]
        let (overlay, window) = try presentedHelper(pane: .accessibility, displays: { displays })
        let overTheList = window.frame.origin
        let elsewhere = CGPoint(x: 40_040, y: 700)
        window.setFrameOrigin(elsewhere)

        displays = []
        overlay.updatePositionIfDisplaysChanged(with: settingsFrame, visibleFrame: screen)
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
