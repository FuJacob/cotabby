#if DEBUG
import SwiftUI

/// File overview:
/// Every design-system component on one page, to look at while changing one. It has two readers: the
/// Xcode previews below, and `DesignSystemTests`, which can write it to a PNG. Debug only, so
/// none of it ships.
struct DesignSystemGallery: View {
    @State private var isOn = true
    @State private var isOff = false
    @State private var choice = 0
    @State private var strength = 60.0
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.edge) {
            Text("Cotabby").font(DesignFont.pageTitle).foregroundStyle(DesignColor.text)

            VStack(spacing: DesignSpacing.small) {
                StatusBox(message: "Ready")
                StatusBox(message: "Paused for Low Power Mode") {
                    Button("Settings") {}.buttonStyle(.designPlain)
                }
                StatusBox(message: "Can't reach endpoint") {
                    Button("Retry") {}.buttonStyle(.designPrimary)
                }
            }

            HairlineDivider()

            HStack(spacing: 14) {
                Button("Retry") {}.buttonStyle(.designPrimary)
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
            settingControls
            HairlineDivider()
            swatches
        }
        .padding(DesignSpacing.edge)
        .frame(width: 360)
        .background(DesignColor.background)
    }

    private var settingControls: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.small) {
            DesignChoices(
                accessibilityName: "Each press takes a",
                options: [.init(value: 0, title: "Word"), .init(value: 1, title: "Phrase")], selection: $choice
            )
            DesignSlider(accessibilityName: "Strength", value: $strength, range: 20...100) { "\(Int($0))%" }
            HStack(spacing: DesignSpacing.small) {
                DesignKeycap(label: "Tab")
                DesignKeycap(label: "⌘→", isDimmed: true)
                DesignHelpTip(text: "How faint a suggestion looks.")
                Spacer(minLength: 0)
                DesignTextField(accessibilityName: "Name", text: $name, prompt: "Your name", width: 140)
            }
        }
    }

    private var swatches: some View {
        let colors: [(String, Color)] = [
            ("text", DesignColor.text), ("secondary", DesignColor.textSecondary), ("surface", DesignColor.surface),
            ("attention", DesignColor.attention), ("off", DesignColor.controlOff)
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
