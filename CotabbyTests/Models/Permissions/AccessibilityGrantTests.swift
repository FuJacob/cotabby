import XCTest
@testable import Cotabby

/// Tests for reducing macOS's two trust answers to one state. The case that matters is the partial
/// grant, where the plain trust check says yes although Cotabby cannot see any typing.
final class AccessibilityGrantTests: XCTestCase {
    func test_untrusted_isNotGrantedWhateverTheAllAppsCheckSays() {
        for allApps in [nil, false, true] as [Bool?] {
            XCTAssertEqual(AccessibilityGrant.resolve(isTrusted: false, isTrustedForAllApps: allApps), .notGranted)
        }
    }

    func test_trustedForChosenAppsOnly_isNotFull() {
        XCTAssertEqual(AccessibilityGrant.resolve(isTrusted: true, isTrustedForAllApps: false), .chosenAppsOnly)
    }

    func test_trustedForAllApps_isFull() {
        XCTAssertEqual(AccessibilityGrant.resolve(isTrusted: true, isTrustedForAllApps: true), .full)
    }

    func test_trustedOnAMacOSWithoutTheAllAppsCheck_isFull() {
        // Before 27.3 a grant always covers every app. Reading "no answer" as "limited" would lock
        // out every existing user.
        XCTAssertEqual(AccessibilityGrant.resolve(isTrusted: true, isTrustedForAllApps: nil), .full)
    }

    func test_onlyAPartialGrantHasANotice() {
        XCTAssertNil(AccessibilityGrant.notGranted.limitedAccessNotice)
        XCTAssertNil(AccessibilityGrant.full.limitedAccessNotice)
        XCTAssertEqual(
            AccessibilityGrant.chosenAppsOnly.limitedAccessNotice?.contains("Override System Protections"),
            true
        )
    }
}
