import SwiftUI

/// File overview:
/// Cotabby's brand colors and brand button, shared by every surface that speaks in the brand voice
/// (onboarding, the permission reminder, and Settings' Home and About). Pinned rather than derived
/// from `Color.accentColor` so brand moments stay on-brand even when the user picks a different
/// system accent; ordinary interactive controls should keep following the system accent.
///
/// The hex values live in `DesignColor` with the rest of the palette. This file only says which one
/// each job uses.
enum CotabbyBrand {
    /// Royal ink, the logo's background, in both appearances. For glows, and for tiles that carry a
    /// white symbol.
    static let ink = DesignColor.brandInk

    /// Icons, outlines and filled controls. Royal ink is nearly invisible on a dark window, so dark
    /// mode uses the logo's off-white instead.
    static let accent = DesignColor.brand

    /// Words and symbols on top of `accent`, which is light in dark mode. Never plain white.
    static let onAccent = DesignColor.onBrand
}

/// The filled button for a brand surface's main action.
///
/// It draws its own background instead of tinting `.borderedProminent`: macOS drops that tint while
/// the window is inactive, which would leave royal ink words on a dark gray button. Onboarding is
/// inactive exactly when it matters, while the user is over in System Settings granting access.
struct BrandButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    private var isLarge: Bool { controlSize == .large }

    /// The shape of the system's large buttons: a pill since macOS 26, a rounded rectangle before.
    private var shape: AnyShape {
        if #available(macOS 26.0, *) {
            AnyShape(Capsule())
        } else {
            AnyShape(RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous))
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? CotabbyBrand.onAccent : DesignColor.textSecondary)
            .padding(.horizontal, isLarge ? 14 : 11)
            // The heights of the system buttons it sits beside, such as Back.
            .frame(minHeight: isLarge ? 28 : 24)
            .background(isEnabled ? CotabbyBrand.accent : DesignColor.controlDisabled, in: shape)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(shape)
    }
}

extension ButtonStyle where Self == BrandButtonStyle {
    static var brandProminent: Self { Self() }
}
