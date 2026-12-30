import AppKit
import SwiftUI

/// File overview:
/// The keys that accept a suggestion or turn Cotabby on and off, the apps that differ from the rest, and
/// the terminals that have to be turned on.
struct KeysPage: View {
    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var permissions: PermissionManager

    @Environment(\.isSearchingSettings) private var isSearching
    @State private var recording: KeyRecordingTarget?

    /// - Parameter recording: a key to record from the start, which only tests need.
    init(services: SettingsServices, recording: KeyRecordingTarget? = nil) {
        settings = services.settings
        permissions = services.permissions
        _recording = State(initialValue: recording)
    }

    var body: some View {
        SettingsPageLayout(page: .keys, sentence: sentence) {
            KeysExample(
                granularity: settings.acceptanceGranularity, isHighlighted: settings.acceptanceBinding.isBound
            )
        } groups: {
            everywhereGroup
            SettingsGroup(title: SettingsItem.disabledApps.row.title) {
                AppRulesTable(settings: settings, canReadScreen: permissions.screenRecordingGranted, recording: $recording)
                    .settingsAnchor(.disabledApps)
            }
            terminalsGroup
        }
        // A recorder takes every key press, so one left listening would make the first letter of a search the
        // new accept key.
        .onChange(of: isSearching) { if isSearching { recording = nil } }
        // The search field can still have the keyboard from before. Without giving it up, clicking the field
        // again would change nothing, and the line above would not notice.
        .onChange(of: recording) { if recording != nil { NSApp.keyWindow?.makeFirstResponder(nil) } }
    }

    private var sentence: [SettingsSentencePart] {
        KeysWording.sentence(
            accept: settings.acceptanceBinding.isBound ? settings.acceptanceKeyLabel : nil,
            takes: settings.acceptanceGranularity,
            acceptAll: settings.hasFullAcceptanceShortcut ? settings.fullAcceptanceDisplayLabel : nil,
            isDoubleTap: settings.isDoubleTapFullAcceptanceActive
        )
    }

    // MARK: - Everywhere

    private var everywhereGroup: some View {
        SettingsGroup(title: "Everywhere", isFirst: true) {
            keyRow(
                .acceptWord,
                label: settings.acceptanceBinding.isBound ? settings.acceptanceKeyLabel : nil,
                clear: { settings.clearAcceptanceKey() },
                reset: settings.isAcceptanceShortcutDefault ? nil : { settings.resetAcceptanceKey() }
            )
            SettingsRow(item: .acceptanceMode, isNested: true) {
                DesignChoices(
                    accessibilityName: SettingsItem.acceptanceMode.row.title,
                    options: [.init(value: .word, title: "Word"), .init(value: .phrase, title: "Phrase")],
                    selection: settings.binding(\.acceptanceGranularity) { $0.setAcceptanceGranularity($1) }
                )
            }
            keyRow(
                .acceptEntireSuggestion,
                label: settings.hasFullAcceptanceShortcut ? settings.fullAcceptanceDisplayLabel : nil,
                note: settings.isDoubleTapFullAcceptanceActive ? "Two quick presses" : nil,
                clear: { settings.clearFullAcceptanceKey() },
                reset: settings.isFullAcceptanceShortcutDefault ? nil : { settings.resetFullAcceptanceKey() }
            )
            // This one starts without a key, so removing it is also its reset.
            keyRow(
                .toggleTabby,
                label: settings.globalToggleBinding.isBound ? settings.globalToggleKeyLabel : nil,
                clear: { settings.clearGlobalToggleKey() }
            )
            SettingsSwitchRow(
                item: .tabLeavesSingleLineFields,
                note: KeysWording.formFieldsNote(
                    // The default accept key is Tab on its own, the only key this setting is about.
                    acceptIsTab: settings.isAcceptanceShortcutDefault,
                    isDoubleTap: settings.isDoubleTapFullAcceptanceActive
                ),
                isOn: settings.binding(\.tabLeavesSingleLineFields) { $0.setTabLeavesSingleLineFields($1) }
            )
        }
    }

    private func keyRow(
        _ action: ShortcutAction, label: String?, note: String? = nil,
        clear: @escaping () -> Void, reset: (() -> Void)? = nil
    ) -> some View {
        let target = KeyRecordingTarget(action: action)
        let isRecording = recording == target
        return SettingsRow(item: action.settingsItem, note: isRecording ? "Esc cancels" : note) {
            KeyShortcutControl(
                name: action.settingsItem.row.title,
                label: label,
                isRecording: isRecording,
                recorder: recorder(for: target),
                start: { recording = target },
                cancel: { stopRecording(target) },
                clear: clear,
                reset: reset
            )
        }
    }

    // MARK: - Recording

    /// Only ends the recording it is called for, not one that has since replaced it.
    private func stopRecording(_ target: KeyRecordingTarget) {
        if recording == target { recording = nil }
    }

    private func recorder(for target: KeyRecordingTarget) -> KeyRecorderView {
        let isAcceptAll = target.action == .acceptEntireSuggestion
        return KeyRecorderView(
            onKeyRecorded: { keyCode, modifiers, label in
                store(keyCode: keyCode, modifiers: modifiers, label: label, for: target.action)
                stopRecording(target)
            },
            onCancelled: { stopRecording(target) },
            conflictChecker: { keyCode, modifiers in
                settings.conflictingShortcutName(keyCode: keyCode, modifiers: modifiers, excluding: target.action)
                    .map { KeysWording.rowName(forConflict: $0) }
            },
            // Accepting everything may also be two quick presses of the accept key.
            doubleTapKey: isAcceptAll ? settings.doubleTapRecordingKey : nil,
            onDoubleTapRecorded: isAcceptAll ? {
                settings.setDoubleTapFullAcceptance()
                stopRecording(target)
            } : nil
        )
    }

    private func store(keyCode: CGKeyCode, modifiers: ShortcutModifierMask, label: String, for action: ShortcutAction) {
        switch action {
        case .acceptWord: settings.setAcceptanceKey(keyCode: keyCode, modifiers: modifiers, label: label)
        case .acceptEntireSuggestion: settings.setFullAcceptanceKey(keyCode: keyCode, modifiers: modifiers, label: label)
        case .toggleTabby: settings.setGlobalToggleKey(keyCode: keyCode, modifiers: modifiers, label: label)
        }
    }

    // MARK: - Terminals

    private var terminalsGroup: some View {
        SettingsGroup(title: "Terminals") {
            SettingsSwitchRow(
                item: .suggestInIntegratedTerminals,
                isOn: settings.binding(\.suggestInIntegratedTerminals) { $0.setSuggestInIntegratedTerminals($1) }
            )
            SettingsSwitchRow(
                item: .suggestInGhostty,
                note: KeysWording.ghosttyNote(
                    isOn: settings.suggestInGhostty, canReadScreen: permissions.screenRecordingGranted
                ),
                isOn: settings.binding(\.suggestInGhostty) { $0.setSuggestInGhostty($1) }
            )
        }
    }
}

/// A suggestion with the part one press takes marked.
private struct KeysExample: View {
    let granularity: AcceptanceGranularity
    /// False without an accept key, when no press takes anything.
    let isHighlighted: Bool

    var body: some View {
        let example = KeysWording.example(granularity)
        HStack(spacing: DesignSpacing.tight) {
            Text("I'll")
            Text(example.taken)
                .fontWeight(.regular)
                .foregroundStyle(isHighlighted ? DesignColor.text : DesignColor.suggestion)
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(
                    isHighlighted ? DesignColor.selection : .clear,
                    in: RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
                )
            Text(example.rest).fontWeight(.regular).foregroundStyle(DesignColor.suggestion)
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example: I'll \(example.taken) \(example.rest)")
        .accessibilityValue(isHighlighted ? "One press takes \(example.taken)" : "")
    }
}
