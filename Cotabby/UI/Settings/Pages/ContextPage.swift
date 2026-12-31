import SwiftUI

/// File overview:
/// What Cotabby may read besides the text being typed, and what the user tells it about themselves. The
/// sentence at the top always says what goes into a suggestion and where it goes, for the engine in use.
struct ContextPage: View {
    private let services: SettingsServices
    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var permissions: PermissionManager
    @ObservedObject private var history: TypingHistoryStore

    @State private var allowButtonFrame = CGRect.zero

    init(services: SettingsServices) {
        self.services = services
        settings = services.settings
        permissions = services.permissions
        history = services.typingHistoryStore
    }

    var body: some View {
        let sources = ContextSources(
            settings: settings, history: history, canReadScreen: permissions.screenRecordingGranted
        )
        SettingsPageLayout(page: .context, sentence: sources.sentence(ContextDestination(services: services))) {
            SettingsExample(typed: "Hi Maya, I'll", suggestion: sources.exampleSuggestion)
        } groups: {
            readingGroup
            aboutYouGroup
            TypingHistoryGroup(store: history)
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
                item: .includeAppContext, note: appNameNote,
                isOn: settings.binding(\.isSurfaceContextEnabled) { $0.setSurfaceContextEnabled($1) }
            )
        }
    }

    /// Its prompt always names the app, so with this engine "off" does not mean "nothing".
    private var appNameNote: String? {
        guard settings.selectedEngine == .appleIntelligence, !settings.isSurfaceContextEnabled else { return nil }
        return "Apple Intelligence still gets the app's name"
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
            languages
            // Hidden while Cotabby's models cannot follow rules; see the catalog.
            if CustomRulesCatalog.isUserFacingEnabled { WritingRulesRow(settings: settings) }
            ReferenceNotesRow(settings: settings, destination: ContextDestination(services: services))
        }
    }

    private var languages: some View {
        ContextTagRow(
            item: .languages,
            tags: settings.responseLanguages,
            limit: LanguageCatalog.maxLanguages,
            // With none left, the model would not know what to write in.
            canRemove: settings.responseLanguages.count > 1,
            ideas: LanguageCatalog.commonLanguages.map { ContextTagIdea(value: $0.name, label: $0.nativeLabel) },
            prompt: "Add a language",
            add: settings.addLanguage,
            remove: settings.removeLanguage
        )
    }
}

/// Reached only while `CustomRulesCatalog.isUserFacingEnabled`.
struct WritingRulesRow: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        ContextTagRow(
            item: .customRules,
            tags: settings.customRules,
            limit: CustomRulesCatalog.maxRules,
            ideas: CustomRulesCatalog.suggestedPalette.map { ContextTagIdea(value: $0, label: $0) },
            prompt: "Add a rule",
            add: settings.addRule,
            remove: settings.removeRule
        )
    }
}
