import SwiftUI

/// File overview:
/// The apps that differ from everywhere else: whether Cotabby suggests there, and which keys it uses.
struct AppRulesTable: View {
    @ObservedObject var settings: SuggestionSettingsModel
    /// Only matters for what removing Ghostty leads to.
    let canReadScreen: Bool
    @Binding var recording: KeyRecordingTarget?

    @State private var removing: AppRule?

    var body: some View {
        let rules = settings.appRules
        VStack(alignment: .leading, spacing: 0) {
            if rules.isEmpty {
                Text(SettingsItem.disabledApps.row.help ?? "")
                    .font(DesignFont.body)
                    .foregroundStyle(DesignColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: SettingsRowMetrics.height)
            } else {
                header
                ForEach(rules) { rule in
                    AppRuleRow(settings: settings, rule: rule, recording: $recording) {
                        // A recorder still listening, for any app, would take the Return meant for the question.
                        recording = nil
                        removing = rule
                    }
                }
            }
            AddAppDropdown(settings: settings, recording: $recording)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(
            "Remove \(removing?.name ?? "this app") from the list?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { rule in
            Button("Remove", role: .destructive) { settings.removeAppRule(rule) }
            Button("Cancel", role: .cancel) {}
        } message: { rule in
            Text(KeysWording.removalNote(
                bundleIdentifier: rule.bundleIdentifier, suggestsInGhostty: settings.suggestInGhostty,
                canReadScreen: canReadScreen
            ))
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Text("Suggest").frame(width: AppRuleColumns.suggest, alignment: .leading)
            Text(settings.acceptanceGranularity == .phrase ? "Accept a phrase" : "Accept a word")
                .frame(width: AppRuleColumns.key, alignment: .leading)
            Text("Accept all of it").frame(width: AppRuleColumns.key, alignment: .leading)
            Color.clear.frame(width: AppRuleColumns.remove, height: 1)
        }
        .font(DesignFont.caption)
        .foregroundStyle(DesignColor.textSecondary)
        .frame(minHeight: SettingsRowMetrics.height)
        // Every control below says this itself.
        .accessibilityHidden(true)
    }
}

private enum AppRuleColumns {
    static let suggest: CGFloat = 80
    static let key: CGFloat = 118
    static let remove: CGFloat = 20
}

private struct AppRuleRow: View {
    @ObservedObject var settings: SuggestionSettingsModel
    let rule: AppRule
    @Binding var recording: KeyRecordingTarget?
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            HStack(spacing: 0) {
                name
                Spacer(minLength: DesignSpacing.small)
                UnnamedSwitch(
                    accessibilityName: "Suggest in \(rule.name)",
                    isOn: Binding(get: { !rule.isOff }, set: { settings.setSuggests($0, in: rule) })
                )
                .frame(width: AppRuleColumns.suggest, alignment: .leading)
                keyMenu(.accept).frame(width: AppRuleColumns.key, alignment: .leading)
                keyMenu(.acceptAll).frame(width: AppRuleColumns.key, alignment: .leading)
                RemoveButton(accessibilityName: "Remove \(rule.name)", action: remove)
                    .frame(width: AppRuleColumns.remove, alignment: .trailing)
            }
            .frame(minHeight: SettingsRowMetrics.height)
            // Below the row, because a message about a key that is taken does not fit in a column.
            if let slot = recordingSlot {
                HStack(spacing: DesignSpacing.medium) {
                    Text("\(slot.action.settingsItem.row.title) in \(rule.name)")
                        .font(DesignFont.caption)
                        .foregroundStyle(DesignColor.textSecondary)
                    KeyRecordingField(recorder: recorder(slot)) { stopRecording(slot) }
                        // A new identity per key, so switching keys starts a new recorder.
                        .id(slot)
                }
                .padding(.bottom, DesignSpacing.small)
            }
        }
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 1) {
            AppIdentity(bundleIdentifier: rule.bundleIdentifier, name: rule.name)
            if !rule.isOff, !settings.suggests(inApplication: rule.bundleIdentifier) {
                Text("Also turn on Suggest in Ghostty, below")
                    .font(DesignFont.caption)
                    .foregroundStyle(DesignColor.textSecondary)
            }
        }
    }

    // MARK: - Keys

    private func keyMenu(_ slot: AppKeySlot) -> some View {
        let choice = AppKeyChoice(slot == .accept ? rule.acceptKey : rule.acceptAllKey)
        let everywhere = choice == .same ? "Same as everywhere (\(inheritedLabel(slot)))" : "Same as everywhere"
        let title = slot.action.settingsItem.row.title
        return Menu {
            Button("Set a key…") {
                recording = KeyRecordingTarget(action: slot.action, bundleIdentifier: rule.bundleIdentifier)
            }
            Divider()
            // Toggles, because a menu draws a checkmark beside the one that is on.
            Toggle(everywhere, isOn: Binding(get: { choice == .same }, set: { _ in assign(nil, slot) }))
            Toggle("No key", isOn: Binding(get: { choice == .noKey }, set: { _ in assign(.unbound, slot) }))
        } label: {
            DesignKeycap(label: choice.label, isDimmed: choice == .same).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(choice == .same ? everywhere : title)
        .accessibilityLabel("\(title) in \(rule.name)")
        .accessibilityValue(choice == .same ? everywhere : choice == .noKey ? "No key" : choice.label)
    }

    /// The key an app gets when it has none of its own. For the whole suggestion that can be two presses.
    private func inheritedLabel(_ slot: AppKeySlot) -> String {
        slot == .accept
            ? settings.acceptanceKeyLabel
            : settings.inheritedFullAcceptanceDisplayLabel(forBundleIdentifier: rule.bundleIdentifier)
    }

    private func assign(_ binding: SuggestionShortcutBindingSettings?, _ slot: AppKeySlot) {
        stopRecording(slot)
        settings.setKey(binding, for: slot, in: rule)
    }

    // MARK: - Recording

    private var recordingSlot: AppKeySlot? {
        guard let recording, recording.bundleIdentifier == rule.bundleIdentifier else { return nil }
        return [.accept, .acceptAll].first { $0.action == recording.action }
    }

    /// Only ends this key's own recording, not one that has since replaced it.
    private func stopRecording(_ slot: AppKeySlot) {
        if recordingSlot == slot { recording = nil }
    }

    private func recorder(_ slot: AppKeySlot) -> KeyRecorderView {
        KeyRecorderView(
            onKeyRecorded: { keyCode, modifiers, label in
                let binding = SuggestionShortcutBindingSettings(keyCode: keyCode, modifiers: modifiers, label: label)
                assign(binding, slot)
            },
            onCancelled: { stopRecording(slot) },
            conflictChecker: { keyCode, modifiers in
                settings.conflictingPerAppShortcutName(
                    forBundleIdentifier: rule.bundleIdentifier, keyCode: keyCode, modifiers: modifiers,
                    excluding: slot.action
                )
                .map { KeysWording.rowName(forConflict: $0) }
            }
        )
    }
}
