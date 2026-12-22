import ApplicationServices
import CoreGraphics
import Foundation
@testable import Cotabby

/// Stands in for a host's caret answers and records every question in order. Each question is a
/// synchronous call into another app in production, so tests assert on `calls` as well as on the caret.
/// Boxes are in Accessibility (top-left) coordinates, as a host answers them.
@MainActor
final class ScriptedCaretHost {
    private(set) var calls: [String] = []
    /// `AXBoundsForRange` answers by range; a missing range is a query the host declines.
    var bounds: [NSRange: CGRect] = [:]
    /// The line every offset is reported on, when the host answers line queries.
    var line: (index: Int, range: NSRange)?
    var markerCaretBox: CGRect?
    var characterBoxBeforeMarker: CGRect?
    var lineTextBeforeMarker: String?
    var displayScale: CGFloat? = 2

    var queries: AXTextGeometryResolver.CaretQueries {
        // Markers are opaque to the code under test, so any CF object can stand in for one.
        let marker = "marker" as CFString
        return AXTextGeometryResolver.CaretQueries(
            line: AXTextGeometryResolver.LineGeometryQueries(
                lineForIndex: { _ in self.record("line", self.line?.index) },
                rangeForLine: { _ in self.record("line range", self.line?.range) },
                boundsForRange: { self.record("bounds \($0.location)+\($0.length)", self.bounds[$0]) }
            ),
            stringForRange: { _ in self.record("string", nil) },
            markerCaret: {
                self.record("marker caret", self.markerCaretBox.map { AXHelper.TextMarkerCaret(range: marker, box: $0) })
            },
            selectedMarkerRange: { self.record("marker", marker) },
            characterBoxBeforeMarker: { _ in self.record("character", self.characterBoxBeforeMarker) },
            lineTextBeforeMarker: { _ in self.record("line text", self.lineTextBeforeMarker) },
            displayScale: { _ in self.displayScale }
        )
    }

    private func record<Answer>(_ call: String, _ answer: Answer) -> Answer {
        calls.append(call)
        return answer
    }
}
