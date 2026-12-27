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
