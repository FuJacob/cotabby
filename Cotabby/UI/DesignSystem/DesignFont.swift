import AppKit
import CoreText
import Logging
import SwiftUI

/// File overview:
/// The redesigned interface's text styles, and the loading of Gabarito, the typeface bundled for
/// Cotabby's name and page titles. Everything people read or operate stays in the system font, which
/// is drawn for small sizes and follows the rest of macOS.
enum DesignFont {
    /// Cotabby's name in the menu.
    static let brand = display(size: 15)
    static let pageTitle = display(size: 20)
    static let body = Font.system(size: 13)
    static let bodyEmphasized = Font.system(size: 13, weight: .medium)
    /// The example or status at the top of a settings page, and the sentence under it.
    static let summary = Font.system(size: 15, weight: .medium)
    static let summaryLine = Font.system(size: 14)
    static let caption = Font.system(size: 12)
    static let footnote = Font.system(size: 11)

    /// First-run setup has a window to itself and says less, so its words are larger.
    static let setupTitle = display(size: 24)
    static let setupMessage = Font.system(size: 15)
    /// The suggestion on the first page.
    static let setupExample = Font.system(size: 34)

    /// Gabarito is one variable font file; this is the PostScript name of its semibold instance.
    static let displayPostScriptName = "Gabarito-Regular_SemiBold"

    private static func display(size: CGFloat) -> Font {
        guard isDisplayFontAvailable, let font = NSFont(name: displayPostScriptName, size: size) else {
            return .system(size: size, weight: .semibold, design: .rounded)
        }
        return Font(font as CTFont)
    }

    /// Registers the font for this process only, so nothing is installed on the user's Mac. A static
    /// `let` runs once, on first use, and Swift makes that safe across threads.
    static let isDisplayFontAvailable: Bool = {
        guard let url = Bundle.main.url(forResource: "Gabarito", withExtension: "ttf") else {
            CotabbyLogger.app.error("Gabarito is missing from the app bundle; using the system font")
            return false
        }
        var error: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { return true }
        // The call hands back an error we own, so it is taken rather than leaked.
        let reason = error?.takeRetainedValue().localizedDescription ?? "unknown"
        // "Already registered" also lands here, so ask for the font before giving up on it.
        if NSFont(name: displayPostScriptName, size: 12) != nil { return true }
        CotabbyLogger.app.error("Could not register Gabarito: \(reason)")
        return false
    }()
}
