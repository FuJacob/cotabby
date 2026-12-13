import Foundation

/// A bundled SymSpell frequency dictionary that Cotabby can use for ranked typo correction.
///
/// The raw value is the ISO 639-1 language code persisted in `UserDefaults`. Keeping the durable
/// representation as a standard language code makes future migrations straightforward and avoids
/// coupling stored preferences to display labels or resource filenames.
nonisolated enum SpellingDictionaryLanguage: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case english = "en"
    case german = "de"
    case spanish = "es"
    case french = "fr"
    case hebrew = "he"
    case italian = "it"
    case russian = "ru"
    case turkish = "tr"
    case macedonian = "mk"
    case ukrainian = "uk"

    var id: String { rawValue }

    /// English name used in logs, documentation, and accessibility descriptions.
    var displayName: String {
        switch self {
        case .english: return "English"
        case .german: return "German"
        case .spanish: return "Spanish"
        case .french: return "French"
        case .hebrew: return "Hebrew"
        case .italian: return "Italian"
        case .russian: return "Russian"
        case .turkish: return "Turkish"
        case .macedonian: return "Macedonian"
        case .ukrainian: return "Ukrainian"
        }
    }

    /// Native-script label shown in Settings so speakers can identify their language quickly. Hebrew
    /// starts with an invisible left-to-right mark, as `LanguageOption.nativeLabel` explains.
    var settingsLabel: String {
        switch self {
        case .english: return "English"
        case .german: return "Deutsch (German)"
        case .spanish: return "Español (Spanish)"
        case .french: return "Français (French)"
        case .hebrew: return "\u{200E}עברית (Hebrew)"
        case .italian: return "Italiano (Italian)"
        case .russian: return "Русский (Russian)"
        case .turkish: return "Türkçe (Turkish)"
        case .macedonian: return "Македонски (Macedonian)"
        case .ukrainian: return "Українська (Ukrainian)"
        }
    }

    /// Resource basename from the upstream SymSpell frequency-dictionary folder.
    var resourceName: String {
        switch self {
        case .english: return "frequency_dictionary_en_82_765"
        case .german: return "de-100k"
        // Upstream ships the Spanish list as "es-100l" (letter "l", not the "k" every other language
        // uses); the bundled file is named es-100l.txt to match, so this divergence is intentional.
        case .spanish: return "es-100l"
        case .french: return "fr-100k"
        case .hebrew: return "he-100k"
        case .italian: return "it-100k"
        case .russian: return "ru-100k"
        // Not from SymSpell (it publishes no Turkish, Macedonian, or Ukrainian list): built from
        // corpus frequencies filtered through Hunspell, as documented in SpellingDictionaries/NOTICE.md.
        case .turkish: return "tr-100k"
        case .macedonian: return "mk-100k"
        case .ukrainian: return "uk-100k"
        }
    }

    /// Ukrainian writes the apostrophe inside words (м'ясо, п'ять) and people type it three ways:
    /// ASCII ', typographic ’, and the modifier letter ʼ that the Ukrainian standard prefers. The
    /// bundled list stores only the ASCII form, so lookups fold the typed variant to it and the
    /// correction gets the user's variant back. Word completion likewise offers apostrophe words
    /// (typing "прем" can finish "прем'єр"). Other languages keep their exact existing lookups.
    var foldsApostrophes: Bool {
        self == .ukrainian
    }

    /// Locale for case conversion. Turkish pairs dotted and dotless i differently from every
    /// other bundled language (I ↔ ı, İ ↔ i), so locale-free `lowercased()` would turn a
    /// capitalized Turkish word into one the dictionary does not contain.
    var caseLocale: Locale {
        Locale(identifier: rawValue)
    }
}

/// Pure catalog rules for the spelling-dictionary setting.
///
/// This is intentionally separate from `LanguageCatalog`: response languages steer model output,
/// while spelling dictionaries decide which deterministic correction indexes may be queried. A
/// multilingual writer may reasonably enable several response languages but keep autocorrection
/// limited to one conservative dictionary.
nonisolated enum SpellingDictionaryCatalog {
    static let defaultEnabledCodes = [SpellingDictionaryLanguage.english.rawValue]

    /// Drops unknown and duplicate codes, then returns the result in stable catalog order.
    ///
    /// Stable ordering keeps persisted values, snapshots, tests, and Settings rendering
    /// deterministic even when callers build the input from a `Set`.
    static func normalize(_ codes: [String]) -> [String] {
        let requested = Set(codes.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        return SpellingDictionaryLanguage.allCases
            .filter { requested.contains($0.rawValue) }
            .map(\.rawValue)
    }

    /// Maps a keyboard input source's primary language (a BCP 47 tag such as "uk", "en-US", or
    /// "ru") to a bundled dictionary, or nil when none is bundled for it.
    static func language(forInputSourceLanguage tag: String?) -> SpellingDictionaryLanguage? {
        guard let base = tag?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first else { return nil }
        return SpellingDictionaryLanguage(rawValue: base.lowercased())
    }

    static func languages(for codes: [String]) -> [SpellingDictionaryLanguage] {
        normalize(codes).compactMap(SpellingDictionaryLanguage.init(rawValue:))
    }
}
