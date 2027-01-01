import XCTest
@testable import Cotabby

final class NewInterfaceFlagTests: XCTestCase {
    func test_releasedAppKeepsTheCurrentInterfaceByDefault() {
        // The test host is the `Cotabby` target, the one users get.
        XCTAssertFalse(NewInterfaceFlag.defaultValue)
    }

    func test_savedChoiceWinsOverTheDefault() {
        let defaults = IsolatedUserDefaults.make()

        XCTAssertTrue(NewInterfaceFlag.isEnabled(in: defaults, defaultValue: true))
        defaults.set(false, forKey: NewInterfaceFlag.defaultsKey)
        XCTAssertFalse(NewInterfaceFlag.isEnabled(in: defaults, defaultValue: true))
        defaults.set(true, forKey: NewInterfaceFlag.defaultsKey)
        XCTAssertTrue(NewInterfaceFlag.isEnabled(in: defaults, defaultValue: false))
    }
}
