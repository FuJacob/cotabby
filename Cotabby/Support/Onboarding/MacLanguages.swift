import Foundation

/// Turns the languages macOS is set to into the ones Cotabby is told the user writes in, so someone new
/// does not start with English alone.
enum MacLanguages {
    /// - Parameter preferred: identifiers such as "pt-BR", best first (`Locale.preferredLanguages`).
    /// - Returns: names from `LanguageCatalog`, never empty.
    static func responseLanguages(preferred: [String]) -> [String] {
        var names: [String] = []
        for identifier in preferred {
            if let name = catalogName(for: identifier), !names.contains(name) { names.append(name) }
        }
        guard !names.isEmpty else { return LanguageCatalog.defaultLanguages }
        var kept = Array(names.prefix(LanguageCatalog.maxLanguages))
        // Many people write English at work whatever their Mac is set to, so it is never the one cut.
        if names.contains(english), !kept.contains(english) { kept[kept.count - 1] = english }
        return kept
    }

    private static let english = "English"

    private static func catalogName(for identifier: String) -> String? {
        let language = Locale.Language(identifier: identifier)
        guard let code = language.languageCode?.identifier else { return nil }
        // The catalog tells Chinese apart by script. macOS fills in the usual one, so "zh-TW" is "Hant".
        let key = code == "zh" ? "zh-\(language.script?.identifier ?? "")" : code
        return LanguageCatalog.commonLanguages.first { $0.code == key }?.name
    }
}
