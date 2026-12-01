import XCTest
@testable import Cotabby

/// Pins the refresh cadence rules: only edits keep a field's screen refresh alive, and failing
/// captures back off up to a cap and recover after one success.
final class VisualContextRefreshPacingTests: XCTestCase {
    private let base: UInt64 = 3_000_000_000

    func test_sessionStartCountsAsActivity() {
        let pacing = VisualContextRefreshPacing(startedAt: 100, fieldText: "Hello")
        XCTAssertFalse(pacing.isIdle(at: 114.9, cutoff: 15))
        XCTAssertTrue(pacing.isIdle(at: 115, cutoff: 15))
    }

    func test_onlyChangedTextRenewsActivity() {
        var pacing = VisualContextRefreshPacing(startedAt: 100, fieldText: "Hello")
        XCTAssertFalse(pacing.noteFieldText("Hello", at: 110, secondsSinceKeyDown: 0), "A repeated focus poll is not an edit")
        XCTAssertTrue(pacing.isIdle(at: 115, cutoff: 15))

        XCTAssertTrue(pacing.noteFieldText("Hello w", at: 112, secondsSinceKeyDown: 0))
        XCTAssertFalse(pacing.isIdle(at: 126, cutoff: 15))
        XCTAssertTrue(pacing.isIdle(at: 127, cutoff: 15))
    }

    func test_textTheHostChangedWithoutAKeyPressIsNotAnEdit() {
        var pacing = VisualContextRefreshPacing(startedAt: 100, fieldText: "$ make")
        XCTAssertFalse(
            pacing.noteFieldText("$ make\nCompiling", at: 110, secondsSinceKeyDown: 30),
            "A terminal printing output is not the user writing"
        )
        XCTAssertTrue(pacing.isIdle(at: 115, cutoff: 15))

        XCTAssertTrue(pacing.noteFieldText("$ make\nCompiling\n$ g", at: 116, secondsSinceKeyDown: 0.1))
        XCTAssertFalse(pacing.isIdle(at: 130, cutoff: 15))
    }

    func test_failuresDoubleTheDelayUpToTheCap() {
        var pacing = VisualContextRefreshPacing(startedAt: 0, fieldText: nil)
        XCTAssertEqual(pacing.refreshDelay(baseNanoseconds: base), base)
        var delays: [UInt64] = []
        for _ in 0..<6 {
            pacing.recordCaptureFailed()
            delays.append(pacing.refreshDelay(baseNanoseconds: base))
        }
        XCTAssertEqual(delays, [
            6_000_000_000, 12_000_000_000, 24_000_000_000,
            30_000_000_000, 30_000_000_000, 30_000_000_000
        ])
    }

    func test_oneSuccessResetsTheBackoff() {
        var pacing = VisualContextRefreshPacing(startedAt: 0, fieldText: nil)
        pacing.recordCaptureFailed()
        pacing.recordCaptureFailed()
        pacing.recordCaptureSucceeded()
        XCTAssertEqual(pacing.refreshDelay(baseNanoseconds: base), base)
    }

    func test_capNeverShortensASlowerBaseInterval() {
        var pacing = VisualContextRefreshPacing(startedAt: 0, fieldText: nil)
        let slowBase: UInt64 = 45_000_000_000
        pacing.recordCaptureFailed()
        XCTAssertEqual(pacing.refreshDelay(baseNanoseconds: slowBase), slowBase)
    }
}
