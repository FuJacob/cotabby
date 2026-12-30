import SwiftUI

/// File overview:
/// What Cotabby suggests, what an accepted word brings along, how it treats a misspelled word, and the
/// things that can be typed to insert something else. The groups live in `Suggestions/`; this file is
/// their order and the example at the top.
struct SuggestionsPage: View {
    private let services: SettingsServices

    @ObservedObject private var settings: SuggestionSettingsModel
    /// The rest is only read to say truthfully what happens to text typed into the try-it field.
    @ObservedObject private var typingHistory: TypingHistoryStore
    @ObservedObject private var permissions: PermissionManager
    @ObservedObject private var lowPowerMode: LowPowerModeMonitor

    init(services: SettingsServices) {
        self.services = services
        settings = services.settings
        typingHistory = services.typingHistoryStore
        permissions = services.permissions
        lowPowerMode = services.status.lowPowerModeMonitor
    }

    var body: some View {
        SettingsPageLayout(page: .suggestions, sentence: SuggestionsSentence.parts(for: settings)) {
            SettingsExample(
                typed: SuggestionsExample.typed, suggestion: SuggestionsExample.suggestion(for: settings), lineLimit: nil
            )
        } groups: {
            SettingsGroup(title: SettingsItem.contextLivePreview.row.title, isFirst: true) {
                TryItField(acceptKey: settings.tryItAcceptKey, note: TryItPrivacyNote.text(
                    engine: settings.selectedEngine, isFollowing: services.status.isFollowingTyping,
                    isRecorded: typingHistory.recordsTryItField, isLogged: CotabbyDebugOptions.isEnabled
                ))
                .settingsAnchor(.contextLivePreview)
            }
            SuggestionContentGroup(settings: settings)
            AfterAcceptGroup(settings: settings)
            SpellingGroup(settings: settings)
            TypeToInsertGroup(settings: settings, clearEmojiHistory: services.clearEmojiHistory)
        }
    }
}
