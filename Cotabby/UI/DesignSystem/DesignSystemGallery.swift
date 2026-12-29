#if DEBUG
import SwiftUI

/// File overview:
/// Every design-system component on one page, to look at while changing one. It has two readers: the
/// Xcode previews below, and `DesignSystemTests`, which can write it to a PNG. Debug only, so
/// none of it ships.
struct DesignSystemGallery: View {
    @State private var isOn = true
    @State private var isOff = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.edge) {
            Text("Cotabby").font(DesignFont.pageTitle).foregroundStyle(DesignColor.text)

            StatusSentence(tone: .working, lead: "Ready", completion: "when you are", isAnimating: false)
            StatusSentence(tone: .resting, lead: "Paused", completion: "until 3:30 PM")
            StatusSentence(tone: .resting, lead: "Cotabby is off")
            StatusSentence(tone: .attention, lead: "Can't reach your endpoint")

            HairlineDivider()

            HStack(spacing: 14) {
                Button("Try Again") {}.buttonStyle(.designPrimary)
                Button("Resume") {}.buttonStyle(.designPlain)
                Button("Dismiss") {}.buttonStyle(.designQuiet)
                Button("Continue") {}.buttonStyle(.designPrimary).disabled(true)
            }

            HairlineDivider()

            VStack(spacing: 0) {
                SettingRow(title: "Engine") {
                    DesignDropdown(accessibilityName: "Engine", value: "Apple Intelligence") { Button("Open Source") {} }
                }
                SwitchRow(title: "Read the screen", isOn: $isOn)
                SwitchRow(title: "Read the clipboard", isOn: $isOff)
                SwitchRow(title: "Unavailable", isOn: $isOn).disabled(true)
            }

            HairlineDivider()
            swatches
        }
        .padding(DesignSpacing.edge)
        .frame(width: 360)
        .background(DesignColor.background)
    }

    private var swatches: some View {
        let colors: [(String, Color)] = [
            ("text", DesignColor.text), ("secondary", DesignColor.textSecondary), ("ghost", DesignColor.textGhost),
            ("accent", DesignColor.accent), ("resting", DesignColor.resting), ("attention", DesignColor.attention),
            ("off", DesignColor.controlOff)
        ]
        return HStack(spacing: 0) {
            ForEach(colors, id: \.0) { name, color in
                VStack(spacing: DesignSpacing.tight) {
                    Circle().fill(color).frame(width: 18, height: 18)
                    Text(name).font(.system(size: 9)).foregroundStyle(DesignColor.textSecondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

#Preview("Light") { DesignSystemGallery().environment(\.colorScheme, .light) }
#Preview("Dark") { DesignSystemGallery().environment(\.colorScheme, .dark) }
#endif
