import SwiftUI

// File overview:
// The example at the top of the Look page and the sentence under it. In place of a made-up style it uses
// what the overlay uses: the same grays, the same size limits, and the popup and field mark themselves.

struct LookExample: View {
    static let typed = "I'll"

    @ObservedObject var settings: SuggestionSettingsModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: DesignSpacing.small) {
            if settings.mirrorPreference == .alwaysMirror {
                Text(Self.typed)
                popup
            } else {
                Text(Self.typed + " ") + inlineSuggestion
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example of how suggestions look")
        if let key = settings.acceptanceHintLabel {
            DesignKeycap(label: key, isDimmed: true).accessibilityLabel("Key shown: \(key)")
        }
        if settings.showIndicator {
            FieldEdgeIconIndicatorView()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Mark shown on the field")
        }
    }

    private var inlineSuggestion: Text {
        let size = LookExampleSize.inline(
            matchesText: settings.matchesHostTextSize, multiplier: settings.ghostTextSizeMultiplier,
            smallest: settings.ghostFontSizeFloor, largest: settings.ghostFontSizeCeiling
        )
        return Text("have the draft ready")
            .font(.system(size: size, weight: settings.isGhostTextBold ? .bold : .regular))
            .italic(settings.isGhostTextItalic)
            .foregroundColor(settings.lookColor.color(isDark: colorScheme == .dark).opacity(settings.ghostTextOpacity))
    }

    /// The popup's own view. Its position does not matter here, so its frame is left empty.
    private var popup: some View {
        MirrorOverlayView(
            layout: MirrorOverlayLayout(
                panelFrame: .zero,
                fontSize: LookExampleSize.popup(
                    matchesText: settings.matchesHostTextSize, multiplier: settings.ghostTextSizeMultiplier,
                    smallest: settings.ghostFontSizeFloor, largest: settings.ghostFontSizeCeiling
                ),
                suggestionText: "have the draft ready", highlightedPrefix: "have", isRightToLeft: false,
                isBold: settings.isGhostTextBold, isItalic: settings.isGhostTextItalic
            ),
            customColor: SuggestionTextColorCodec.color(fromHex: settings.customSuggestionTextColorHex),
            keycapLabel: nil, opacity: settings.ghostTextOpacity, isCorrection: false
        )
        .fixedSize()
    }
}

/// How large the example's suggestion is. It follows the overlay's rules: matching the text sets the
/// size and both limits aside, and the popup scales from a size of its own.
enum LookExampleSize {
    /// The size of the example's typed text (`DesignFont.summary`), standing in for the user's app.
    static let typed: CGFloat = 15
    /// The popup's size before the user's setting, as in `MirrorOverlayLayout`.
    static let popupBase: CGFloat = 13

    static func inline(matchesText: Bool, multiplier: Double, smallest: Double, largest: Double) -> CGFloat {
        size(typed, matchesText: matchesText, multiplier: multiplier, smallest: smallest, largest: largest)
    }

    static func popup(matchesText: Bool, multiplier: Double, smallest: Double, largest: Double) -> CGFloat {
        size(popupBase, matchesText: matchesText, multiplier: multiplier, smallest: smallest, largest: largest)
    }

    private static func size(
        _ base: CGFloat, matchesText: Bool, multiplier: Double, smallest: Double, largest: Double
    ) -> CGFloat {
        guard !matchesText else { return typed }
        return GhostFontSizeLimits.clamped(
            base * CGFloat(multiplier), floor: CGFloat(smallest), ceiling: CGFloat(largest)
        )
    }
}

enum LookSentence {
    static func parts(for settings: SuggestionSettingsModel) -> [SettingsSentencePart] {
        let look = settings.lookPhrase
        return [
            .strong(look.prefix(1).uppercased() + look.dropFirst()), .plain(", "),
            .strong(percent(settings.ghostTextOpacity)), .plain(" strength, "),
            .strong(settings.matchesHostTextSize ? "same size as yours" : percent(settings.ghostTextSizeMultiplier) + " size"),
            .plain(".")
        ]
    }

    static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }
}

extension SuggestionSettingsModel {
    var lookColor: GhostTextColorPreset { .stored(hex: customSuggestionTextColorHex) }
}

extension GhostTextColorPreset {
    /// Automatic is the gray the overlay falls back to, which depends on light and dark.
    func color(isDark: Bool) -> Color {
        SuggestionTextColorCodec.color(fromHex: hex) ?? GhostTextPalette.automaticTextColor(dark: isDark)
    }

    /// White, or a saved color so close to it that it disappears on a light background too. The weights are
    /// how bright the eye finds red, green and blue; the palette's brightest color, yellow, comes to 0.7.
    var isNearlyWhite: Bool {
        guard let color = SuggestionTextColorCodec.nsColor(fromHex: hex) else { return false }
        return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent > 0.85
    }
}
