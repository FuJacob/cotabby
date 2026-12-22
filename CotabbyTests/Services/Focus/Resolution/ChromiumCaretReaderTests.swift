import CoreGraphics
import XCTest
@testable import Cotabby

/// What the reader asks a host, and how often. Every question is a synchronous call into the focused
/// app on the main thread, so the calls are part of the contract, not a detail.
@MainActor
final class ChromiumCaretReaderTests: XCTestCase {
    private let previous = CGRect(x: 92, y: 500, width: 9, height: 18)
    private let caret = CGRect(x: 100, y: 500, width: 0, height: 18)
    private let caretOnNextLine = CGRect(x: 20, y: 524, width: 0, height: 18)
    private let marker = "marker" as CFString

    private func reader(
        _ host: ScriptedCaretHost,
        readsTextMarkers: Bool = true,
        isSingleLineField: Bool = false,
        selection: NSRange = NSRange(location: 5, length: 0),
        previousCharacter: Character? = "o"
    ) -> ChromiumCaretReader? {
        ChromiumCaretReader(
            support: ChromiumCaretReader.Support(readsTextMarkers: readsTextMarkers, isSingleLineField: isSingleLineField),
            selection: selection, previousCharacter: previousCharacter, queries: host.queries, anchorFrame: nil
        )
    }

    /// A text field's caret, with the zero-length question asked the way the resolver asks it.
    private func fieldCaret(_ host: ScriptedCaretHost, _ reader: ChromiumCaretReader?) -> CGRect? {
        reader?.correctedCaret(previousCharacterBox: cocoa(previous)) {
            host.queries.line.boundsForRange(NSRange(location: 5, length: 0))
        }
    }

    private func cocoa(_ box: CGRect) -> CGRect {
        AXHelper.validatedCocoaTextRect(fromAccessibilityRect: box, anchorFrame: nil)
    }

    // MARK: - Which elements and carets are read at all

    private let markerQueries: Set<String> = [
        "AXPreviousTextMarkerForTextMarker", "AXTextMarkerRangeForUnorderedTextMarkers",
        "AXLineTextMarkerRangeForTextMarker", "AXStringForTextMarkerRange"
    ]

    private func support(
        role: String = "AXTextArea", attributes: Set<String>, parameterized: Set<String>
    ) -> ChromiumCaretReader.Support? {
        ChromiumCaretReader.support(role: role, attributes: attributes, parameterizedAttributes: parameterized)
    }

    func test_onlyElementsWithChromiumsNodeIdentifierAreSupported() {
        let webKit: Set<String> = ["AXDOMIdentifier", "AXDOMClassList", "AXSelectedTextMarkerRange", "AXValue"]
        XCTAssertNil(support(attributes: webKit, parameterized: markerQueries))
        XCTAssertNil(support(attributes: ["AXValue", "AXSelectedTextRange"], parameterized: ["AXBoundsForRange"]))

        let chromium = webKit.union(["ChromeAXNodeId"])
        XCTAssertEqual(
            support(attributes: chromium, parameterized: markerQueries),
            ChromiumCaretReader.Support(readsTextMarkers: true, isSingleLineField: false)
        )
        XCTAssertEqual(support(role: "AXTextField", attributes: chromium, parameterized: markerQueries)?.isSingleLineField, true)
    }

    func test_markerQueriesAreOnlySentWhenEveryOneIsAdvertised() {
        for missing in markerQueries {
            let support = support(attributes: ["ChromeAXNodeId"], parameterized: markerQueries.subtracting([missing]))
            XCTAssertEqual(support?.readsTextMarkers, false, missing)
        }
        let host = ScriptedCaretHost()
        XCTAssertNil(reader(host, readsTextMarkers: false)?.correctedCaret(markerRange: marker, caretBox: caret))
        XCTAssertEqual(host.calls, [])
    }

    func test_aCaretNoCharacterTouchesIsNotRead() {
        let host = ScriptedCaretHost()
        XCTAssertNil(reader(host, selection: NSRange(location: 0, length: 0), previousCharacter: nil), "start of the text")
        XCTAssertNil(reader(host, previousCharacter: "\n"), "start of a paragraph")
        XCTAssertNil(reader(host, selection: NSRange(location: 5, length: 2)), "a selection is not a caret")
        XCTAssertNotNil(reader(host, previousCharacter: nil), "unknown text before the caret is asked about")
    }

    // MARK: - Ordinary typing

    func test_typingAsksOnlyForTheEdgeThatIsMissing() {
        let field = ScriptedCaretHost()
        field.bounds = [NSRange(location: 5, length: 0): caret]
        XCTAssertEqual(fieldCaret(field, reader(field))?.minX, 100.25)
        XCTAssertEqual(field.calls, ["bounds 5+0"])

        let editable = ScriptedCaretHost()
        editable.characterBoxBeforeMarker = previous
        XCTAssertEqual(reader(editable)?.correctedCaret(markerRange: marker, caretBox: cocoa(caret))?.minX, 100.25)
        XCTAssertEqual(editable.calls, ["character"])
    }

    func test_theCaretsOwnDisplayDecidesTheConstant() {
        let host = ScriptedCaretHost()
        host.characterBoxBeforeMarker = previous
        host.displayScale = 1
        XCTAssertEqual(reader(host)?.correctedCaret(markerRange: marker, caretBox: cocoa(caret))?.minX, 100.5)
    }

    func test_aOneLineFieldAt1xIsLeftAloneWithoutAsking() {
        let host = ScriptedCaretHost()
        host.bounds = [NSRange(location: 5, length: 0): caret]
        host.displayScale = 1
        let single = reader(host, isSingleLineField: true)
        XCTAssertNil(fieldCaret(host, single))
        // An input whose index queries fail on one poll is read through its marker on that poll.
        XCTAssertNil(single?.correctedCaret(markerRange: marker, caretBox: cocoa(caret)))
        XCTAssertEqual(host.calls, [])

        host.displayScale = 2
        XCTAssertEqual(fieldCaret(host, single)?.minX, 100.25)
    }

    // MARK: - Wraps and wide boxes

    func test_aWrapAsksForTheLinesTextOnce() {
        let field = ScriptedCaretHost()
        field.bounds = [NSRange(location: 5, length: 0): caretOnNextLine]
        field.lineTextBeforeMarker = "the end of a line"
        let end = fieldCaret(field, reader(field))
        XCTAssertEqual(end?.minX, 100.5)
        XCTAssertEqual(end?.minY, cocoa(previous).minY)
        XCTAssertEqual(field.calls, ["bounds 5+0", "marker", "line text"])

        let editable = ScriptedCaretHost()
        editable.characterBoxBeforeMarker = previous
        editable.lineTextBeforeMarker = ""
        let start = reader(editable)?.correctedCaret(markerRange: marker, caretBox: cocoa(caretOnNextLine))
        XCTAssertEqual(start?.minX, 20)
        XCTAssertEqual(start?.minY, cocoa(caretOnNextLine).minY)
        XCTAssertEqual(editable.calls, ["character", "line text"])
    }

    func test_anEmptyLinesWideBoxIsLeftAloneWithoutAsking() {
        let host = ScriptedCaretHost()
        let wide = cocoa(CGRect(x: 20, y: 500, width: 400, height: 18))
        XCTAssertNil(reader(host)?.correctedCaret(markerRange: marker, caretBox: wide))
        XCTAssertEqual(host.calls, [])
    }

    // MARK: - Failed queries

    func test_aMissingAnswerCorrectsNothingAndIsNotAskedAgain() {
        let noCaret = ScriptedCaretHost()
        XCTAssertNil(fieldCaret(noCaret, reader(noCaret)))
        XCTAssertEqual(noCaret.calls, ["bounds 5+0"])

        let noCharacter = ScriptedCaretHost()
        XCTAssertNil(reader(noCharacter)?.correctedCaret(markerRange: marker, caretBox: cocoa(caret)))
        XCTAssertEqual(noCharacter.calls, ["character"])

        let noLineText = ScriptedCaretHost()
        noLineText.characterBoxBeforeMarker = previous
        XCTAssertNil(reader(noLineText)?.correctedCaret(markerRange: marker, caretBox: cocoa(caretOnNextLine)))
        XCTAssertEqual(noLineText.calls, ["character", "line text"])
    }
}
