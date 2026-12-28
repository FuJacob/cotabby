import CoreGraphics
import XCTest
@testable import Cotabby

/// Covers the `CaretGeometrySelector` branches that the resolver-level selection tests in
/// `FocusSnapshotResolverSelectionTests` do not: the deep result's own labeling and pass-through
/// measurements, a missing primary rect, `.layoutEstimated` primaries, and label formatting.
final class CaretGeometrySelectorTests: XCTestCase {
    private let primaryRect = CGRect(x: 10, y: 20, width: 2, height: 16)
    private let deepRect = CGRect(x: 100, y: 120, width: 2, height: 16)
    private let primaryEdges = ObservedContentEdges(leftX: 8, topY: 40, isRunMeasured: true)
    private let deepEdges = ObservedContentEdges(leftX: 96, topY: nil)

    // MARK: - shouldSearchDeep

    func test_shouldSearchDeep_demotedPrimaryNeverSearchesEvenWithoutARect() {
        // The allow-flag guard runs before the missing-rect check: a resolver that already walked
        // the descendants must not trigger a second walk just because it produced nothing.
        XCTAssertFalse(CaretGeometrySelector.shouldSearchDeep(
            primaryRect: nil,
            primaryQuality: nil,
            primaryAllowsDeepSearch: false
        ))
    }

    func test_shouldSearchDeep_layoutEstimatedPrimaryIsTreatedAsWeak() {
        XCTAssertTrue(CaretGeometrySelector.shouldSearchDeep(
            primaryRect: primaryRect,
            primaryQuality: .layoutEstimated
        ))
    }

    // MARK: - select

    func test_select_deepResultIsUsedWhenThePrimaryHasNoRect() throws {
        // Even an `.exact` label on the primary cannot win without a rect to ship.
        let selected = try XCTUnwrap(CaretGeometrySelector.select(
            primaryRect: nil,
            primaryQuality: .exact,
            primaryObservedCharWidth: 7,
            primaryObservedContentEdges: primaryEdges,
            deepResult: CaretGeometryResult(
                rect: deepRect,
                quality: .derived,
                observedCharWidth: 6,
                observedContentEdges: deepEdges,
                sourceDetail: .runsAligned
            )
        ))

        XCTAssertEqual(selected, CaretGeometrySelector.Selected(
            rect: deepRect,
            source: "derived deep (runs-aligned)",
            quality: .derived,
            observedCharWidth: 6,
            observedContentEdges: deepEdges,
            sourceDetail: .runsAligned
        ))
    }

    func test_select_primaryWinnersCarryThePrimaryMeasurementsNotTheDeepOnes() throws {
        for quality in [CaretGeometryQuality.exact, .derived] {
            let selected = try XCTUnwrap(CaretGeometrySelector.select(
                primaryRect: primaryRect,
                primaryQuality: quality,
                primaryObservedCharWidth: 7,
                primaryObservedContentEdges: primaryEdges,
                deepResult: CaretGeometryResult(rect: deepRect, quality: .exact, observedCharWidth: 4, observedContentEdges: deepEdges)
            ))

            XCTAssertEqual(selected.rect, primaryRect, "\(quality)")
            XCTAssertEqual(selected.observedCharWidth, 7, "\(quality)")
            XCTAssertEqual(selected.observedContentEdges, primaryEdges, "\(quality)")
        }
    }

    func test_select_layoutEstimatedPrimaryYieldsToDeepAndOtherwiseFallsBackWithItsOwnLabel() throws {
        let toDeep = try XCTUnwrap(CaretGeometrySelector.select(
            primaryRect: primaryRect,
            primaryQuality: .layoutEstimated,
            primaryObservedCharWidth: nil,
            deepResult: CaretGeometryResult(rect: deepRect, quality: .estimated)
        ))
        XCTAssertEqual(toDeep.rect, deepRect)
        XCTAssertEqual(toDeep.source, "estimated deep")

        let fallback = try XCTUnwrap(CaretGeometrySelector.select(
            primaryRect: primaryRect,
            primaryQuality: .layoutEstimated,
            primaryObservedCharWidth: 5,
            primaryObservedContentEdges: primaryEdges,
            primarySourceDetail: .wrappedRun,
            deepResult: nil
        ))
        XCTAssertEqual(fallback, CaretGeometrySelector.Selected(
            rect: primaryRect,
            source: "layout-estimated primary-fallback (wrapped-run)",
            quality: .layoutEstimated,
            observedCharWidth: 5,
            observedContentEdges: primaryEdges,
            sourceDetail: .wrappedRun
        ))
    }

    func test_select_aSourceWithoutDetailKeepsItsBareLabel() throws {
        let primary = try XCTUnwrap(CaretGeometrySelector.select(
            primaryRect: primaryRect,
            primaryQuality: .derived,
            primaryObservedCharWidth: nil,
            deepResult: nil
        ))
        XCTAssertEqual(primary.source, "derived primary")
        XCTAssertNil(primary.sourceDetail)

        let deep = try XCTUnwrap(CaretGeometrySelector.select(
            primaryRect: nil,
            primaryQuality: nil,
            primaryObservedCharWidth: nil,
            deepResult: CaretGeometryResult(rect: deepRect, quality: .exact)
        ))
        XCTAssertEqual(deep.source, "exact deep")
        XCTAssertNil(deep.sourceDetail)
    }

    /// The correction may come and go between two polls of one caret (a query that timed out). What is
    /// compared across polls must not see that: read as text, it would throw away or skew the width
    /// `CaretAdvanceSampler` measures.
    func test_select_theHostsOwnCaretXSurvivesTheRoundingCorrection() throws {
        func select(x: CGFloat, correction: CGFloat, quality: CaretGeometryQuality = .exact) throws -> CaretGeometrySelector.Selected {
            try XCTUnwrap(CaretGeometrySelector.select(
                primaryRect: CGRect(x: x, y: 20, width: 2, height: 18),
                primaryQuality: quality,
                primaryObservedCharWidth: nil,
                primaryRoundingCorrection: correction,
                deepResult: quality == .exact ? nil : CaretGeometryResult(rect: deepRect, quality: .derived)
            ))
        }
        let corrected = try select(x: 100.25, correction: -0.75)
        XCTAssertEqual(corrected.rect.minX, 100.25)
        XCTAssertEqual(corrected.hostCaretX, 101)
        XCTAssertEqual(try select(x: 101, correction: 0).hostCaretX, corrected.hostCaretX)

        // The correction belongs to the primary caret, not to a descendant's that replaced it.
        XCTAssertEqual(try select(x: 100.25, correction: -0.75, quality: .estimated).hostCaretX, deepRect.minX)
    }
}
