import AppKit
import ApplicationServices
import XCTest
@testable import Cotabby

/// Exercises the AX bridging layer against the test host's own process.
///
/// App-hosted tests run inside the Cotabby app, so the suite can build a real window with a real
/// text view, then read it back through the same `AXUIElement` APIs production uses against other
/// apps. That validates the CF bridging, type guards, and traversal helpers against a live AX
/// implementation (AppKit's) rather than mocks. Environments where self-process AX is unavailable
/// (an untrusted headless CI runner) skip the live cases via `requireFieldElement`; the pure
/// helpers below run everywhere.
@MainActor
final class AXHelperTests: XCTestCase {
    private static var window: NSWindow?
    private static var textView: NSTextView?
    private static var fieldElement: AXUIElement?

    /// Builds the host window once for the whole suite; tearing it down per-test would re-pay AX
    /// tree registration and make later tests race the window server.
    private func requireFieldElement() throws -> AXUIElement {
        if let element = Self.fieldElement {
            return element
        }

        if Self.window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 120, y: 120, width: 420, height: 200),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.title = "Cotabby AXHelper test host"
            let textView = NSTextView(frame: NSRect(x: 10, y: 10, width: 400, height: 180))
            textView.string = "The quick brown fox jumps over the lazy dog"
            textView.font = NSFont(name: "Helvetica", size: 13) ?? NSFont.systemFont(ofSize: 13)
            textView.textColor = .black
            textView.setAccessibilityIdentifier("cotabby-axhelper-test-field")
            window.contentView?.addSubview(textView)
            window.orderFrontRegardless()
            window.makeFirstResponder(textView)
            Self.window = window
            Self.textView = textView
        }

        // Locate the text area through the app's own AX tree, exactly as an assistive client
        // would. A miss here means this environment does not serve self-process AX.
        let appElement = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let element = Self.findTextArea(under: appElement, depth: 0) {
                Self.fieldElement = element
                return element
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        throw XCTSkip("Self-process AX is unavailable in this environment")
    }

    private static func findTextArea(under element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth <= 8 else { return nil }
        if AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: element) == (kAXTextAreaRole as String),
           AXHelper.accessibilityIdentifier(of: element) == "cotabby-axhelper-test-field" {
            return element
        }
        for child in AXHelper.childElements(of: element) {
            if let found = findTextArea(under: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    // MARK: - Live AX reads against the host's own field

    func test_typedAttributeReaders_readTheRealFieldBack() throws {
        let element = try requireFieldElement()

        XCTAssertEqual(
            AXHelper.stringValue(for: kAXValueAttribute as CFString, on: element),
            "The quick brown fox jumps over the lazy dog"
        )
        XCTAssertEqual(
            AXHelper.intValue(for: kAXNumberOfCharactersAttribute as CFString, on: element),
            43
        )
        XCTAssertNotNil(AXHelper.rangeValue(for: kAXSelectedTextRangeAttribute as CFString, on: element))
        let frame = AXHelper.rectValue(for: "AXFrame" as CFString, on: element)
        XCTAssertEqual(frame?.isEmpty, false)
        XCTAssertFalse(AXHelper.attributeNames(on: element).isEmpty)
        XCTAssertTrue(
            AXHelper.parameterizedAttributeNames(on: element)
                .contains(kAXBoundsForRangeParameterizedAttribute as String)
        )
    }

    func test_typedAttributeReaders_returnNilOnTypeMismatches() throws {
        let element = try requireFieldElement()

        // Each reader must reject a present-but-differently-typed value instead of bridging junk.
        XCTAssertNil(AXHelper.rangeValue(for: kAXRoleAttribute as CFString, on: element))
        XCTAssertNil(AXHelper.rectValue(for: kAXRoleAttribute as CFString, on: element))
        XCTAssertNil(AXHelper.intValue(for: kAXRoleAttribute as CFString, on: element))
        XCTAssertNil(AXHelper.boolValue(for: kAXRoleAttribute as CFString, on: element))
        XCTAssertNil(AXHelper.stringValue(for: "AXNoSuchAttribute" as CFString, on: element))
        XCTAssertNil(AXHelper.stringArrayValue(for: "AXDOMClassList" as CFString, on: element))
    }

    func test_parameterizedReaders_resolveRangesOnTheRealLayout() throws {
        let element = try requireFieldElement()

        XCTAssertEqual(
            AXHelper.parameterizedStringValue(
                for: kAXStringForRangeParameterizedAttribute as CFString,
                range: NSRange(location: 4, length: 5),
                on: element
            ),
            "quick"
        )

        let bounds = AXHelper.parameterizedRectValue(
            for: kAXBoundsForRangeParameterizedAttribute as CFString,
            range: NSRange(location: 0, length: 3),
            on: element
        )
        XCTAssertEqual(bounds?.isEmpty, false)

        let attributed = AXHelper.parameterizedAttributedStringValue(
            for: "AXAttributedStringForRange" as CFString,
            range: NSRange(location: 0, length: 1),
            on: element
        )
        XCTAssertEqual(attributed?.length, 1)
    }

    func test_resolveFieldStyle_readsFontAndColorFromTheHost() throws {
        let element = try requireFieldElement()

        let style = AXHelper.resolveFieldStyle(for: element, caretLocation: 5, textLength: 43)
        XCTAssertNotNil(style)
        XCTAssertEqual(style?.fontPointSize, 13)
        XCTAssertNotNil(style?.fontName)

        // Empty fields can have no style source at all; the helper must refuse, not crash.
        XCTAssertNil(AXHelper.resolveFieldStyle(for: element, caretLocation: 0, textLength: 0))
    }

    func test_treeTraversal_walksParentsChildrenAndIdentity() throws {
        let element = try requireFieldElement()

        let parent = AXHelper.parentElement(of: element)
        XCTAssertNotNil(parent)
        if let parent {
            XCTAssertFalse(AXHelper.childElements(of: parent).isEmpty)
        }

        let identity = AXHelper.elementIdentity(for: element)
        XCTAssertTrue(identity.hasPrefix("\(ProcessInfo.processInfo.processIdentifier)-"))
        XCTAssertEqual(
            AXHelper.elementIdentifier(for: element, bundleIdentifier: "com.example.test"),
            "com.example.test-\(identity)"
        )

        let owner = AXHelper.owningApplication(of: element)
        XCTAssertEqual(owner?.processIdentifier, ProcessInfo.processInfo.processIdentifier)
    }

    func test_nearestEditable_returnsTheEditableItselfAndClimbsFromLeaves() throws {
        let element = try requireFieldElement()

        // An already-editable element is returned as-is.
        let fromEditable = AXHelper.nearestEditable(from: element)
        XCTAssertEqual(AXHelper.elementIdentity(for: fromEditable), AXHelper.elementIdentity(for: element))

        // Climbing from a non-editable ancestor gives up after maxClimb and returns the original.
        if let parent = AXHelper.parentElement(of: element) {
            let fromParent = AXHelper.nearestEditable(from: parent, maxClimb: 0)
            XCTAssertEqual(
                AXHelper.elementIdentity(for: fromParent),
                AXHelper.elementIdentity(for: parent)
            )
        }
    }

    func test_markerAPIs_degradeToNilOnNativeElements() throws {
        let element = try requireFieldElement()

        // Native AppKit text views have no Chromium/WebKit text-marker surface; both helpers must
        // miss cleanly because production calls them on arbitrary focused elements.
        XCTAssertNil(AXHelper.textMarkerCaretRect(on: element))
        XCTAssertNil(AXHelper.synthesizeMarkerSelection(on: element, parameterizedAttributes: []))
        XCTAssertNil(
            AXHelper.synthesizeMarkerSelection(
                on: element,
                parameterizedAttributes: [
                    "AXStartTextMarkerForTextMarkerRange",
                    "AXEndTextMarkerForTextMarkerRange",
                    "AXTextMarkerRangeForUnorderedTextMarkers",
                    "AXStringForTextMarkerRange"
                ]
            )
        )
    }

    func test_webURL_missesCleanlyOnNonBrowserTrees() throws {
        let element = try requireFieldElement()
        XCTAssertNil(AXHelper.webURL(near: element, maxClimb: 2))
    }

    func test_focusQueries_resolveTheHostsOwnFocus() throws {
        let element = try requireFieldElement()
        Self.window?.makeFirstResponder(Self.textView)

        // The app-scoped focused-element query should land on our text area (or at least not
        // crash and return a typed element) while the field is first responder.
        let focused = AXHelper.focusedElement(
            forApplicationPID: ProcessInfo.processInfo.processIdentifier
        )
        if let focused {
            XCTAssertNotNil(AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: focused))
        }
        _ = AXHelper.isFocused(element)
        // System-wide focus belongs to whatever app is active; the call just must not crash.
        _ = AXHelper.focusedElement()
    }

    func test_pasteMenuItem_findsCmdVInARealMenuBarWhenTrusted() throws {
        _ = try requireFieldElement()
        // Finder always runs and always has Edit > Paste bound to plain Cmd-V. Reading another
        // process's menu bar requires AX trust, so a nil result in an untrusted environment is
        // tolerated; a non-nil result must actually be a Cmd-V menu item carrier.
        guard let finder = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            throw XCTSkip("Finder is not running")
        }
        let item = AXHelper.pasteMenuItem(forApplicationPID: finder.processIdentifier)
        if let item {
            let cmdChar = AXHelper.stringValue(for: kAXMenuItemCmdCharAttribute as CFString, on: item)
            XCTAssertEqual(cmdChar?.uppercased(), "V")
        }
    }

    // MARK: - Host range validation (pure)

    /// Hosts are other processes, so a reply can carry any `CFRange`. Ranges that downstream
    /// arithmetic would trap on (negative, or an end past `Int.max`) must arrive as "no range".
    func test_cfRange_rejectsNegativeAndOverflowingHostRanges() throws {
        func hostValue(_ location: Int, _ length: Int) throws -> AXValue {
            var range = CFRange(location: location, length: length)
            return try XCTUnwrap(AXValueCreate(.cfRange, &range))
        }

        XCTAssertEqual(try AXHelper.cfRange(from: hostValue(3, 4)), NSRange(location: 3, length: 4))
        XCTAssertEqual(try AXHelper.cfRange(from: hostValue(0, 0)), NSRange(location: 0, length: 0))
        // Some hosts report "no selection" as a zero-length range at NSNotFound; that shape is
        // harmless (callers clamp it) and keeps passing as before.
        XCTAssertEqual(
            try AXHelper.cfRange(from: hostValue(NSNotFound, 0)),
            NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertEqual(
            try AXHelper.cfRange(from: hostValue(Int.max - 5, 5)),
            NSRange(location: Int.max - 5, length: 5)
        )

        XCTAssertNil(try AXHelper.cfRange(from: hostValue(5, -1)))
        XCTAssertNil(try AXHelper.cfRange(from: hostValue(0, Int.min)))
        XCTAssertNil(try AXHelper.cfRange(from: hostValue(-1, 0)))
        XCTAssertNil(try AXHelper.cfRange(from: hostValue(Int.min, 3)))
        XCTAssertNil(try AXHelper.cfRange(from: hostValue(Int.max, 1)))
        XCTAssertNil(try AXHelper.cfRange(from: hostValue(1, Int.max)))
    }

    func test_cfRange_rejectsNonRangeValues() {
        var point = CGPoint(x: 1, y: 2)
        XCTAssertNil(AXHelper.cfRange(from: AXValueCreate(.cgPoint, &point)))
        XCTAssertNil(AXHelper.cfRange(from: "AXSelectedTextRange" as CFString))
        XCTAssertNil(AXHelper.cfRange(from: nil))
    }

    func test_validatedTextRange_isTheSameRuleWithoutTheCFContainer() {
        XCTAssertEqual(
            AXHelper.validatedTextRange(CFRange(location: 2, length: 0)),
            NSRange(location: 2, length: 0)
        )
        XCTAssertNil(AXHelper.validatedTextRange(CFRange(location: 2, length: -2)))
        XCTAssertNil(AXHelper.validatedTextRange(CFRange(location: Int.max / 2 + 1, length: Int.max / 2 + 1)))
    }

    // MARK: - Invalid-pid guards (no AX needed)

    func test_invalidPIDGuards_failFastWithoutTouchingAX() {
        XCTAssertNil(AXHelper.focusedElement(forApplicationPID: -1))
        XCTAssertNil(AXHelper.pasteMenuItem(forApplicationPID: 0))
        XCTAssertEqual(AXHelper.setManualAccessibility(true, forApplicationPID: -1), .failure)
    }

    // MARK: - Editability heuristics (pure)

    func test_editabilityHeuristics_scoreRolesAndExplicitFlags() {
        XCTAssertEqual(AXHelper.editabilityHintScore(role: kAXTextFieldRole as String, explicitEditableFlag: true), 11)
        XCTAssertEqual(AXHelper.editabilityHintScore(role: kAXTextFieldRole as String, explicitEditableFlag: nil), 1)
        XCTAssertEqual(AXHelper.editabilityHintScore(role: "AXGroup", explicitEditableFlag: false), 0)

        XCTAssertTrue(AXHelper.hasStrongEditabilitySignal(role: "AXGroup", explicitEditableFlag: true))
        XCTAssertTrue(AXHelper.hasStrongEditabilitySignal(role: kAXComboBoxRole as String, explicitEditableFlag: nil))
        XCTAssertFalse(AXHelper.hasStrongEditabilitySignal(role: "AXGroup", explicitEditableFlag: nil))
    }

    func test_roleTables_coverEveryListedRole() {
        let editable = [kAXTextFieldRole as String, kAXTextAreaRole as String, "AXSearchField", kAXComboBoxRole as String]
        let readOnly = [
            kAXStaticTextRole as String, kAXImageRole as String, kAXButtonRole as String, "AXLink",
            kAXMenuItemRole as String
        ]
        for role in editable {
            XCTAssertTrue(AXHelper.isKnownEditableRole(role), role)
            XCTAssertFalse(AXHelper.isKnownReadOnlyRole(role), role)
        }
        for role in readOnly {
            XCTAssertTrue(AXHelper.isKnownReadOnlyRole(role), role)
            XCTAssertFalse(AXHelper.isKnownEditableRole(role), role)
        }
        // Container roles are neither: they need an explicit flag or a writable value to qualify.
        XCTAssertFalse(AXHelper.isKnownEditableRole("AXGroup"))
        XCTAssertFalse(AXHelper.isKnownReadOnlyRole("AXGroup"))
    }

    func test_likelyTextInput_leavesOutReadOnlyFieldsAndSelectOnlyComboBoxes() {
        let field = kAXTextFieldRole as String
        let comboBox = kAXComboBoxRole as String
        func isLikely(_ role: String, flag: Bool?, settable: Bool) -> Bool {
            AXHelper.isLikelyTextInput(role: role, explicitEditableFlag: flag, isValueSettable: settable)
        }
        XCTAssertTrue(isLikely(field, flag: nil, settable: false))
        XCTAssertFalse(isLikely(field, flag: false, settable: true))
        XCTAssertTrue(isLikely(comboBox, flag: nil, settable: true))
        XCTAssertTrue(isLikely(comboBox, flag: true, settable: false))
        XCTAssertFalse(isLikely(comboBox, flag: nil, settable: false))
        XCTAssertFalse(isLikely(comboBox, flag: false, settable: true))
        XCTAssertFalse(isLikely("AXButton", flag: true, settable: true))
    }

    func test_webAreaEditability_requiresWritableValueWhenEditableFlagIsAbsent() {
        XCTAssertTrue(AXHelper.hasStrongEditabilitySignal(
            role: "AXWebArea", explicitEditableFlag: nil, isValueSettable: true
        ))
        // Received mail and ordinary web pages must remain ineligible, even if they expose
        // selectable text and caret geometry through WebKit's text-marker APIs.
        XCTAssertFalse(AXHelper.hasStrongEditabilitySignal(
            role: "AXWebArea", explicitEditableFlag: nil, isValueSettable: false
        ))
        XCTAssertFalse(AXHelper.hasStrongEditabilitySignal(
            role: "AXWebArea", explicitEditableFlag: false, isValueSettable: true
        ))
        for role in ["AXGroup", "AXStaticText", "AXButton"] {
            XCTAssertFalse(AXHelper.hasStrongEditabilitySignal(
                role: role, explicitEditableFlag: nil, isValueSettable: true
            ))
        }
    }

    func test_textMarkerEndpoints_readsCFRangeWithoutChromiumHostQueries() throws {
        // Arbitrary bytes are valid for testing the CF container. Only the host interprets marker
        // payloads; extraction must preserve them, including a collapsed selection's equal ends.
        let startBytes: [UInt8] = [1, 2, 3]
        let endBytes: [UInt8] = [4, 5, 6]
        let start = startBytes.withUnsafeBufferPointer {
            AXTextMarkerCreate(nil, $0.baseAddress!, $0.count)
        }
        let end = endBytes.withUnsafeBufferPointer {
            AXTextMarkerCreate(nil, $0.baseAddress!, $0.count)
        }
        for last in [start, end] {
            let range = AXTextMarkerRangeCreate(nil, start, last)
            let endpoints = try XCTUnwrap(AXHelper.textMarkerEndpoints(from: range))
            XCTAssertEqual(AXTextMarkerGetLength(endpoints.start), 3)
            XCTAssertEqual(AXTextMarkerGetBytePtr(endpoints.start).pointee, 1)
            XCTAssertEqual(AXTextMarkerGetLength(endpoints.end), 3)
            XCTAssertEqual(
                AXTextMarkerGetBytePtr(endpoints.end).pointee,
                AXTextMarkerGetBytePtr(last).pointee
            )
        }
    }

    func test_textMarkerEndpoints_rejectsUnexpectedHostValueType() {
        XCTAssertNil(AXHelper.textMarkerEndpoints(from: "not a marker range" as CFString))
    }

    // MARK: - Coordinate conversion (pure over live screen geometry)

    func test_rectHasFiniteComponents_rejectsNaNAndInfinity() {
        XCTAssertTrue(AXHelper.rectHasFiniteComponents(CGRect(x: 1, y: 2, width: 3, height: 4)))
        XCTAssertFalse(AXHelper.rectHasFiniteComponents(CGRect(x: CGFloat.nan, y: 2, width: 3, height: 4)))
        XCTAssertFalse(AXHelper.rectHasFiniteComponents(CGRect(x: 1, y: CGFloat.infinity, width: 3, height: 4)))
        XCTAssertFalse(AXHelper.rectHasFiniteComponents(CGRect(x: 1, y: 2, width: -CGFloat.infinity, height: 4)))
        XCTAssertFalse(AXHelper.rectHasFiniteComponents(CGRect(x: 1, y: 2, width: 3, height: CGFloat.nan)))
    }

    /// A NaN or infinite AX rect must collapse to `.zero`, never propagate toward
    /// `NSWindow.setFrame` (a crash). Runs without a display, unlike the conversion tests below.
    func test_cocoaRect_zeroAndNonFiniteRectsNeverReachGeometryMath() {
        let nan = CGRect(x: CGFloat.nan, y: 10, width: 20, height: 14)
        XCTAssertEqual(AXHelper.cocoaRect(fromAccessibilityRect: .zero), .zero)
        XCTAssertEqual(AXHelper.cocoaRect(fromAccessibilityRect: nan), .zero)
        XCTAssertEqual(AXHelper.validatedCocoaTextRect(fromAccessibilityRect: nan, anchorFrame: nil), .zero)
    }

    /// The accept window is the anchor grown by an 80pt halo, tested directly rather than through a
    /// live element that would have to return a controllable rect.
    func test_isRectNearAnchor_acceptsMidpointsInsideTheHalo() {
        let anchor = CGRect(x: 100, y: 100, width: 200, height: 24)
        // Midpoint (160, 112) is inside the anchor itself.
        XCTAssertTrue(AXHelper.isRect(CGRect(x: 150, y: 105, width: 20, height: 14), nearAnchor: anchor))
        // Just outside the anchor but within the halo (midpoint x = 360, anchor maxX = 300).
        XCTAssertTrue(AXHelper.isRect(CGRect(x: 355, y: 105, width: 10, height: 14), nearAnchor: anchor))
        // A foreign element's rect far away.
        XCTAssertFalse(AXHelper.isRect(CGRect(x: 900, y: 900, width: 20, height: 14), nearAnchor: anchor))
    }

    /// The halo applies vertically too: a caret one line off a single-line field is plausible, a
    /// rect well past 80pt below it belongs to some other element.
    func test_isRectNearAnchor_haloAppliesVertically() {
        let anchor = CGRect(x: 100, y: 100, width: 200, height: 24)
        // Midpoint y = 47, 53pt below the anchor's minY but inside the halo.
        XCTAssertTrue(AXHelper.isRect(CGRect(x: 150, y: 40, width: 2, height: 14), nearAnchor: anchor))
        // Midpoint y = 237, 113pt past the anchor's maxY of 124.
        XCTAssertFalse(AXHelper.isRect(CGRect(x: 150, y: 230, width: 2, height: 14), nearAnchor: anchor))
    }

    /// With no anchor there is nothing to validate against, so every rect is accepted.
    func test_isRectNearAnchor_acceptsWhenTheAnchorIsMissingOrEmpty() {
        let rect = CGRect(x: 900, y: 900, width: 20, height: 14)
        XCTAssertTrue(AXHelper.isRect(rect, nearAnchor: nil))
        XCTAssertTrue(AXHelper.isRect(rect, nearAnchor: .zero))
    }

    func test_cocoaRect_preservesSizeAndFlipsWithinThePrimaryDisplay() throws {
        guard let primary = NSScreen.screens.first else {
            throw XCTSkip("No display attached")
        }
        // A rect 100pt below the AX top-left origin must come back 100pt below the Cocoa top.
        let axRect = CGRect(x: 50, y: 100, width: 200, height: 20)
        let converted = AXHelper.cocoaRect(fromAccessibilityRect: axRect)
        XCTAssertEqual(converted.width, 200)
        XCTAssertEqual(converted.height, 20)
        XCTAssertEqual(converted.minX, 50)
        XCTAssertEqual(converted.maxY, primary.frame.maxY - 100, accuracy: 0.5)
    }

    func test_validatedCocoaTextRect_anchorsDecideBetweenCandidates() throws {
        guard let primary = NSScreen.screens.first else {
            throw XCTSkip("No display attached")
        }

        XCTAssertEqual(
            AXHelper.validatedCocoaTextRect(
                fromAccessibilityRect: CGRect(x: CGFloat.infinity, y: 0, width: 1, height: 1),
                anchorFrame: nil
            ),
            .zero
        )
        XCTAssertEqual(
            AXHelper.validatedCocoaTextRect(fromAccessibilityRect: .zero, anchorFrame: nil),
            .zero
        )

        // No anchor: the plain Y-flip candidate wins.
        let axRect = CGRect(x: 50, y: 100, width: 10, height: 20)
        let unanchored = AXHelper.validatedCocoaTextRect(fromAccessibilityRect: axRect, anchorFrame: nil)
        XCTAssertEqual(unanchored.maxY, primary.frame.maxY - 100, accuracy: 0.5)

        // An anchor surrounding the flipped candidate keeps it.
        let goodAnchor = unanchored.insetBy(dx: -40, dy: -40)
        XCTAssertEqual(
            AXHelper.validatedCocoaTextRect(fromAccessibilityRect: axRect, anchorFrame: goodAnchor),
            unanchored
        )

        // An anchor nowhere near either candidate falls back to the flipped rect rather than
        // inventing geometry.
        let farAnchor = CGRect(x: 5_000, y: 5_000, width: 10, height: 10)
        XCTAssertEqual(
            AXHelper.validatedCocoaTextRect(fromAccessibilityRect: axRect, anchorFrame: farAnchor),
            unanchored
        )
    }

    // MARK: - List bullet prefix (pure)

    /// The caret line's first glyph is measured past a rendered list marker, so the marker's own box
    /// never becomes where the line's text starts. Only a known marker followed by spacing and then
    /// text counts, and only within a few characters of the line start.
    func test_textOffsetPastBullet_skipsAMarkerAndItsSpacingOnlyWhenTextFollows() {
        let cases: [(line: String, offset: Int?, reason: String)] = [
            ("• item", 2, "bullet and one space"),
            ("◦\titem", 2, "a tab is spacing too"),
            ("▪   item", 4, "the whole spacing run is skipped"),
            ("•" + String(repeating: " ", count: 7) + "item", 8, "the longest skip allowed"),
            ("•" + String(repeating: " ", count: 8) + "item", nil, "too far from the line start to be a marker"),
            ("•item", nil, "a marker glued to text is not a list marker"),
            ("• ", nil, "no text after the marker to measure"),
            ("•", nil, "a lone marker"),
            ("- item", nil, "a typed hyphen is text, not a rendered marker"),
            ("a • b", nil, "a bullet mid-line"),
            ("", nil, "an empty line")
        ]
        for testCase in cases {
            XCTAssertEqual(AXHelper.textOffsetPastBullet(testCase.line), testCase.offset, testCase.reason)
        }
    }

    // MARK: - AXFont dictionary face selection

    /// Microsoft Word publishes a fixed `AXFontName: Helvetica` placeholder while reporting the
    /// document's real typeface beside it, verified from a live dump of a Word text area:
    ///
    ///     AXFont = {AXFontFamily: Aptos, AXFontName: Helvetica, AXFontSize: 12, AXVisibleName: Aptos}
    ///
    /// Reading `AXFontName` alone therefore drew ghost text in Helvetica over an Aptos document.
    func testPrefersReportedFamilyWhenFaceNameContradictsIt() {
        let fontInfo: [String: Any] = [
            "AXFontFamily": "Aptos",
            "AXFontName": "Helvetica",
            "AXFontSize": 12,
            "AXVisibleName": "Aptos"
        ]
        XCTAssertEqual(AXHelper.faceName(fromAXFontDictionary: fontInfo), "Aptos")
    }

    func testFallsBackToVisibleNameWhenFamilyMissing() {
        let fontInfo: [String: Any] = ["AXFontName": "Helvetica", "AXVisibleName": "Aptos"]
        XCTAssertEqual(AXHelper.faceName(fromAXFontDictionary: fontInfo), "Aptos")
    }

    func testKeepsSpecificFaceWhenItBelongsToTheReportedFamily() {
        // An honest host's PostScript name encodes weight and slant, which the family name loses,
        // so the specific face must win whenever the two agree.
        let fontInfo: [String: Any] = ["AXFontName": "Helvetica-Bold", "AXFontFamily": "Helvetica"]
        XCTAssertEqual(AXHelper.faceName(fromAXFontDictionary: fontInfo), "Helvetica-Bold")
    }

    func testKeepsFamilyPrefixedFaceThatIsNotInstalledYet() {
        // A host's privately bundled face cannot be instantiated until `HostFontRegistry` loads it,
        // so the name test has to stand in for the family check at this point.
        let fontInfo: [String: Any] = ["AXFontName": "Aptos-Bold", "AXFontFamily": "Aptos"]
        XCTAssertEqual(AXHelper.faceName(fromAXFontDictionary: fontInfo), "Aptos-Bold")
    }

    func testUsesFaceNameWhenNoFamilyIsReported() {
        // Legacy shape: nothing to cross-check against, so behavior is unchanged.
        XCTAssertEqual(AXHelper.faceName(fromAXFontDictionary: ["AXFontName": "Helvetica"]), "Helvetica")
    }

    func testFontFamilyTakesPrecedenceOverVisibleName() {
        let fontInfo: [String: Any] = ["AXFontFamily": "Aptos", "AXVisibleName": "Aptos Display"]
        XCTAssertEqual(AXHelper.faceName(fromAXFontDictionary: fontInfo), "Aptos")
    }

    func testIgnoresEmptyNamesAndReturnsNilWhenNothingUsable() {
        XCTAssertEqual(
            AXHelper.faceName(fromAXFontDictionary: ["AXFontName": "", "AXFontFamily": "Aptos"]),
            "Aptos"
        )
        XCTAssertNil(AXHelper.faceName(fromAXFontDictionary: ["AXFontSize": 12]))
    }

    /// The range between a character's two markers is built in this process; the host that would
    /// otherwise be asked is an element that answers nothing.
    func test_orderedMarkerRange_isBuiltWithoutTheHost() throws {
        func marker(_ byte: UInt8) -> AXTextMarker {
            [byte].withUnsafeBufferPointer { AXTextMarkerCreate(nil, $0.baseAddress!, $0.count) }
        }
        let element = AXUIElementCreateSystemWide()
        let range = try XCTUnwrap(AXHelper.orderedMarkerRange(from: marker(7), to: marker(9), on: element))
        let endpoints = try XCTUnwrap(AXHelper.textMarkerEndpoints(from: range))
        XCTAssertEqual(AXTextMarkerGetBytePtr(endpoints.start).pointee, 7)
        XCTAssertEqual(AXTextMarkerGetBytePtr(endpoints.end).pointee, 9)

        XCTAssertNil(
            AXHelper.orderedMarkerRange(from: "not a marker" as CFString, to: marker(9), on: element),
            "another kind of marker goes to the host, which declines here"
        )
    }
}
