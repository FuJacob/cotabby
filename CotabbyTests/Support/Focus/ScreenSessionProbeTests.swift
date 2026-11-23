import XCTest
@testable import Cotabby

final class ScreenSessionProbeTests: XCTestCase {
    func test_missingSnapshotIsUndetermined() {
        XCTAssertNil(ScreenSessionProbe.isScreenLocked(in: nil))
        XCTAssertNil(ScreenSessionProbe.isScreenLocked(in: [:]))
    }

    func test_booleanLockFlag() {
        XCTAssertEqual(
            ScreenSessionProbe.isScreenLocked(in: [ScreenSessionProbe.screenIsLockedKey: true]),
            true
        )
        XCTAssertEqual(
            ScreenSessionProbe.isScreenLocked(in: [ScreenSessionProbe.screenIsLockedKey: false]),
            false
        )
    }

    func test_numberLockFlag() {
        XCTAssertEqual(
            ScreenSessionProbe.isScreenLocked(in: [ScreenSessionProbe.screenIsLockedKey: NSNumber(value: 1)]),
            true
        )
        XCTAssertEqual(
            ScreenSessionProbe.isScreenLocked(in: [ScreenSessionProbe.screenIsLockedKey: NSNumber(value: 0)]),
            false
        )
    }
}
