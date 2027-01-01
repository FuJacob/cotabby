import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// App-specific settings for shortcut overrides, exclusions, and integrated terminals.
struct AppsPaneView: View {
    @ObservedObject var suggestionSettings: SuggestionSettingsModel

    /// Snapshotted at view-appear time. We deliberately don't subscribe to NSWorkspace launch
    /// notifications: the panel is not a live process inspector, and re-rendering as random apps
    /// open and close would make the chips flicker while the user is mid-task.
    @State private var runningAppSuggestions: [RunningAppSuggestion] = []
    /// A single target prevents multiple key recorders from running at once.
    @State private var recordingTarget: RecordingTarget?

    var body: some View {
        SettingsPaneScaffold {
            Section("Per-App Shortcuts") {
                Text("Give a specific app its own accept key, disable an accept action there, or "
                    + "keep inheriting the global shortcut from the Shortcuts pane.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if suggestionSettings.perAppShortcutOverrides.isEmpty {
                    Text("No per-app shortcuts. Cotabby uses the global accept key everywhere.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(suggestionSettings.perAppShortcutOverrides) { override in
                        perAppOverrideRow(override)
                    }
                }

                Button("Add App…") {
                    presentPerAppOverridePicker()
                }
            }

            Section("Disabled Apps") {
                Text("Cotabby won't autocomplete in these apps. Add an app you can't disable from the "
                    + "menu bar, like a launcher that closes the moment it loses focus.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .settingsItem(.disabledApps)

                if suggestionSettings.disabledAppRules.isEmpty {
                    Text("No apps are disabled. Cotabby is active in every supported field.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(suggestionSettings.disabledAppRules) { rule in
                        disabledAppRuleRow(rule)
                    }
                }

                Button("Add App…") {
                    presentDisabledAppPicker()
                }
            }

            Section("Integrated Terminals") {
                Toggle(isOn: suggestionSettings.binding(\.suggestInIntegratedTerminals) { $0.setSuggestInIntegratedTerminals($1) }) {
                    SettingsRowLabel(
                        title: "Suggest in Integrated Terminals",
                        description: "Show ghost text in VS Code and Cursor integrated terminals. "
                            + "Off by default so suggestions stay out of shell prompts; the editor "
                            + "and chat in the same window keep suggesting either way.",
                        systemImage: "terminal"
                    )
                }
                .settingsItem(.suggestInIntegratedTerminals)
            }

            Section("Ghostty") {
                Toggle(isOn: suggestionSettings.binding(\.suggestInGhostty) { $0.setSuggestInGhostty($1) }) {
                    SettingsRowLabel(
                        title: "Suggest in Ghostty (Experimental)",
                        description: "Uses Screen Recording to find the cursor, and only completes the "
                            + "line you're typing. Suggestions appear after a short pause. If you use a "
                            + "Ghostty theme, set cursor-color in its config file.",
                        systemImage: "terminal.fill"
                    )
                }
                .settingsItem(.suggestInGhostty)
            }

            if !filteredRunningAppSuggestions.isEmpty {
                Section("Suggestions") {
                    Text("Currently running apps you can disable with one click.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(filteredRunningAppSuggestions) { suggestion in
                            runningAppSuggestionRow(suggestion)
                        }
                    }
                }
            }
        }
        .onAppear {
            runningAppSuggestions = RunningAppSuggestion.collect()
        }
    }

    /// Hide suggestions that are already in the disabled list so the row never shows a
    /// no-op chip. Recomputed on every redraw because `disabledAppRules` is observed.
    private var filteredRunningAppSuggestions: [RunningAppSuggestion] {
        let disabled = Set(suggestionSettings.disabledAppRules.map(\.bundleIdentifier))
        return runningAppSuggestions.filter { !disabled.contains($0.bundleIdentifier) }
    }

    @ViewBuilder
    private func runningAppSuggestionRow(_ suggestion: RunningAppSuggestion) -> some View {
        Button {
            suggestionSettings.disableApplication(
                bundleIdentifier: suggestion.bundleIdentifier,
                displayName: suggestion.displayName
            )
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: suggestion.icon)
                    .resizable()
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)

                Text(suggestion.displayName)

                Spacer(minLength: 0)

                Image(systemName: "plus.circle")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func perAppOverrideRow(_ override: PerAppShortcutOverride) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            appIdentityRow(bundleIdentifier: override.bundleIdentifier, displayName: override.displayName) {
                removeAppButton {
                    suggestionSettings.removePerAppOverride(bundleIdentifier: override.bundleIdentifier)
                }
                .accessibilityLabel("Remove per-app shortcuts for \(override.displayName)")
                .help("Remove this app's overrides. Cotabby will use the global accept keys here.")
            }

            perAppBindingRow(
                override: override,
                action: .acceptWord,
                title: "Accept Word",
                inheritsHelp: "Uses the global shortcut (\(suggestionSettings.acceptanceKeyLabel)). "
                    + "Click Change to set a custom key for \(override.displayName)."
            )
            perAppBindingRow(
                override: override,
                action: .acceptEntireSuggestion,
                title: "Accept Entire Suggestion",
                inheritsHelp: "Uses the global shortcut ("
                    + "\(suggestionSettings.inheritedFullAcceptanceDisplayLabel(forBundleIdentifier: override.bundleIdentifier))). "
                    + "Click Change to set a custom key for \(override.displayName)."
            )
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func perAppBindingRow(
        override: PerAppShortcutOverride,
        action: PerAppShortcutAction,
        title: String,
        inheritsHelp: String
    ) -> some View {
        let inherits = (action == .acceptWord && override.acceptance == nil)
            || (action == .acceptEntireSuggestion && override.fullAcceptance == nil)
        let recordingBinding = recordingBinding(forBundleIdentifier: override.bundleIdentifier, action: action)
        let binding = perAppBinding(override: override, action: action)

        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.callout)
                .frame(width: 180, alignment: .leading)

            if inherits {
                Text("Uses global (\(inheritedLabel(override: override, action: action, binding: binding)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(inheritsHelp)

                if recordingBinding.wrappedValue {
                    KeyRecorderView(
                        onKeyRecorded: { keyCode, modifiers, recordedLabel in
                            applyPerAppBinding(
                                override: override,
                                action: action,
                                keyCode: keyCode,
                                modifiers: modifiers,
                                label: recordedLabel
                            )
                            recordingTarget = nil
                        },
                        onCancelled: { recordingTarget = nil },
                        conflictChecker: perAppConflictChecker(
                            bundleIdentifier: override.bundleIdentifier,
                            action: action
                        )
                    )
                } else {
                    Button("Change") {
                        recordingTarget = RecordingTarget(
                            bundleIdentifier: override.bundleIdentifier,
                            action: action
                        )
                    }

                    Button("Disable") {
                        disablePerAppBinding(override: override, action: action)
                    }
                    .help("No key will perform \(title.lowercased()) in \(override.displayName).")
                }
            } else {
                KeybindRow(
                    label: binding.label,
                    isBound: binding.isBound,
                    isRecording: recordingBinding,
                    onRecord: { keyCode, modifiers, recordedLabel in
                        applyPerAppBinding(
                            override: override,
                            action: action,
                            keyCode: keyCode,
                            modifiers: modifiers,
                            label: recordedLabel
                        )
                    },
                    onReset: { clearPerAppBinding(override: override, action: action) },
                    resetLabel: "Use Global",
                    shouldShowReset: true,
                    onClear: { disablePerAppBinding(override: override, action: action) },
                    clearLabel: "Disable",
                    clearHelp: "No key will perform \(title.lowercased()) in \(override.displayName).",
                    conflictChecker: perAppConflictChecker(
                        bundleIdentifier: override.bundleIdentifier,
                        action: action
                    )
                )
            }
        }
    }

    /// The inherited shortcut as this app sees it; for full acceptance that may be a double tap.
    private func inheritedLabel(
        override: PerAppShortcutOverride,
        action: PerAppShortcutAction,
        binding: ShortcutResolver.ResolvedBinding
    ) -> String {
        guard action == .acceptEntireSuggestion else { return binding.label }
        return suggestionSettings.inheritedFullAcceptanceDisplayLabel(forBundleIdentifier: override.bundleIdentifier)
    }

    private func recordingBinding(
        forBundleIdentifier bundleIdentifier: String,
        action: PerAppShortcutAction
    ) -> Binding<Bool> {
        Binding(
            get: {
                recordingTarget == RecordingTarget(bundleIdentifier: bundleIdentifier, action: action)
            },
            set: { isRecording in
                if isRecording {
                    recordingTarget = RecordingTarget(bundleIdentifier: bundleIdentifier, action: action)
                } else if recordingTarget == RecordingTarget(bundleIdentifier: bundleIdentifier, action: action) {
                    recordingTarget = nil
                }
            }
        )
    }

    private func perAppBinding(
        override: PerAppShortcutOverride,
        action: PerAppShortcutAction
    ) -> ShortcutResolver.ResolvedBinding {
        switch action {
        case .acceptWord:
            return suggestionSettings.resolvedAcceptBinding(
                forBundleIdentifier: override.bundleIdentifier
            )
        case .acceptEntireSuggestion:
            return suggestionSettings.resolvedFullAcceptBinding(
                forBundleIdentifier: override.bundleIdentifier
            )
        }
    }

    private func applyPerAppBinding(
        override: PerAppShortcutOverride,
        action: PerAppShortcutAction,
        keyCode: CGKeyCode,
        modifiers: ShortcutModifierMask,
        label: String
    ) {
        switch action {
        case .acceptWord:
            suggestionSettings.setPerAppAcceptKey(
                bundleIdentifier: override.bundleIdentifier,
                displayName: override.displayName,
                keyCode: keyCode,
                modifiers: modifiers,
                label: label
            )
        case .acceptEntireSuggestion:
            suggestionSettings.setPerAppFullAcceptKey(
                bundleIdentifier: override.bundleIdentifier,
                displayName: override.displayName,
                keyCode: keyCode,
                modifiers: modifiers,
                label: label
            )
        }
    }

    private func clearPerAppBinding(
        override: PerAppShortcutOverride,
        action: PerAppShortcutAction
    ) {
        switch action {
        case .acceptWord:
            suggestionSettings.clearPerAppAcceptKey(bundleIdentifier: override.bundleIdentifier)
        case .acceptEntireSuggestion:
            suggestionSettings.clearPerAppFullAcceptKey(bundleIdentifier: override.bundleIdentifier)
        }
    }

    private func disablePerAppBinding(
        override: PerAppShortcutOverride,
        action: PerAppShortcutAction
    ) {
        let unbound = SuggestionShortcutBindingSettings.unbound
        applyPerAppBinding(
            override: override,
            action: action,
            keyCode: unbound.keyCode,
            modifiers: unbound.modifiers,
            label: unbound.label
        )
    }

    private func perAppConflictChecker(
        bundleIdentifier: String,
        action: PerAppShortcutAction
    ) -> (CGKeyCode, ShortcutModifierMask) -> String? {
        { keyCode, modifiers in
            suggestionSettings.conflictingPerAppShortcutName(
                forBundleIdentifier: bundleIdentifier,
                keyCode: keyCode,
                modifiers: modifiers,
                excluding: action.shortcutAction
            )
        }
    }

    private func presentPerAppOverridePicker() {
        let chosen = chooseApplications(
            prompt: "Add",
            message: "Choose apps that should get their own accept shortcut."
        )
        for metadata in chosen {
            suggestionSettings.addPerAppShortcutApp(
                bundleIdentifier: metadata.bundleIdentifier,
                displayName: metadata.displayName
            )
        }
    }

    /// Runs an open panel over /Applications and returns the chosen apps that carry a bundle
    /// identifier. An open panel names any installed app whether or not it is running, which the
    /// running-app suggestions cannot.
    private func chooseApplications(prompt: String, message: String) -> [ApplicationBundleMetadata] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = prompt
        panel.message = message

        guard panel.runModal() == .OK else { return [] }
        return panel.urls.compactMap { ApplicationBundleMetadata(appURL: $0) }
    }

    /// Bundle IDs are durable; app paths are not. Resolve the current app URL at render time so
    /// Settings naturally picks up app updates, moves, or reinstalls without persisting UI cache.
    private func icon(forBundleIdentifier bundleIdentifier: String) -> NSImage {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return NSWorkspace.shared.icon(for: .applicationBundle)
        }
        return NSWorkspace.shared.icon(forFile: appURL.path)
    }

    private func disabledAppRuleRow(_ rule: DisabledApplicationRule) -> some View {
        appIdentityRow(bundleIdentifier: rule.bundleIdentifier, displayName: rule.displayName) {
            removeAppButton {
                suggestionSettings.removeDisabledApplication(bundleIdentifier: rule.bundleIdentifier)
            }
        }
    }

    /// The icon, name and bundle identifier every listed app leads with, then the row's own remove
    /// button, so a tracked app reads the same in each section.
    private func appIdentityRow<RemoveButton: View>(
        bundleIdentifier: String,
        displayName: String,
        @ViewBuilder removeButton: () -> RemoveButton
    ) -> some View {
        HStack(spacing: 12) {
            Image(nsImage: icon(forBundleIdentifier: bundleIdentifier))
                .resizable()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                Text(bundleIdentifier)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)

            removeButton()
        }
    }

    private func removeAppButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
    }

    /// Lets the user disable Cotabby in an app they can't reach from the menu bar. The menu-bar
    /// "Suggest in <app>" switch only targets the frontmost app, so a launcher like Raycast or
    /// Spotlight (which dismisses itself the instant the menu bar is clicked) can never be turned
    /// off that way.
    private func presentDisabledAppPicker() {
        let chosen = chooseApplications(
            prompt: "Disable",
            message: "Choose apps where Cotabby should not autocomplete."
        )
        for metadata in chosen {
            suggestionSettings.disableApplication(
                bundleIdentifier: metadata.bundleIdentifier,
                displayName: metadata.displayName
            )
        }
    }
}

/// Identifies the only per-app key recorder allowed to be active.
private struct RecordingTarget: Equatable {
    let bundleIdentifier: String
    let action: PerAppShortcutAction
}

private enum PerAppShortcutAction: Equatable {
    case acceptWord
    case acceptEntireSuggestion

    var shortcutAction: ShortcutAction {
        switch self {
        case .acceptWord: return .acceptWord
        case .acceptEntireSuggestion: return .acceptEntireSuggestion
        }
    }
}

/// One disable-able app surfaced from the running-process list. Captures the icon up front so the
/// row doesn't have to hit NSWorkspace again on every redraw.
private struct RunningAppSuggestion: Identifiable {
    let bundleIdentifier: String
    let displayName: String
    let icon: NSImage

    var id: String { bundleIdentifier }

    /// Snapshot the user-launched apps (`activationPolicy == .regular`) excluding Cotabby itself,
    /// sorted alphabetically and capped at 8 so the section stays glanceable.
    static func collect() -> [RunningAppSuggestion] {
        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        let candidates = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .filter { $0.bundleIdentifier != ownBundleIdentifier }

        var seen = Set<String>()
        let suggestions: [RunningAppSuggestion] = candidates.compactMap { app in
            guard let bundleIdentifier = app.bundleIdentifier, !bundleIdentifier.isEmpty else {
                return nil
            }
            guard seen.insert(bundleIdentifier).inserted else { return nil }
            let displayName = app.localizedName ?? bundleIdentifier
            let icon = app.icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
            return RunningAppSuggestion(
                bundleIdentifier: bundleIdentifier,
                displayName: displayName,
                icon: icon
            )
        }
        return suggestions
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            .prefix(8)
            .map { $0 }
    }
}
