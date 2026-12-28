import XCTest
@testable import Cotabby

final class ScreenSessionProbeTests: XCTestCase {
    func test_missingSnapshotIsUndetermined() {
        XCTAssertNil(ScreenSessionProbe.isScreenLocked(in: nil))
    }

    /// macOS drops the key when the screen is unlocked, so an unlocked session has a snapshot
    /// with other keys and no lock flag.
    func test_snapshotWithoutLockKeyMeansUnlocked() {
        XCTAssertEqual(ScreenSessionProbe.isScreenLocked(in: [:]), false)
        XCTAssertEqual(ScreenSessionProbe.isScreenLocked(in: ["kCGSSessionUserIDKey": 501]), false)
    }

    func test_onConsoleFlagIsNilWhenAbsent() {
        XCTAssertNil(ScreenSessionProbe.isOnConsole(in: nil))
        XCTAssertNil(ScreenSessionProbe.isOnConsole(in: [:]))
        XCTAssertEqual(ScreenSessionProbe.isOnConsole(in: [ScreenSessionProbe.onConsoleKey: true]), true)
        XCTAssertEqual(ScreenSessionProbe.isOnConsole(in: [ScreenSessionProbe.onConsoleKey: false]), false)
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
