import AppKit
import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class DesignSystemTests: XCTestCase {
    func test_bundledDisplayFontLoads() {
        XCTAssertTrue(DesignFont.isDisplayFontAvailable)
        XCTAssertEqual(
            NSFont(name: DesignFont.displayPostScriptName, size: 15)?.familyName, "Gabarito",
            "the semibold instance's PostScript name changed"
        )
    }

    // The gallery is compiled only in Debug, and the phrase evaluations build these tests in Release.
    #if DEBUG
    func test_galleryDrawsInLightAndDark() throws {
        for dark in [false, true] {
            let image = try ViewSnapshot.capture(DesignSystemGallery(), dark: dark, name: "gallery")
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 20)
        }
    }
    #endif

    // MARK: - Help tips

    func test_aHelpTipOpensOnceThePointerRestsOnItAndClosesWhenItLeaves() {
        var tip = HelpTipState()
        tip.hover(true)
        XCTAssertFalse(tip.isOpen)
        tip.waited()
        XCTAssertTrue(tip.isOpen)
        tip.hover(false)
        XCTAssertFalse(tip.isOpen)
        // The pointer only passed over it.
        tip.hover(true)
        tip.hover(false)
        tip.waited()
        XCTAssertFalse(tip.isOpen)
    }

    func test_aClickedHelpTipStaysUntilItIsClosed_andDoesNotOpenAgainByItself() {
        var tip = HelpTipState()
        tip.hover(true)
        tip.click()
        tip.hover(false)
        XCTAssertTrue(tip.isOpen)
        tip.close()
        XCTAssertFalse(tip.isOpen)

        // Clicked and closed with Escape before the wait was over, with the pointer still there.
        tip.hover(true)
        tip.click()
        tip.close()
        tip.waited()
        XCTAssertFalse(tip.isOpen)
    }

    // MARK: - Brand

    func test_brandText_isReadableInLightAndDark() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let fill = try Self.luminance(of: CotabbyBrand.accent, in: name)
            let text = try Self.luminance(of: CotabbyBrand.onAccent, in: name)
            let contrast = (max(fill, text) + 0.05) / (min(fill, text) + 0.05)
            // WCAG asks for 4.5:1 for text this size.
            XCTAssertGreaterThan(contrast, 4.5, name.rawValue)
        }
    }

    /// Snapshot windows are never active, which is when macOS drops the tint of its own buttons.
    func test_brandButton_keepsItsColorInAnInactiveWindow() throws {
        for dark in [false, true] {
            let button = Button("Allow") {}.buttonStyle(.brandProminent)
            let bitmap = try ViewSnapshot.capture(button, dark: dark, name: "brand-button")
            // Inside the left padding, halfway down: background only, no letters.
            let pixel = try XCTUnwrap(bitmap.colorAt(x: 14, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            let expected = try Self.srgb(CotabbyBrand.accent, in: dark ? .darkAqua : .aqua)
            XCTAssertEqual(pixel.redComponent, expected.redComponent, accuracy: 0.05)
            XCTAssertEqual(pixel.greenComponent, expected.greenComponent, accuracy: 0.05)
            XCTAssertEqual(pixel.blueComponent, expected.blueComponent, accuracy: 0.05)
        }
    }

    /// The menu bar draws the cat 18 points tall. Art of any other size is scaled, which blurs it.
    func test_menuBarCat_isDrawnAtItsOwnSize() throws {
        let image = try XCTUnwrap(NSImage(named: "MenuBarCatIcon"))
        XCTAssertEqual(image.size, NSSize(width: 15, height: 18))
        XCTAssertTrue(image.isTemplate)
    }

    private static func srgb(_ color: Color, in appearance: NSAppearance.Name) throws -> NSColor {
        var resolved: NSColor?
        try XCTUnwrap(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB)
        }
        return try XCTUnwrap(resolved)
    }

    /// Relative luminance as WCAG defines it.
    private static func luminance(of color: Color, in appearance: NSAppearance.Name) throws -> CGFloat {
        let color = try srgb(color, in: appearance)
        let linear = [color.redComponent, color.greenComponent, color.blueComponent].map {
            $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    // MARK: - Text fields

    /// Clicking into a field must leave it ready to type in. Changing the field's alignment as it took focus
    /// made AppKit end the edit at once, so nothing typed or pasted ever arrived.
    func test_aTextFieldTakesWhatIsTypedAndPasted() throws {
        for isSecure in [false, true] {
            let typed = TypedText()
            let window = FocusedWindow(
                contentRect: CGRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: TypedTextField(typed: typed, isSecure: isSecure))
            defer { window.close() }
            runMainLoop()

            let field = try XCTUnwrap(window.contentView.flatMap(Self.editableField))
            XCTAssertTrue(window.makeFirstResponder(field))
            runMainLoop()
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "Editing ended by itself, secure: \(isSecure)")
            editor.insertText("sk-", replacementRange: NSRange(location: NSNotFound, length: 0))
            runMainLoop()

            // A pasteboard of its own, so the test leaves the user's clipboard alone.
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.setString("123", forType: .string)
            XCTAssertTrue(editor.readSelection(from: pasteboard, type: .string))
            runMainLoop()

            XCTAssertEqual(typed.text, "sk-123", "secure: \(isSecure)")
            XCTAssertNotNil(field.currentEditor(), "Still editing, secure: \(isSecure)")
        }
    }

    private func runMainLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }

    private static func editableField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap(editableField).first
    }
}

/// Reports itself as the key window without being shown, which SwiftUI needs before it follows focus.
private final class FocusedWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

private final class TypedText: ObservableObject {
    @Published var text = ""
}

private struct TypedTextField: View {
    @ObservedObject var typed: TypedText
    let isSecure: Bool

    var body: some View {
        DesignTextField(accessibilityName: "Key", text: $typed.text, prompt: "Paste your key", isSecure: isSecure)
            .padding()
    }
}
