import ApplicationServices
import CoreGraphics
import Foundation

extension AXTextGeometryResolver {
    /// Every question about the caret that `resolveCaretRect` puts to the host in Branches 1 to 1.5,
    /// where the host still answers with real text geometry, and that `ChromiumCaretReader` asks on top.
    ///
    /// A value of closures for the reason `LineGeometryQueries` is one: which of these a host is asked,
    /// and how often, is part of the contract, and only a stand-in host can prove it. The resolver
    /// builds the real ones per resolution; nothing here outlives the poll. Boxes are in Accessibility
    /// (top-left) coordinates, as answered.
    struct CaretQueries {
        /// Also carries `AXBoundsForRange`, which the previous character and the zero-length caret use.
        let line: LineGeometryQueries
        /// `AXStringForRange`.
        let stringForRange: (NSRange) -> String?
        /// `AXSelectedTextMarkerRange` and its box: two round trips.
        let markerCaret: () -> AXHelper.TextMarkerCaret?
        /// `AXSelectedTextMarkerRange` alone.
        let selectedMarkerRange: () -> CFTypeRef?
        /// See `AXHelper.characterBox(beforeCaret:on:)`: two round trips.
        let characterBoxBeforeMarker: (CFTypeRef) -> CGRect?
        /// See `AXHelper.lineText(beforeCaret:on:)`: two round trips.
        let lineTextBeforeMarker: (CFTypeRef) -> String?
        /// Pixels per point of the display a Cocoa rect is on. Answered from the display cache, not by
        /// the host; it is here so a test can place the caret on a display of any density.
        let displayScale: (CGRect) -> CGFloat?

        /// The real queries against `element`.
        static func accessibility(_ element: AXUIElement) -> CaretQueries {
            CaretQueries(
                line: .accessibility(element),
                stringForRange: { range in
                    AXHelper.parameterizedStringValue(
                        for: kAXStringForRangeParameterizedAttribute as CFString, range: range, on: element
                    )
                },
                markerCaret: { AXHelper.textMarkerCaret(on: element) },
                selectedMarkerRange: { AXHelper.selectedTextMarkerRange(on: element) },
                characterBoxBeforeMarker: { AXHelper.characterBox(beforeCaret: $0, on: element) },
                lineTextBeforeMarker: { AXHelper.lineText(beforeCaret: $0, on: element) },
                displayScale: AXHelper.displayScale(at:)
            )
        }
    }
}
