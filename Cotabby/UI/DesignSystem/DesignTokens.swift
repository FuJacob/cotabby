import AppKit
import SwiftUI

/// File overview:
/// The redesigned interface's colors and measurements, named by the job they do. Views ask for
/// `DesignColor.textSecondary`, never for a gray, so light mode, dark mode and a later palette change
/// are all settled here.
///
/// These are caseless enums because they are only namespaces: nothing creates or owns one.

enum DesignColor {
    /// Behind everything in a window or the menu.
    static let background = dynamic(light: 0xFCFCFD, dark: 0x18191C)
    static let text = dynamic(light: 0x1B1C20, dark: 0xEDEDF0)
    static let textSecondary = dynamic(light: 0x646771, dark: 0x9B9DA6)
    /// Words Cotabby would write, wherever the interface imitates a suggestion.
    static let textGhost = dynamic(light: 0x737680, dark: 0x8B8E98)
    /// Hairlines between groups.
    static let divider = dynamic(light: 0x141828, lightAlpha: 0.07, dark: 0xFFFFFF, darkAlpha: 0.07)
    /// The outline around a window or the menu.
    static let edge = dynamic(light: 0x141828, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.09)
    /// Behind a control while the pointer is over it.
    static let hover = dynamic(light: 0x141828, lightAlpha: 0.05, dark: 0xFFFFFF, darkAlpha: 0.06)

    /// Switches that are on, and the one filled button a view may have. Monochrome on purpose, so
    /// blue keeps meaning "Cotabby's cursor" and nothing else.
    static let controlOn = dynamic(light: 0x1B1C20, dark: 0xEDEDF0)
    static let onControl = dynamic(light: 0xFFFFFF, dark: 0x18191C)
    /// Dark enough in light mode for the switch to stand out from the window (3:1).
    static let controlOff = dynamic(light: 0x8C8F99, dark: 0x44464D)
    /// Behind a filled button that cannot be pressed. Paler than `controlOff`, so its words stay readable.
    static let controlDisabled = dynamic(light: 0xCFD1D8, dark: 0x44464D)
    static let knobOff = dynamic(light: 0xFFFFFF, dark: 0xC9CAD0)

    /// Cotabby is working. The only accent.
    static let accent = dynamic(light: 0x007AFF, dark: 0x2F8CFF)
    /// Cotabby is quiet and nothing is wrong.
    static let resting = dynamic(light: 0xA3A6B0, dark: 0x6D707A)
    /// The user has something to fix. Never decoration.
    static let attention = dynamic(light: 0xF0A030, dark: 0xF0A030)
    /// The logo's own blue, which is the same in light and dark.
    static let brand = dynamic(light: 0x007AFF, dark: 0x007AFF)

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
}

enum DesignRadius {
    static let control: CGFloat = 6
    static let panel: CGFloat = 13
}
