import SwiftUI

/// File overview:
/// What Cotabby suggests, what an accepted word brings along, how it treats a misspelled word, and the
/// things that can be typed to insert something else. The groups live in `Suggestions/`; this file is
/// their order, the example at the top and the sheets behind the buttons.
struct SuggestionsPage: View {
    private let services: SettingsServices

    @ObservedObject private var settings: SuggestionSettingsModel
    /// Only read to say truthfully whether the try-it field is being recorded.
    @ObservedObject private var typingHistory: TypingHistoryStore
    @State private var openSheet: SuggestionsSheet?

    init(services: SettingsServices) {
        self.services = services
        settings = services.settings
        typingHistory = services.typingHistoryStore
    }

    var body: some View {
        SettingsPageLayout(page: .suggestions, sentence: SuggestionsSentence.parts(for: settings)) {
            SettingsExample(typed: SuggestionsExample.typed, suggestion: SuggestionsExample.suggestion(for: settings))
        } groups: {
            SettingsGroup(title: SettingsItem.contextLivePreview.row.title, isFirst: true) {
                TryItField(note: TryItPrivacyNote.text(
                    engine: settings.selectedEngine, isRecorded: typingHistory.recordsTryItField
                ))
                .settingsAnchor(.contextLivePreview)
            }
            SuggestionContentGroup(settings: settings)
            AfterAcceptGroup(settings: settings)
            SpellingGroup(settings: settings) { openSheet = $0 }
            TypeToInsertGroup(settings: settings, clearEmojiHistory: services.clearEmojiHistory) { openSheet = $0 }
        }
        .sheet(item: $openSheet) { sheet in
            switch sheet {
            case .dictionaries: SpellingDictionariesSheet(settings: settings)
            case .keptSpellings: KeptSpellingsSheet(settings: settings)
            case .typedCommands: TypedCommandsSheet(acceptKey: settings.emojiPickerAcceptKeyLabel)
            }
        }
    }
}

/// The screens behind this page's buttons. The page owns which one is open, so a sheet stays up even
/// when the row that opened it goes away, as "Words left alone" does with its last word.
enum SuggestionsSheet: String, Identifiable {
    case dictionaries
    case keptSpellings
    case typedCommands

    var id: String { rawValue }
}
