import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The "Icon & Menu Bar" section of the Appearance pane: the app icon, the menu bar glyph, the word
/// count shown beside it, and whether the status item is shown at all.
///
/// Presentation only. Choices are written through `SuggestionSettingsModel`; importing and removing a
/// custom picture goes through `AppIconController`, which also applies the icon to the running app.
/// It is a separate view so the Appearance pane stays readable and the tile pickers, which need a few
/// helpers of their own, live next to the rows that use them.
struct IconAndMenuBarSection: View {
    @ObservedObject var suggestionSettings: SuggestionSettingsModel
    @ObservedObject var appIconController: AppIconController

    @State private var importError: String?

    /// Five glyph tiles per row keeps the grid inside the form's value column at the window's
    /// minimum width.
    private let glyphColumns = Array(repeating: GridItem(.fixed(34), spacing: 8), count: 5)

    var body: some View {
        Section("Icon & Menu Bar") {
            LabeledContent {
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 10) {
                        ForEach(AppIconChoice.allCases) { choice in
                            appIconTile(for: choice)
                        }
                    }
                    HStack(spacing: 8) {
                        if appIconController.customIcon != nil {
                            Button("Remove Custom") { appIconController.removeCustomIcon() }
                        }
                        Button(appIconController.customIcon == nil ? "Choose Image…" : "Replace Image…") {
                            chooseCustomIcon()
                        }
                    }
                    .controlSize(.small)
                    if let importError {
                        Text(importError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            } label: {
                SettingsRowLabel(
                    title: "App Icon",
                    description: "The icon Cotabby shows in the Dock and app switcher while it runs. " +
                        "Choose a bundled style or your own square image.",
                    systemImage: "app.badge"
                )
            }
            .settingsItem(.appIcon)

            LabeledContent {
                LazyVGrid(columns: glyphColumns, alignment: .trailing, spacing: 8) {
                    ForEach(MenuBarGlyph.allCases) { glyph in
                        glyphTile(for: glyph)
                    }
                }
                .fixedSize()
            } label: {
                SettingsRowLabel(
                    title: "Menu Bar Icon",
                    description: "The symbol Cotabby shows in the menu bar. Every style follows light and dark menu bars.",
                    systemImage: "menubar.arrow.up.rectangle"
                )
            }
            .disabled(!suggestionSettings.isMenuBarIconVisible)
            .settingsItem(.menuBarIcon)

            Picker(selection: wordCountDisplayBinding) {
                ForEach(MenuBarWordCountDisplay.allCases) { display in
                    Text(display.displayLabel).tag(display)
                }
            } label: {
                SettingsRowLabel(
                    title: "Word Count in Menu Bar",
                    description: "Show how many suggested words you've accepted next to the menu bar icon: " +
                        "today, this week, or all time.",
                    systemImage: "number"
                )
            }
            .pickerStyle(.menu)
            .disabled(!suggestionSettings.isMenuBarIconVisible)
            .settingsItem(.showWordCount)

            Toggle(isOn: suggestionSettings.binding(\.isMenuBarIconVisible) { $0.setMenuBarIconVisible($1) }) {
                SettingsRowLabel(
                    title: "Show Cotabby in Menu Bar",
                    description: "Keep Cotabby's icon in the menu bar. If hidden, open Cotabby again to show Settings.",
                    systemImage: "menubar.rectangle"
                )
            }
            .settingsItem(.showMenuBarIcon)
        }
    }

    private var wordCountDisplayBinding: Binding<MenuBarWordCountDisplay> {
        Binding(
            get: { suggestionSettings.menuBarWordCountDisplay },
            set: { suggestionSettings.setMenuBarWordCountDisplay($0) }
        )
    }

    // MARK: - App icon tiles

    @ViewBuilder
    private func appIconTile(for choice: AppIconChoice) -> some View {
        let isSelected = suggestionSettings.appIconChoice == choice
        let image = appIconThumbnail(for: choice)

        Button {
            if choice == .custom, appIconController.customIcon == nil {
                // Nothing to show yet: picking Custom is the same as asking for an image.
                chooseCustomIcon()
            } else {
                suggestionSettings.setAppIconChoice(choice)
            }
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3]))
                            .foregroundStyle(.secondary)
                            .overlay(Image(systemName: "plus").foregroundStyle(.secondary))
                            .padding(3)
                    }
                }
                .frame(width: 40, height: 40)
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: isSelected ? 2 : 0)
                )

                Text(choice.displayLabel)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(choice.displayLabel) app icon")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Default previews the bundle's own icon, read from disk so it stays right even while another
    /// choice has replaced `NSApp.applicationIconImage`.
    private func appIconThumbnail(for choice: AppIconChoice) -> NSImage? {
        if choice == .standard {
            return NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        }
        return appIconController.image(for: choice)
    }

    private func chooseCustomIcon() {
        let panel = NSOpenPanel()
        panel.title = "Choose an App Icon"
        panel.message = "Choose a square image. PNG with a transparent background looks best."
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try appIconController.importCustomIcon(from: url)
            importError = nil
        } catch {
            importError = "That file couldn't be used as an icon."
        }
    }

    // MARK: - Menu bar glyph tiles

    @ViewBuilder
    private func glyphTile(for glyph: MenuBarGlyph) -> some View {
        let isSelected = suggestionSettings.menuBarGlyph == glyph

        Button {
            suggestionSettings.setMenuBarGlyph(glyph)
        } label: {
            Image(glyph.assetName)
                .renderingMode(.template)
                .frame(width: 18, height: 18)
                .frame(width: 34, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(glyph.displayLabel)
        .accessibilityLabel(glyph.displayLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
