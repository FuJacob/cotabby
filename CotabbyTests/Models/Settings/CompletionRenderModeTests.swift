import XCTest
@testable import Cotabby

/// Tests for the render-mode diagnostics vocabulary: the log label, which embeds the mirror
/// reason's raw value.
final class CompletionRenderModeTests: XCTestCase {
    func test_label_namesInlineOrMirrorWithItsReason() {
        XCTAssertEqual(CompletionRenderMode.inline.label, "inline")
        XCTAssertEqual(CompletionRenderMode.mirror(reason: .caretMidLine).label, "mirror(caretMidLine)")
        XCTAssertEqual(
            CompletionRenderMode.mirror(reason: .caretGeometryEstimated).label,
            "mirror(caretGeometryEstimated)"
        )
    }
}
