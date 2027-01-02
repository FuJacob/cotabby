import AppKit
import SwiftUI

/// File overview:
/// The interface's colors and measurements, named by the job they do. Views ask for
/// `DesignColor.textSecondary`, never for a gray, so light mode, dark mode and a later palette change
/// are all settled here.
///
/// These are caseless enums because they are only namespaces: nothing creates or owns one.

enum DesignColor {
    /// Behind everything in a window or the menu.
    static let background = dynamic(light: 0xFCFCFD, dark: 0x18191C)
    /// Behind a group that stands apart from the background, such as the status.
    static let surface = dynamic(light: 0x141828, lightAlpha: 0.05, dark: 0xFFFFFF, darkAlpha: 0.07)
    static let text = dynamic(light: 0x1B1C20, dark: 0xEDEDF0)
    static let textSecondary = dynamic(light: 0x646771, dark: 0x9B9DA6)
    /// Hairlines between groups.
    static let divider = dynamic(light: 0x141828, lightAlpha: 0.07, dark: 0xFFFFFF, darkAlpha: 0.07)
    /// The outline around a window or the menu.
    static let edge = dynamic(light: 0x141828, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.09)
    /// Behind a control while the pointer is over it.
    static let hover = dynamic(light: 0x141828, lightAlpha: 0.05, dark: 0xFFFFFF, darkAlpha: 0.06)
    /// Behind a window's list of pages.
    static let sidebar = dynamic(light: 0xF3F4F6, dark: 0x141518)
    /// Behind the chosen item in a list or a row of choices, and behind fields to type in.
    static let selection = dynamic(light: 0x141828, lightAlpha: 0.07, dark: 0xFFFFFF, darkAlpha: 0.08)

    /// Switches that are on, and the one filled button a view may have. Monochrome on purpose:
    /// amber, for a problem, is the only color that means something.
    static let controlOn = dynamic(light: 0x1B1C20, dark: 0xEDEDF0)
    static let onControl = dynamic(light: 0xFFFFFF, dark: 0x18191C)
    /// Dark enough in light mode for the switch to stand out from the window (3:1).
    static let controlOff = dynamic(light: 0x8C8F99, dark: 0x44464D)
    /// Behind a filled button that cannot be pressed. Paler than `controlOff`, so its words stay readable.
    static let controlDisabled = dynamic(light: 0xCFD1D8, dark: 0x44464D)
    static let knobOff = dynamic(light: 0xFFFFFF, dark: 0xC9CAD0)

    /// The user has something to fix. Never decoration.
    static let attention = dynamic(light: 0xF0A030, dark: 0xF0A030)
    /// `attention` as text, darker in light mode so it can be read on white.
    static let attentionText = dynamic(light: 0x9A5B00, dark: 0xF0A030)
    /// A corrected spelling, and something that just worked.
    static let positive = dynamic(light: 0x1F7F45, dark: 0x3DB36B)
    /// The dotted line under a misspelled word.
    static let misspelling = dynamic(light: 0xE5574F, dark: 0xE5574F)
    /// A suggestion that has not been accepted yet, where a page shows an example of one.
    static let suggestion = dynamic(light: 0x737680, dark: 0x8B8E98)
    /// "Support us", the one block that is allowed to be friendly.
    static let support = dynamic(light: 0xA3195B, dark: 0xF7A8CD)
    static let supportSurface = dynamic(light: 0xFDE4EF, dark: 0xEC4899, darkAlpha: 0.17)

    /// The logo's two colors, the same in light and dark mode. Only for drawing the logo itself: royal ink is
    /// nearly invisible on a dark window, so everything else in the brand's color uses `brand`.
    static let logoInk = dynamic(light: 0x1C3480, dark: 0x1C3480)
    static let logoCat = dynamic(light: 0xFFF9F0, dark: 0xFFF9F0)

    /// Brand icons, outlines and filled controls: royal ink, or the logo's off-white in dark mode.
    static let brand = dynamic(light: 0x1C3480, dark: 0xFFF9F0)

    /// An `NSColor` with a provider asks again whenever the appearance changes, so a view keeps one
    /// `Color` value and still follows light and dark.
    private static func dynamic(
        light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? color(dark, alpha: darkAlpha)
                : color(light, alpha: lightAlpha)
        })
    }

    private static func color(_ hex: UInt32, alpha: CGFloat) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

enum DesignSpacing {
    static let tight: CGFloat = 4
    static let small: CGFloat = 8
    static let medium: CGFloat = 12
    /// The inset from a window or menu edge to its content.
    static let edge: CGFloat = 16
    /// The height of one setting row, tall enough to click without aiming.
    static let rowHeight: CGFloat = 34
    /// The inset from the sidebar to a settings page's content.
    static let page: CGFloat = 36
}

enum DesignRadius {
    static let control: CGFloat = 6
    static let box: CGFloat = 9
    static let panel: CGFloat = 13
}
