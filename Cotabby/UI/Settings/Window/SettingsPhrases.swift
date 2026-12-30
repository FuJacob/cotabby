import Foundation

/// File overview:
/// Current settings in a few words, for the sentences at the top of the pages. Kept together so Home and
/// the page a setting lives on describe it the same way.
extension SuggestionSettingsModel {
    /// "4–7 words"
    var lengthPhrase: String {
        guard isUsingCustomWordCountRange else {
            return selectedWordCountPreset.displayLabel.replacingOccurrences(of: "-", with: "–")
        }
        let range = SuggestionWordRange.clamped(low: customWordCountLowWords, high: customWordCountHighWords)
        guard range.lowWords != range.highWords else { return SpellingPhrases.wordCount(range.lowWords) }
        return "\(range.lowWords)–\(range.highWords) words"
    }

    /// "gray text", "blue popups", or "custom color text"
    var lookPhrase: String {
        let preset = GhostTextColorPreset.stored(hex: customSuggestionTextColorHex)
        let color = preset == .automatic ? "gray" : preset.name.lowercased()
        return "\(color) \(mirrorPreference == .alwaysMirror ? "popups" : "text")"
    }

    /// Where the selected engine sends text: nil while everything stays on this Mac.
    var textDestination: String? {
        guard selectedEngine == .openAICompatible,
              let configuration = try? openAICompatibleConfiguration,
              configuration.hostScope != .loopback else { return nil }
        return configuration.baseURL.host ?? "your endpoint"
    }

    /// Whether typing reaches an endpoint outside this Mac now. An address the user has not approved gets nothing.
    var sendsTextToEndpoint: Bool {
        textDestination != nil && (try? openAICompatibleApprovedConfiguration) != nil
    }

    /// What a suggestion is based on besides the text being typed, or nil when nothing else is read.
    func contextPhrase(canReadScreen: Bool) -> String? {
        let sources = [
            !isFastModeEnabled && canReadScreen ? "your screen" : nil,
            isClipboardContextEnabled ? "your clipboard" : nil
        ].compactMap { $0 }
        // On its own it is worth naming. Beside the others it would only make the sentence longer, and the
        // Context page lists everything.
        if sources.isEmpty { return isSurfaceContextEnabled ? "the app and window name" : nil }
        return sources.joined(separator: " and ")
    }
}

extension CotabbyStatusServices {
    /// Who writes the suggestions: "Apple Intelligence", or the name of the chosen model.
    var writerPhrase: String {
        switch suggestionSettings.selectedEngine {
        case .appleIntelligence:
            return suggestionSettings.selectedEngine.displayLabel
        case .llamaOpenSource:
            let model = runtimeModel.availableModels.first { $0.filename == runtimeModel.selectedModelFilename }
            return model?.displayName ?? "a model on this Mac"
        case .openAICompatible:
            let name = suggestionSettings.openAICompatibleModelName
            return name.isEmpty ? "your endpoint" : name
        }
    }
}
