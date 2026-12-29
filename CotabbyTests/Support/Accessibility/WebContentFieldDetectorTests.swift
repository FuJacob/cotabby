import XCTest
@testable import Cotabby

/// Locks the web-vs-native field classification the caret-geometry trust policy depends on.
/// A false negative here merely forgoes a repair (pre-estimator behavior); a false positive
/// exposes trustworthy native AX geometry to estimator overrides, which is the Notes-class
/// regression the detector exists to prevent.
final class WebContentFieldDetectorTests: XCTestCase {
    // MARK: - DOM-attribute signal

    func test_domIdentifierMarksElementAsWebContent() {
        XCTAssertTrue(WebContentFieldDetector.vendsDOMAttributes(["AXRole", "AXDOMIdentifier"]))
    }

    func test_domClassListMarksElementAsWebContent() {
        XCTAssertTrue(WebContentFieldDetector.vendsDOMAttributes(["AXDOMClassList"]))
    }

    func test_nativeAttributeSetDoesNotMarkElementAsWebContent() {
        // The attribute surface Apple Notes' body text area actually advertises (probed live):
        // a rich native text element, no DOM reflection.
        XCTAssertFalse(
            WebContentFieldDetector.vendsDOMAttributes(
                ["AXRole", "AXValue", "AXSelectedTextRange", "AXFrame", "AXNumberOfCharacters"]
            )
        )
    }

    // MARK: - Combined classification

    func test_unknownElectronBundleWithDOMAttributesIsWebContent() {
        // Cursor ships under opaque per-build `com.todesktop.*` bundle ids no allowlist can
        // track; the element-level DOM signal is what catches it.
        XCTAssertTrue(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: "com.todesktop.230313mzl4w4u92",
                vendsDOMAttributes: true
            )
        )
    }

    func test_browserChromeFieldWithoutDOMAttributesIsWebContent() {
        // The omnibox is not DOM-backed but still speaks the browser toolkit's AX dialect, not
        // AppKit's, so it stays inside the estimator's jurisdiction.
        XCTAssertTrue(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: "com.google.Chrome",
                vendsDOMAttributes: false
            )
        )
    }

    func test_safariIsWebContentByBundle() {
        XCTAssertTrue(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: "com.apple.Safari",
                vendsDOMAttributes: false
            )
        )
    }

    func test_firefoxIsWebContentByBundle() {
        // Gecko does not vend DOM-reflection attributes, so the bundle list is the only signal.
        XCTAssertTrue(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: "org.mozilla.firefox",
                vendsDOMAttributes: false
            )
        )
    }

    func test_emptyAttributeSetDoesNotMarkElementAsWebContent() {
        XCTAssertFalse(WebContentFieldDetector.vendsDOMAttributes([]))
    }

    func test_electronEditorBundleIsWebContent() {
        XCTAssertTrue(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: "com.microsoft.VSCode",
                vendsDOMAttributes: false
            )
        )
        // Obsidian is an allowlisted Electron editor (#791), so its fields count as web content even
        // before the DOM-reflection attributes arrive on the focused node.
        XCTAssertTrue(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: "md.obsidian",
                vendsDOMAttributes: false
            )
        )
    }

    func test_nativeAppIsNotWebContent() {
        XCTAssertFalse(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: "com.apple.Notes",
                vendsDOMAttributes: false
            )
        )
    }

    func test_unknownBundleDefaultsToNative() {
        // Unknown hosts default to the conservative side: keeping pre-repair behavior can never
        // be worse than before the estimator existed.
        XCTAssertFalse(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: "com.example.SomeNativeApp",
                vendsDOMAttributes: false
            )
        )
    }

    func test_nilBundleDefaultsToNative() {
        XCTAssertFalse(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: nil,
                vendsDOMAttributes: false
            )
        )
    }

    func test_embeddedWebViewInNativeAppIsWebContent() {
        // A WKWebView-hosted field inside a non-browser app: the bundle says native, the element
        // says web. The element wins, because the text is rendered by the web engine.
        XCTAssertTrue(
            WebContentFieldDetector.isWebContentField(
                bundleIdentifier: "com.example.SomeNativeApp",
                vendsDOMAttributes: true
            )
        )
    }

    /// Mail's compose body (measured 2026-09-10): a focused AXWebArea with marker selection and an
    /// IME composition range, and nothing else to focus.
    func test_focusedEditableWebAreaOutsideABrowserIsATarget() {
        let mailBody: Set<String> = ["AXSelectedTextMarkerRange", "AXTextInputMarkedRange", "AXStartTextMarker", "AXEndTextMarker", "AXValue"]
        XCTAssertTrue(WebContentFieldDetector.isEditableWebArea(role: "AXWebArea", isFocusedElement: true, bundleIdentifier: "com.apple.mail", supportedAttributes: mailBody))
        // Not when it is merely an ancestor of the focused element, not for other roles, not in a
        // browser (where a page's web area holds focus whenever nothing in it does), and not
        // without the editing-only attributes.
        XCTAssertFalse(WebContentFieldDetector.isEditableWebArea(role: "AXWebArea", isFocusedElement: false, bundleIdentifier: "com.apple.mail", supportedAttributes: mailBody))
        XCTAssertFalse(WebContentFieldDetector.isEditableWebArea(role: "AXGroup", isFocusedElement: true, bundleIdentifier: "com.apple.mail", supportedAttributes: mailBody))
        XCTAssertFalse(WebContentFieldDetector.isEditableWebArea(role: "AXWebArea", isFocusedElement: true, bundleIdentifier: "com.apple.Safari", supportedAttributes: mailBody))
        XCTAssertFalse(WebContentFieldDetector.isEditableWebArea(role: "AXWebArea", isFocusedElement: true, bundleIdentifier: "com.apple.mail", supportedAttributes: ["AXSelectedTextMarkerRange"]))
    }

    // MARK: - Any sign of a web engine

    /// The parameterized queries an AppKit text view advertises (read from one on macOS 26).
    private let appKitQueries: Set<String> = [
        "AXBoundsForRange", "AXStringForRange", "AXLineForIndex", "AXRangeForLine", "AXStyleRangeForIndex"
    ]

    func test_showsWebEngine_isFalseForAppKitTextViews() {
        XCTAssertFalse(
            WebContentFieldDetector.showsWebEngine(
                bundleIdentifier: "com.apple.TextEdit",
                attributes: ["AXValue", "AXSelectedTextRange", "AXSharedTextUIElements"],
                parameterizedAttributes: appKitQueries
            )
        )
    }

    /// Each signal is enough by itself: the app, the DOM attributes, or the text-marker queries.
    func test_showsWebEngine_isTrueForAnySignal() {
        func shows(_ bundle: String?, _ attributes: Set<String>, _ queries: Set<String>) -> Bool {
            WebContentFieldDetector.showsWebEngine(
                bundleIdentifier: bundle, attributes: attributes, parameterizedAttributes: appKitQueries.union(queries)
            )
        }

        XCTAssertTrue(shows("com.apple.Safari", ["AXValue"], []))
        XCTAssertTrue(shows("com.example.notes", ["AXValue", "AXDOMIdentifier"], []))
        XCTAssertTrue(shows("com.example.notes", ["AXValue"], ["AXStringForTextMarkerRange"]))
        XCTAssertFalse(shows(nil, ["AXValue"], []))
    }

    func test_onlyChromiumsNodeIdentifierMarksAChromiumElement() {
        XCTAssertTrue(WebContentFieldDetector.isChromiumElement(["AXValue", "AXDOMIdentifier", "ChromeAXNodeId"]))
        // WebKit reflects the DOM as well and vends the same text markers.
        XCTAssertFalse(WebContentFieldDetector.isChromiumElement(["AXValue", "AXDOMIdentifier", "AXSelectedTextMarkerRange"]))
        XCTAssertFalse(WebContentFieldDetector.isChromiumElement(["AXValue", "AXSelectedTextRange"]))
    }
}
