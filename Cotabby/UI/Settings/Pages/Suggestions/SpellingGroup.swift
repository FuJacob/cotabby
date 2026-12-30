import SwiftUI

/// What happens after a misspelled word, the dictionaries used, and the words the user took back.
///
/// The dictionaries stay visible whatever the choice is: they also finish words when the model has
/// nothing usable.
struct SpellingGroup: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        SettingsGroup(title: "Spelling") {
            SettingsRow(item: .offerTypoCorrections, note: choiceNote) {
                DesignChoices(
                    accessibilityName: SettingsItem.offerTypoCorrections.row.title,
                    options: MisspellingChoice.allCases.map { .init(value: $0, title: $0.title) },
                    selection: settings.binding(\.misspellingChoice) { $0.setMisspellingChoice($1) }
                )
            }
            if settings.misspellingChoice == .fix {
                // Only Space fixes a word, so one with a comma or a question mark after it is offered instead, or
                // left as it is.
                SettingsSwitchRow(
                    item: .offerTypoCorrections, title: "Offer a fix when punctuation follows",
                    note: "Not after a period, which could be part of a web address", isNested: true,
                    isOn: settings.binding(\.offerTypoCorrections) { $0.setOfferTypoCorrections($1) }
                )
            }
            SettingsExpandableRow(
                item: .spellingDictionaries, summary: SpellingPhrases.dictionaries(settings.enabledSpellingDictionaryCodes)
            ) {
                SpellingDictionaryChecklist(settings: settings)
            }
            if !settings.keptSpellings.isEmpty {
                SettingsExpandableRow(
                    item: .keptSpellings, summary: SpellingPhrases.wordCount(settings.keptSpellings.count)
                ) {
                    KeptSpellingRows(settings: settings)
                }
            }
        }
    }

    /// The only choice that changes text by itself, so how to take it back is said up front.
    private var choiceNote: String? {
        settings.misspellingChoice == .fix ? "Press Delete right away to get your word back" : nil
    }
}

enum SpellingPhrases {
    /// "English, German", or a count once the names no longer fit beside the row.
    static func dictionaries(_ codes: [String]) -> String {
        let chosen = SpellingDictionaryLanguage.allCases.filter { codes.contains($0.rawValue) }
        switch chosen.count {
        case 0: return "None"
        case 1...3: return chosen.map(\.displayName).joined(separator: ", ")
        default: return "\(chosen.count) languages"
        }
    }

    static func wordCount(_ count: Int) -> String { count == 1 ? "1 word" : "\(count) words" }
}
