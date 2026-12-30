import SwiftUI

/// File overview:
/// What Cotabby may read besides the text being typed, and what the user tells it about themselves. The
/// sentence at the top always says where that text goes, for the engine in use.
struct ContextPage: View {
    private enum Sheet: String, Identifiable {
        case languages, rules, notes, history

        var id: String { rawValue }
    }

    private let services: SettingsServices
    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var permissions: PermissionManager
    @ObservedObject private var history: TypingHistoryStore

    @State private var sheet: Sheet?
    @State private var allowButtonFrame = CGRect.zero

    init(services: SettingsServices) {
        self.services = services
        settings = services.settings
        permissions = services.permissions
        history = services.typingHistoryStore
    }

    var body: some View {
        let sources = ContextSources(
            settings: settings, canReadScreen: permissions.screenRecordingGranted, history: history.preferences
        )
        SettingsPageLayout(page: .context, sentence: sources.sentence(destination: settings.textDestination)) {
            SettingsExample(typed: "Hi Maya, I'll", suggestion: sources.exampleSuggestion)
        } groups: {
            readingGroup
            aboutYouGroup
            historyGroup
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .languages: LanguagesSheet(settings: settings)
            case .rules: WritingRulesSheet(settings: settings)
            case .notes: ReferenceNotesSheet(settings: settings)
            case .history: TypingHistorySheet(store: history)
            }
        }
    }

    // MARK: - Reading

    private var readingGroup: some View {
        SettingsGroup(title: "Cotabby can read", isFirst: true) {
            screenRow
            SettingsSwitchRow(
                item: .includeClipboardContext,
                isOn: settings.binding(\.isClipboardContextEnabled) { $0.setClipboardContextEnabled($1) }
            )
            SettingsSwitchRow(
                item: .includeAppContext,
                isOn: settings.binding(\.isSurfaceContextEnabled) { $0.setSurfaceContextEnabled($1) }
            )
        }
    }

    /// Without Screen Recording the switch shows off, but the saved choice is left alone and comes back
    /// once macOS allows it.
    @ViewBuilder
    private var screenRow: some View {
        if permissions.screenRecordingGranted {
            // The setting is stored as "fast mode", which is the opposite.
            SettingsSwitchRow(
                item: .useScreenContext,
                isOn: Binding(get: { !settings.isFastModeEnabled }, set: { settings.setFastModeEnabled(!$0) })
            )
        } else {
            SettingsRow(item: .useScreenContext, note: "Needs Screen Recording") {
                HStack(spacing: DesignSpacing.medium) {
                    Button("Allow") {
                        services.permissionGuidanceController.requestAccess(
                            for: .screenRecording,
                            sourceFrameInScreen: allowButtonFrame.isEmpty ? nil : allowButtonFrame
                        )
                    }
                    .buttonStyle(.designPlain)
                    .background(ScreenFrameReader(frameInScreen: $allowButtonFrame))
                    .accessibilityLabel("Allow Screen Recording")
                    UnnamedSwitch(accessibilityName: SettingsItem.useScreenContext.row.title, isOn: .constant(false))
                        .disabled(true)
                }
            }
        }
    }

    // MARK: - About you

    private var aboutYouGroup: some View {
        SettingsGroup(title: "About you") {
            SettingsRow(item: .name) {
                DesignTextField(
                    accessibilityName: "Name", text: settings.binding(\.userName) { $0.setUserName($1) },
                    prompt: "Optional"
                )
            }
            SettingsRow(item: .languages) { languages }
            if CustomRulesCatalog.isUserFacingEnabled {
                SettingsRow(item: .customRules) {
                    openButton(settings.customRules.isEmpty ? "Add…" : "Edit…", .rules, "Edit writing rules")
                }
            }
            SettingsRow(item: .extendedContext) {
                openButton(settings.extendedContext.isEmpty ? "Add…" : "Edit…", .notes, "Edit reference notes")
            }
        }
    }

    private var languages: some View {
        // Three fit beside the name; the rest are in the sheet.
        let shown = settings.responseLanguages.prefix(3)
        let hidden = settings.responseLanguages.count - shown.count
        return HStack(spacing: 6) {
            ForEach(shown, id: \.self) { language in Text(language).contextValueChip() }
            if hidden > 0 { Text("+\(hidden)").foregroundStyle(DesignColor.textSecondary) }
            openButton(
                settings.responseLanguages.count < LanguageCatalog.maxLanguages ? "Add…" : "Edit…",
                .languages, "Edit languages"
            )
            .padding(.leading, 6)
        }
    }

    // MARK: - Typing history

    private var historyGroup: some View {
        let summary = TypingHistoryWording.summary(status: history.status, preferences: history.preferences)
        return SettingsGroup(title: "What you've typed before") {
            SettingsRow(item: .typingHistory, note: "Encrypted on this Mac. Never sent to an endpoint") {
                HStack(spacing: DesignSpacing.medium) {
                    Text(summary.text)
                        .foregroundStyle(summary.needsAttention ? DesignColor.attentionText : DesignColor.textSecondary)
                    openButton("Open…", .history, "Open typing history")
                }
            }
        }
    }

    private func openButton(_ title: String, _ sheet: Sheet, _ accessibilityLabel: String) -> some View {
        Button(title) { self.sheet = sheet }
            .buttonStyle(.designQuiet)
            .accessibilityLabel(accessibilityLabel)
    }
}
