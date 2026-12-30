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
    var markerCaretBox: CGRect?
    var characterBoxBeforeMarker: CGRect?

    var queries: AXTextGeometryResolver.CaretQueries {
        // Markers are opaque to the code under test, so any CF object can stand in for one.
        let marker = "marker" as CFString
        return AXTextGeometryResolver.CaretQueries(
            boundsForRange: { self.record("bounds \($0.location)+\($0.length)", self.bounds[$0]) },
            markerCaret: {
                self.record("marker caret", self.markerCaretBox.map { AXHelper.TextMarkerCaret(range: marker, box: $0) })
            },
            characterBoxBeforeMarker: { _ in self.record("character", self.characterBoxBeforeMarker) }
        )
    }

    private func record<Answer>(_ call: String, _ answer: Answer) -> Answer {
        calls.append(call)
        return answer
    }
}
