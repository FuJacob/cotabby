import AppKit
import ApplicationServices
import XCTest
@testable import Cotabby

/// End-to-end resolver coverage against a real AX implementation: the suite builds windows with
/// real AppKit text fields inside the test host, then runs `FocusSnapshotResolver.resolveSnapshot`
/// on their live `AXUIElement`s. This validates candidate search, capability gating, text-window
/// slicing, caret-geometry resolution, and snapshot assembly against AppKit's actual AX surface
/// instead of mocks. Skips (rather than fails) where self-process AX is unavailable, e.g. an
/// untrusted headless CI runner.
@MainActor
final class FocusSnapshotResolverLiveTests: XCTestCase {
    private static var window: NSWindow?
    private static var textView: NSTextView?
    private static var secureField: NSSecureTextField?

    private static let bodyText = "Pack my box with five dozen liquor jugs"

    private func requireElements() throws -> (text: AXUIElement, secure: AXUIElement) {
        if let text = Self.textElement, let secure = Self.secureElement {
            return (text, secure)
        }

        if Self.window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 160, y: 160, width: 460, height: 240),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.title = "Cotabby resolver test host"
            let textView = NSTextView(frame: NSRect(x: 10, y: 60, width: 440, height: 170))
            textView.string = Self.bodyText
            textView.font = NSFont(name: "Helvetica", size: 13) ?? NSFont.systemFont(ofSize: 13)
            textView.setAccessibilityIdentifier("cotabby-resolver-test-field")
            let secureField = NSSecureTextField(frame: NSRect(x: 10, y: 16, width: 200, height: 24))
            secureField.stringValue = "hunter2"
            window.contentView?.addSubview(textView)
            window.contentView?.addSubview(secureField)
            window.orderFrontRegardless()
            window.makeFirstResponder(textView)
            Self.window = window
            Self.textView = textView
            Self.secureField = secureField
        }

        let appElement = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let text = Self.textElement, let secure = Self.secureElement {
                return (text, secure)
            }
            _ = Self.cacheElements(under: appElement, depth: 0)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        throw XCTSkip("Self-process AX is unavailable in this environment")
    }

    private static var textElement: AXUIElement?
    private static var secureElement: AXUIElement?

    private static func cacheElements(under element: AXUIElement, depth: Int) -> Bool {
        guard depth <= 8 else { return false }
        let role = AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: element)
        if role == (kAXTextAreaRole as String),
           AXHelper.accessibilityIdentifier(of: element) == "cotabby-resolver-test-field" {
            textElement = element
        }
        if role == (kAXTextFieldRole as String),
           AXHelper.stringValue(for: kAXSubroleAttribute as CFString, on: element) == "AXSecureTextField" {
            secureElement = element
        }
        if textElement != nil, secureElement != nil {
            return true
        }
        for child in AXHelper.childElements(of: element) where cacheElements(under: child, depth: depth + 1) {
            return true
        }
        return false
    }

    private var resolver: FocusSnapshotResolver {
        FocusSnapshotResolver()
    }

    func test_resolveSnapshot_supportedFieldCarriesTextSelectionAndGeometry() throws {
        let elements = try requireElements()
        Self.textView?.setSelectedRange(NSRange(location: 8, length: 0))

        let snapshot = resolver.resolveSnapshot(
            focusedElement: elements.text,
            application: NSRunningApplication.current,
            focusChangeSequence: 42
        )

        guard case .supported = snapshot.capability else {
            return XCTFail("Expected supported, got \(snapshot.capability.summary)")
        }
        guard let context = snapshot.context else {
            return XCTFail("Supported snapshot must carry a context")
        }
        XCTAssertEqual(context.precedingText, "Pack my ")
        XCTAssertEqual(context.trailingText, "box with five dozen liquor jugs")
        XCTAssertEqual(context.selection.length, 0)
        XCTAssertEqual(context.focusChangeSequence, 42)
        XCTAssertFalse(context.isSecure)
        XCTAssertFalse(context.caretRect.isEmpty, "A real caret rect must resolve from live AX")
        XCTAssertNotEqual(context.caretQuality, .estimated, "AppKit serves real text geometry")
        XCTAssertEqual(context.inputFrameRect?.isEmpty, false)
        XCTAssertEqual(context.processIdentifier, ProcessInfo.processInfo.processIdentifier)
        XCTAssertEqual(context.resolvedFieldStyle?.fontPointSize, 13)
    }

    func test_resolveSnapshot_selectionRangeBlocksAssistance() throws {
        let elements = try requireElements()
        Self.textView?.setSelectedRange(NSRange(location: 0, length: 4))
        defer { Self.textView?.setSelectedRange(NSRange(location: 8, length: 0)) }

        let snapshot = resolver.resolveSnapshot(
            focusedElement: elements.text,
            application: NSRunningApplication.current
        )

        guard case let .blocked(reason) = snapshot.capability else {
            return XCTFail("Expected blocked, got \(snapshot.capability.summary)")
        }
        XCTAssertTrue(reason.contains("selected"))
        XCTAssertNotNil(snapshot.context, "Blocked snapshots still carry context for diagnostics")
    }

    func test_resolveSnapshot_secureFieldIsBlockedNotUnsupported() throws {
        let elements = try requireElements()

        let snapshot = resolver.resolveSnapshot(
            focusedElement: elements.secure,
            application: NSRunningApplication.current
        )

        guard case let .blocked(reason) = snapshot.capability else {
            return XCTFail("Expected blocked, got \(snapshot.capability.summary)")
        }
        XCTAssertTrue(reason.contains("Secure"), "Got: \(reason)")
        XCTAssertEqual(snapshot.context?.isSecure, true)
    }

    func test_resolveSnapshot_nonEditableElementHasDeterministicCapability() throws {
        _ = try requireElements()

        let appElement = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowValue) == .success,
              let windows = windowValue as? [AnyObject],
              let first = windows.first,
              CFGetTypeID(first) == AXUIElementGetTypeID() else {
            throw XCTSkip("Window AX element unavailable")
        }
        let windowElement = unsafeBitCast(first, to: AXUIElement.self)

        let snapshot = resolver.resolveSnapshot(
            focusedElement: windowElement,
            application: NSRunningApplication.current
        )

        // Whichever editable the candidate walk happens to find (the window owns a text view and a
        // secure field), the shape must match the resolver's contract: supported and blocked
        // snapshots always carry context (blocked keeps it for diagnostics), unsupported never does.
        switch snapshot.capability {
        case .supported, .blocked:
            XCTAssertNotNil(snapshot.context)
        case .unsupported:
            XCTAssertNil(snapshot.context)
        }
    }

    func test_resolveSnapshot_caretWindowBoundsLargeDocuments() throws {
        let elements = try requireElements()
        let hugePrefix = String(repeating: "a", count: 6_000)
        Self.textView?.string = hugePrefix + "tail"
        Self.textView?.setSelectedRange(NSRange(location: 6_000, length: 0))
        defer {
            Self.textView?.string = Self.bodyText
            Self.textView?.setSelectedRange(NSRange(location: 8, length: 0))
        }

        let snapshot = resolver.resolveSnapshot(
            focusedElement: elements.text,
            application: NSRunningApplication.current
        )

        guard let context = snapshot.context else {
            return XCTFail("Expected a context for the large document")
        }
        XCTAssertLessThan(
            context.precedingText.utf16.count,
            FocusedInputSnapshot.textWindowUTF16 + FocusedInputSnapshot.textWindowStepUTF16,
            "The caret window must cap what flows into equality checks and signatures"
        )
        XCTAssertGreaterThanOrEqual(
            context.precedingText.utf16.count,
            FocusedInputSnapshot.textWindowUTF16,
            "A cut window still holds a full window, so precedingTextMayBeTruncated stays true"
        )
        XCTAssertTrue(context.precedingText.allSatisfy { $0 == "a" })
        XCTAssertEqual(context.trailingText, "tail")
    }
}

/// The sign-in field gate (`CredentialFieldDetector`) wired through the live resolver: a real
/// single-line AppKit field, read over AX, so the attribute reads, the per-session label cache, and
/// the per-poll typed-text check are exercised together rather than only as pure strings.
@MainActor
final class FocusSnapshotResolverCredentialLiveTests: XCTestCase {
    private static let fieldIdentifier = "cotabby-resolver-credential-field"

    private var window: NSWindow?
    private var field: NSTextField?

    override func tearDown() {
        window?.orderOut(nil)
        window = nil
        field = nil
        super.tearDown()
    }

    /// Hosts one editing `NSTextField` (or the given subclass instance) and returns its AX element,
    /// or skips where self-process AX is unavailable.
    private func makeFieldElement(
        placeholder: String,
        text: String,
        searchField: Bool = false,
        textField: NSTextField? = nil
    ) throws -> AXUIElement {
        let window = NSWindow(
            contentRect: NSRect(x: 220, y: 220, width: 360, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let frame = NSRect(x: 10, y: 28, width: 300, height: 24)
        let field = textField ?? (searchField ? NSSearchField(frame: frame) : NSTextField(frame: frame))
        field.frame = frame
        field.placeholderString = placeholder
        field.setAccessibilityIdentifier(Self.fieldIdentifier)
        window.contentView?.addSubview(field)
        window.orderFrontRegardless()
        self.window = window
        self.field = field
        setText(text)

        let appElement = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let element = Self.findField(under: appElement, depth: 0) {
                return element
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        throw XCTSkip("Self-process AX is unavailable in this environment")
    }

    /// Replaces the text the way typing would leave it: field editor active, caret at the end.
    private func setText(_ text: String) {
        guard let window, let field else { return }
        window.makeFirstResponder(nil)
        field.stringValue = text
        window.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    private static func findField(under element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth <= 8 else { return nil }
        if AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: element) == (kAXTextFieldRole as String),
           AXHelper.accessibilityIdentifier(of: element) == fieldIdentifier {
            return element
        }
        for child in AXHelper.childElements(of: element) {
            if let found = findField(under: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private func capability(of element: AXUIElement, focusChangeSequence: UInt64, resolver: FocusSnapshotResolver) -> FocusCapability {
        resolver.resolveSnapshot(
            focusedElement: element,
            application: NSRunningApplication.current,
            focusChangeSequence: focusChangeSequence
        ).capability
    }

    func test_signInPlaceholderBlocksTheField_andLabelsAreReadAtMostOncePerInterval() throws {
        let element = try makeFieldElement(placeholder: "Email or phone", text: "realdeepdark")
        var now: TimeInterval = 100
        let resolver = FocusSnapshotResolver(uptime: { now })
        let credentialBlock = FocusCapability.blocked(CredentialFieldDetector.blockedReason)
        let interval = FocusSnapshotResolver.fieldLabelRefreshInterval

        XCTAssertEqual(capability(of: element, focusChangeSequence: 7, resolver: resolver), credentialBlock)

        // Within the interval a poll reuses the reading, so a relabel is not seen yet...
        field?.placeholderString = "Notes"
        now += interval / 2
        XCTAssertEqual(capability(of: element, focusChangeSequence: 7, resolver: resolver), credentialBlock)
        // ...and once it has passed, the same session reads the field again.
        now += interval
        XCTAssertNotEqual(capability(of: element, focusChangeSequence: 7, resolver: resolver), credentialBlock)

        // A new focus session reads at once, however fresh the last reading is.
        field?.placeholderString = "Email or phone"
        XCTAssertEqual(capability(of: element, focusChangeSequence: 8, resolver: resolver), credentialBlock)
    }

    func test_typedAddressBlocksAnUnlabelledField_onTheNextPoll() throws {
        let element = try makeFieldElement(placeholder: "Account", text: "alice")
        let resolver = FocusSnapshotResolver()
        let credentialBlock = FocusCapability.blocked(CredentialFieldDetector.blockedReason)

        XCTAssertNotEqual(capability(of: element, focusChangeSequence: 3, resolver: resolver), credentialBlock)
        // Same focus session: the typed text is judged on every poll, unlike the cached labels.
        setText("alice@")
        XCTAssertEqual(capability(of: element, focusChangeSequence: 3, resolver: resolver), credentialBlock)
    }

    func test_searchPlaceholderAloneDoesNotBlockANativeField() throws {
        // A native field outside any web area is judged by role only: an unlisted browser's native
        // address bar looks exactly like this one and must stay supported. A web page's placeholder
        // (Teams' search box) is covered by `SearchFieldDetectorTests`.
        let element = try makeFieldElement(placeholder: "Search or ask anything", text: "san")

        XCTAssertNotEqual(
            capability(of: element, focusChangeSequence: 4, resolver: FocusSnapshotResolver()),
            .blocked(SearchFieldDetector.blockedReason)
        )
    }

    func test_searchFieldSubroleBlocksTheField() throws {
        // NSSearchField reports role AXTextField with subrole AXSearchField; no label is needed.
        let element = try makeFieldElement(placeholder: "", text: "san", searchField: true)

        XCTAssertEqual(
            capability(of: element, focusChangeSequence: 5, resolver: FocusSnapshotResolver()),
            .blocked(SearchFieldDetector.blockedReason)
        )
    }

    func test_ordinaryTextFieldIsNotTakenForASearchBox() throws {
        let element = try makeFieldElement(placeholder: "Type a message", text: "san")

        XCTAssertNotEqual(
            capability(of: element, focusChangeSequence: 6, resolver: FocusSnapshotResolver()),
            .blocked(SearchFieldDetector.blockedReason)
        )
    }

    /// A page can switch one input between type=text and type=password while AX keeps the element.
    /// The role pair is judged on every poll, so the switch is caught inside the focus session, and
    /// a field seen secure stays blocked when the password is revealed again.
    func test_fieldThatTurnsSecureMidSessionIsBlockedAndStaysBlocked() throws {
        SubroleSwitchingTextField.reportsSecureSubrole = false
        defer { SubroleSwitchingTextField.reportsSecureSubrole = false }
        let element = try makeFieldElement(placeholder: "Notes", text: "hello", textField: SubroleSwitchingTextField(frame: .zero))
        let resolver = FocusSnapshotResolver()
        let secureBlock = FocusCapability.blocked("Secure text input is active.")

        XCTAssertNotEqual(capability(of: element, focusChangeSequence: 9, resolver: resolver), secureBlock)

        SubroleSwitchingTextField.reportsSecureSubrole = true
        guard AXHelper.stringValue(for: kAXSubroleAttribute as CFString, on: element) == "AXSecureTextField" else {
            throw XCTSkip("AppKit did not report the overridden subrole over AX")
        }
        XCTAssertEqual(capability(of: element, focusChangeSequence: 9, resolver: resolver), secureBlock)

        // Revealed again, same session: still blocked.
        SubroleSwitchingTextField.reportsSecureSubrole = false
        XCTAssertEqual(capability(of: element, focusChangeSequence: 9, resolver: resolver), secureBlock)

        // A new focus session judges the field afresh.
        XCTAssertNotEqual(capability(of: element, focusChangeSequence: 10, resolver: resolver), secureBlock)
    }
}

/// An `NSTextField` whose AX subrole a test can switch, standing in for a web input that flips
/// between type=text and type=password on one AX element. The switch is static so the subclass adds
/// no stored property: a `@MainActor` class with one takes the back-deployed isolated-deinit path
/// that aborts the macOS 15 test host (#908).
private final class SubroleSwitchingTextField: NSTextField {
    static var reportsSecureSubrole = false

    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        Self.reportsSecureSubrole ? .secureTextField : super.accessibilitySubrole()
    }
}

/// The read-only gate (`ReadOnlyFieldDetector`) wired through the live resolver. An AppKit text view
/// stands in for Chromium's text field: it advertises the attribute names Chromium does and answers
/// the settable question through the same old-style method Chromium implements. What Chromium itself
/// answers is not tested here; that comes from its source.
@MainActor
final class FocusSnapshotResolverReadOnlyLiveTests: XCTestCase {
    private static let fieldIdentifier = "cotabby-resolver-read-only-field"
    private static let readOnlyBlock = FocusCapability.blocked(ReadOnlyFieldDetector.blockedReason)

    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        ChromiumTextAreaStandIn.reset()
    }

    override func tearDown() {
        window?.orderOut(nil)
        window = nil
        ChromiumTextAreaStandIn.reset()
        super.tearDown()
    }

    /// Hosts the stand-in, inside a web area unless told otherwise, and returns its AX element.
    private func makeField(inWebPage: Bool = true) throws -> AXUIElement {
        let frame = NSRect(x: 0, y: 0, width: 440, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = inWebPage ? WebAreaStandIn(frame: frame) : NSView(frame: frame)
        let field = ChromiumTextAreaStandIn(frame: frame)
        field.string = "If CI fails because of your change, fix it."
        field.setAccessibilityIdentifier(Self.fieldIdentifier)
        field.setSelectedRange(NSRange(location: 8, length: 0))
        container.addSubview(field)
        window.contentView?.addSubview(container)
        window.orderFrontRegardless()
        window.makeFirstResponder(field)
        self.window = window

        let appElement = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let element = Self.findField(under: appElement, depth: 0) {
                return element
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        throw XCTSkip("Self-process AX is unavailable in this environment")
    }

    private static func findField(under element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth <= 8 else { return nil }
        if AXHelper.accessibilityIdentifier(of: element) == fieldIdentifier {
            return element
        }
        return AXHelper.childElements(of: element).lazy.compactMap { findField(under: $0, depth: depth + 1) }.first
    }

    private func capability(of element: AXUIElement, resolver: FocusSnapshotResolver? = nil) -> FocusCapability {
        (resolver ?? FocusSnapshotResolver()).resolveSnapshot(
            focusedElement: element,
            application: NSRunningApplication.current,
            focusChangeSequence: 1
        ).capability
    }

    func test_readOnlyPageTextIsBlocked_andKeepsItsContext() throws {
        let element = try makeField()
        ChromiumTextAreaStandIn.isValueSettable = false

        let snapshot = FocusSnapshotResolver().resolveSnapshot(
            focusedElement: element, application: NSRunningApplication.current
        )

        XCTAssertEqual(snapshot.capability, Self.readOnlyBlock)
        XCTAssertEqual(snapshot.context?.precedingText, "If CI fa", "The field stays the target; no neighbor is taken")
    }

    func test_fieldsThatAreNotProvenReadOnlyStaySupported() throws {
        let element = try makeField()
        XCTAssertEqual(capability(of: element), .supported, "settable")

        ChromiumTextAreaStandIn.isValueSettable = false
        ChromiumTextAreaStandIn.isEnabled = false
        XCTAssertEqual(capability(of: element), .supported, "disabled by the page")

        ChromiumTextAreaStandIn.isEnabled = true
        ChromiumTextAreaStandIn.extraAttributes = ["ChromeAXNodeId"]
        XCTAssertEqual(capability(of: element), .supported, "a contenteditable, which lists no AXOwns")

        ChromiumTextAreaStandIn.extraAttributes = []
        XCTAssertEqual(capability(of: element), .supported, "not Chromium")
    }

    func test_fieldOutsideAPageStaysSupported() throws {
        let element = try makeField(inWebPage: false)
        ChromiumTextAreaStandIn.isValueSettable = false
        XCTAssertEqual(capability(of: element), .supported)
    }

    /// A writable field is asked once per interval; read-only text is asked on every poll, because a
    /// page may drop `readonly` the moment its field gains focus.
    func test_writableAnswerIsReusedForAnInterval_andReadOnlyAnswerIsNot() throws {
        let element = try makeField()
        var now: TimeInterval = 100
        let resolver = FocusSnapshotResolver(uptime: { now })
        let interval = FocusSnapshotResolver.fieldLabelRefreshInterval

        XCTAssertEqual(capability(of: element, resolver: resolver), .supported)
        XCTAssertEqual(ChromiumTextAreaStandIn.settableQuestions, 1)
        now += interval / 2
        XCTAssertEqual(capability(of: element, resolver: resolver), .supported)
        XCTAssertEqual(ChromiumTextAreaStandIn.settableQuestions, 1)

        ChromiumTextAreaStandIn.isValueSettable = false
        now += interval
        XCTAssertEqual(capability(of: element, resolver: resolver), Self.readOnlyBlock)
        ChromiumTextAreaStandIn.isValueSettable = true
        XCTAssertEqual(capability(of: element, resolver: resolver), .supported, "On the very next poll")
    }

    /// Any other reason to leave a field alone, such as a call that failed, holds for that poll only.
    func test_onlyASettableAnswerIsReused() throws {
        let element = try makeField()
        let resolver = FocusSnapshotResolver(uptime: { 100 })
        ChromiumTextAreaStandIn.isValueSettable = false
        ChromiumTextAreaStandIn.isEnabled = false
        XCTAssertEqual(capability(of: element, resolver: resolver), .supported)

        ChromiumTextAreaStandIn.isEnabled = true
        XCTAssertEqual(capability(of: element, resolver: resolver), Self.readOnlyBlock, "On the very next poll")
    }
}

/// The root of a web page as Accessibility shows it.
private final class WebAreaStandIn: NSView {
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { NSAccessibility.Role(rawValue: "AXWebArea") }
}

/// The state is static for the reason given at `SubroleSwitchingTextField`.
private final class ChromiumTextAreaStandIn: NSTextView {
    static var isValueSettable = true
    static var isEnabled = true
    static var extraAttributes: [String] = []
    static var settableQuestions = 0

    static func reset() {
        isValueSettable = true
        isEnabled = true
        extraAttributes = ["ChromeAXNodeId", "AXOwns"]
        settableQuestions = 0
    }

    override func isAccessibilityEnabled() -> Bool { Self.isEnabled }

    // Chromium still implements these two, which AppKit deprecated in favor of one method per
    // attribute but goes on calling.
    override func accessibilityAttributeNames() -> [NSAccessibility.Attribute] {
        super.accessibilityAttributeNames() + Self.extraAttributes.map { NSAccessibility.Attribute(rawValue: $0) }
    }

    override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        guard attribute == .value else { return super.accessibilityIsAttributeSettable(attribute) }
        Self.settableQuestions += 1
        return Self.isValueSettable
    }
}
