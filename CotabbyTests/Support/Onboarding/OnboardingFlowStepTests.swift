import XCTest
@testable import Cotabby

/// Pins the numbers setup progress is stored under. If this fails because steps were reordered or inserted,
/// the progress key must move to a fresh name at the same time.
final class OnboardingFlowStepTests: XCTestCase {
    func test_rawValues_pinThePersistedNumberingScheme() {
        // These exact indices are what `cotabbyOnboardingProgressStep2` stores on disk.
        XCTAssertEqual(WelcomeStep.welcome.rawValue, 0)
        XCTAssertEqual(WelcomeStep.permissions.rawValue, 1)
        XCTAssertEqual(WelcomeStep.template.rawValue, 2)
        XCTAssertEqual(WelcomeStep.personalize.rawValue, 3)
        XCTAssertEqual(WelcomeStep.keybind.rawValue, 4)
        XCTAssertEqual(WelcomeStep.done.rawValue, 5)
        XCTAssertEqual(WelcomeStep.allCases.count, 6)
    }
}
