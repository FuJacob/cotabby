import LaunchAtLogin
import SwiftUI

/// File overview:
/// "General" detail pane: the top-level on/off switches and the core behavior toggles a user
/// reaches for most. How suggestions look lives in the Appearance pane and the emoji feature in the
/// Emoji pane, which keeps this pane short and scannable. Each row carries a leading SF Symbol via
/// `SettingsRowLabel` so the list reads at a glance.
struct GeneralPaneView: View {
    @ObservedObject var suggestionSettings: SuggestionSettingsModel
    @ObservedObject var permissionManager: PermissionManager
    let onShowWelcome: () -> Void

    /// Gates the destructive reset behind an explicit confirmation so a stray click can't wipe a
    /// user's entire configuration.
    @State private var isShowingResetConfirmation = false

    var body: some View {
        SettingsPaneScaffold {
            Section("Status") {
                Toggle(isOn: suggestionSettings.binding(\.isGloballyEnabled) { $0.setGloballyEnabled($1) }) {
                    SettingsRowLabel(
                        title: "Enable Globally",
                        description: "Turn Cotabby off everywhere without quitting the app.",
                        systemImage: "power"
                    )
                }
                .settingsItem(.enableGlobally)

                // Backed by `SMAppService.mainApp` via the LaunchAtLogin package, which owns the
                // observable for the login-item status and refreshes the toggle if the user changes
                // it in System Settings while Cotabby is open.
                LaunchAtLogin.Toggle {
                    SettingsRowLabel(
                        title: "Open at Login",
                        description: "Start Cotabby automatically when you log in to your Mac.",
                        systemImage: "arrow.right.circle"
                    )
                }
                .settingsItem(.openAtLogin)
            }

            // What the model is allowed to read (Context) is a different question from what a
            // suggestion may contain (Suggestions), so they are separate sections. The acceptance
            // toggles sit with Writing, next to the other controls that shape inserted text.
            Section("Context") {
                Toggle(isOn: screenContextUnavailable ? .constant(false) : screenContextEnabledBinding) {
                    SettingsRowLabel(
                        title: "Use screen context",
                        description: screenContextDescription,
                        systemImage: "text.viewfinder"
                    )
                }
                .disabled(screenContextUnavailable)
                .settingsItem(.useScreenContext)

                Toggle(isOn: suggestionSettings.binding(\.isClipboardContextEnabled) { $0.setClipboardContextEnabled($1) }) {
                    SettingsRowLabel(
                        title: "Include Clipboard Context",
                        description: "Let suggestions reference whatever you most recently copied.",
                        systemImage: "doc.on.clipboard"
                    )
                }
                .settingsItem(.includeClipboardContext)

                Toggle(isOn: suggestionSettings.binding(\.isSurfaceContextEnabled) { $0.setSurfaceContextEnabled($1) }) {
                    SettingsRowLabel(
                        title: "Include App Context",
                        description: "Include the app and window name in suggestions. " +
                            "With an endpoint selected, this context is sent to that server.",
                        systemImage: "macwindow"
                    )
                }
                .settingsItem(.includeAppContext)
            }

            Section("Suggestions") {
                Toggle(isOn: suggestionSettings.binding(\.predictAheadWhileTyping) { $0.setPredictAheadWhileTyping($1) }) {
                    SettingsRowLabel(
                        title: "Predict Ahead While Typing",
                        description: "Keep on-device predictions ready as you type, then show matching suggestions " +
                            "when you pause. May use more power. Applies to Apple Intelligence and Open Source models.",
                        systemImage: "bolt.horizontal.circle"
                    )
                }
                .settingsItem(.predictAheadWhileTyping)

                Toggle(isOn: suggestionSettings.binding(\.suggestWithinWords) { $0.setSuggestWithinWords($1) }) {
                    SettingsRowLabel(
                        title: "Suggest while typing a word",
                        description: "Show new suggestions before you finish a word. Turn off to wait for a space " +
                            "or punctuation. Suggestions already on screen still follow your typing.",
                        systemImage: "text.cursor"
                    )
                }
                .settingsItem(.suggestWithinWords)

                Toggle(isOn: suggestionSettings.binding(\.showFollowingWords) { $0.setShowFollowingWords($1) }) {
                    SettingsRowLabel(
                        title: "Show following words",
                        description: "Preview the phrase after the current word. Turn off to see one word at a time; " +
                            "the next words stay ready as you finish typing or accept each word.",
                        systemImage: "text.word.spacing"
                    )
                }
                .settingsItem(.showFollowingWords)

                Toggle(isOn: suggestionSettings.binding(\.isMultiLineEnabled) { $0.setMultiLineEnabled($1) }) {
                    SettingsRowLabel(
                        title: "Allow Multi-line Suggestions",
                        description: "Allow continuations that span more than one line. Off keeps suggestions to a single line.",
                        systemImage: "text.alignleft"
                    )
                }
                .settingsItem(.allowMultiLine)

                Toggle(isOn: suggestionSettings.binding(\.isMacroExpansionEnabled) { $0.setMacroExpansionEnabled($1) }) {
                    SettingsRowLabel(
                        title: "Inline Macros",
                        description: "Type / then a macro: dates (today, tmrw, next-fri), math (5+5=), " +
                            "units (10km to mi), currency ($100 to eur), or random (dice, random(1,6)). " +
                            "Then press your accept-word shortcut to insert the result.",
                        systemImage: "slash.circle"
                    )
                }
                .settingsItem(.inlineMacros)
            }

            // Chip editor for token prefixes (default `@`) where Cotabby steps aside so host
            // popovers keep Tab. Suppresses its own title so the Section header carries it.
            Section("Pause After Triggers") {
                SuppressedTriggerPrefixesEditor(suggestionSettings: suggestionSettings, showsTitleHeader: false)
                    .padding(.vertical, 6)
                    .settingsItem(.suppressedTriggerPrefixes)
            }

            #if DEBUG
            Section("Development") {
                Toggle(isOn: suggestionSettings.binding(\.showDevelopmentDebugOverlays) { $0.setShowDevelopmentDebugOverlays($1) }) {
                    SettingsRowLabel(
                        title: "Show Development Debug Overlays",
                        description: "Show caret and field outlines, focus polling, and screen-context status. " +
                            "Changes apply immediately.",
                        systemImage: "ladybug"
                    )
                }
                .settingsItem(.developmentDebugOverlays)
            }
            #endif

            Section("Help") {
                LabeledContent {
                    Button("Open Welcome Guide") {
                        onShowWelcome()
                    }
                } label: {
                    SettingsRowLabel(
                        title: "Onboarding",
                        description: "Replay the first-run setup walkthrough.",
                        systemImage: "graduationcap"
                    )
                }
                .settingsItem(.onboarding)
            }

            Section("Reset") {
                LabeledContent {
                    Button("Reset All Settings…", role: .destructive) {
                        isShowingResetConfirmation = true
                    }
                } label: {
                    SettingsRowLabel(
                        title: "Reset All Settings",
                        description: "Restore every Cotabby setting to its original default. This does not change " +
                            "macOS permissions, your Open at Login choice, or your accepted-word count.",
                        systemImage: "arrow.counterclockwise"
                    )
                }
                .settingsItem(.resetAllSettings)
            }
        }
        .confirmationDialog(
            "Reset all settings to their defaults?",
            isPresented: $isShowingResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset All Settings", role: .destructive) {
                suggestionSettings.resetToDefaults()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every Cotabby setting returns to its original default. This can't be undone.")
        }
    }

    // MARK: - Bindings

    /// Keep the positive UI control compatible with the existing inverse stored preference.
    private var screenContextEnabledBinding: Binding<Bool> {
        Binding(
            get: { !suggestionSettings.isFastModeEnabled },
            set: { suggestionSettings.setFastModeEnabled(!$0) }
        )
    }

    /// Permission availability changes the displayed state without overwriting the user's choice.
    /// Granting Screen Recording restores that choice through the settings model.
    private var screenContextUnavailable: Bool {
        !permissionManager.screenRecordingGranted
    }

    private var screenContextDescription: String {
        if screenContextUnavailable {
            return "Unavailable while Screen Recording is off. Grant permission to help suggestions " +
                "understand surrounding text."
        }
        return "Help suggestions understand surrounding text using screenshots of the focused window."
    }

}
