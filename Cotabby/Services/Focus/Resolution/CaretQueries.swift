import ApplicationServices
import CoreGraphics
import Foundation

extension AXTextGeometryResolver {
    /// The questions about the caret that `resolveCaretRect` puts to the host in Branches 1 to 1.5,
    /// where the host still answers with real text geometry.
    ///
    /// A value of closures for the reason `LineGeometryQueries` is one: each question is a synchronous
    /// call into the focused app on the main thread, so which ones are asked, and how often, is part of
    /// the contract, and only a stand-in host can prove it. The resolver builds the real ones per
    /// resolution; nothing here outlives the poll. Boxes are in Accessibility (top-left) coordinates,
    /// as answered.
    struct CaretQueries {
        /// `AXBoundsForRange`: one round trip.
        let boundsForRange: (NSRange) -> CGRect?
        /// `AXSelectedTextMarkerRange` and its box: two round trips.
        let markerCaret: () -> AXHelper.TextMarkerCaret?
        /// See `AXHelper.characterBox(beforeCaret:on:)`: two round trips.
        let characterBoxBeforeMarker: (CFTypeRef) -> CGRect?

        /// The real queries against `element`.
        static func accessibility(_ element: AXUIElement) -> CaretQueries {
            CaretQueries(
                boundsForRange: { range in
                    AXHelper.parameterizedRectValue(
                        for: kAXBoundsForRangeParameterizedAttribute as CFString, range: range, on: element
                    )
                },
                markerCaret: { AXHelper.textMarkerCaret(on: element) },
                characterBoxBeforeMarker: { AXHelper.characterBox(beforeCaret: $0, on: element) }
            )
        }
    }
}
