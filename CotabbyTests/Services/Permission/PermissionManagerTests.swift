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
        let manager = PermissionManager(readAccessibilityGrant: { [unowned self] in self.grant })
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

        // Cotabby is off the list now, so "Remove Cotabby" is done and adding it is what is left.
        changeGrant(to: .notGranted)

        XCTAssertEqual(controller.shownInstructions, steps(grant: .notGranted))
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
