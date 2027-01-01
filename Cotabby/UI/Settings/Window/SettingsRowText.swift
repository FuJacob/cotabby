import Foundation

/// File overview:
/// Where each setting lives in the redesigned window and the words used for it: the row's name, a short
/// note under it when the choice has a cost, and the longer explanation behind the "?".
///
/// Rows, search results and the "jump to this setting" links all read this one list, so their wording
/// cannot drift apart. The `switch` has no default on purpose: a new `SettingsItem` does not compile
/// until someone has decided which page it goes on.
struct SettingsRowText: Equatable {
    let page: SettingsPage
    let title: String
    /// Always visible, so only for something people should know before they flip the switch.
    var note: String?
    var help: String?
}

extension SettingsItem {
    // swiftlint:disable line_length
    var row: SettingsRowText {
        switch self {
        case .enableGlobally: return .init(page: .home, title: "Suggestions on", help: "Turns Cotabby off everywhere without quitting it.")
        case .openAtLogin: return .init(page: .home, title: "Open at login")
        case .showMenuBarIcon: return .init(page: .home, title: "Show in the menu bar")
        case .showWordCount: return .init(page: .home, title: "With the number of words you've accepted")
        case .wordCountPeriod: return .init(page: .home, title: "Count words accepted", help: "Today starts again from zero at midnight. All Time is every word you've ever accepted.")
        case .accessibility: return .init(page: .home, title: CotabbyPermissionKind.accessibility.title)
        case .screenRecording: return .init(page: .home, title: "Screen Recording", note: "Optional")
        case .onboarding: return .init(page: .home, title: "Welcome guide")
        case .resetAllSettings: return .init(page: .home, title: "Reset all settings", help: "Puts every setting back to its default and deletes saved endpoint keys. Your permissions, Open at login and word count stay.")
        #if DEBUG
        case .developmentDebugOverlays: return .init(page: .home, title: "Developer overlays")
        #endif
        case .contextLivePreview: return .init(page: .suggestions, title: "Try it with your settings")
        case .length: return .init(page: .suggestions, title: "Words at a time", help: "How much Cotabby aims to suggest. Shorter is quicker. Longer covers more of the thought but takes more time.")
        case .showFollowingWords: return .init(page: .suggestions, title: "Show the words that come next", help: "Turn this off to see one word at a time. The next words still wait behind it.")
        case .suggestWithinWords: return .init(page: .suggestions, title: "Suggest before a word is finished", help: "Turn this off to wait until you type a space or punctuation.")
        case .allowMultiLine: return .init(page: .suggestions, title: "Allow more than one line", help: "Lets a suggestion continue onto new lines. Off keeps it to one.")
        case .predictAheadWhileTyping: return .init(page: .suggestions, title: "Get suggestions ready while you type", note: "Faster, but uses more power", help: "Not used with an endpoint.")
        case .acceptPunctuation: return .init(page: .suggestions, title: "Take the punctuation too", help: "When you accept a word, the comma or period after it comes along.")
        case .addSpaceAfterAccept: return .init(page: .suggestions, title: "Add a space", help: "Adds a space after an accepted word, unless it already ends in a space or punctuation.")
        case .hideSuggestionsOnTypo: return .init(page: .suggestions, title: "Stay quiet after a misspelled word")
        case .offerTypoCorrections: return .init(page: .suggestions, title: "When a word looks misspelled", help: "Stay quiet hides suggestions after a misspelled word. Offer a fix shows the right spelling for you to accept. Fix it corrects the word when you press Space.")
        case .automaticallyFixTypos: return .init(page: .suggestions, title: "Fix misspelled words for me")
        case .spellingDictionaries: return .init(page: .suggestions, title: "Spelling dictionaries", help: "Turn on the languages you write in. With several on, Cotabby picks one based on the text around the word.")
        case .keptSpellings: return .init(page: .suggestions, title: "Words left alone", help: "Words you put back after Cotabby fixed them. Remove one to have it fixed again.")
        case .emojiPicker: return .init(page: .suggestions, title: "Emoji, like :smile")
        case .emojiSkinTone: return .init(page: .suggestions, title: "Skin tone")
        case .emojiPeopleStyle: return .init(page: .suggestions, title: "People")
        case .emojiHistory: return .init(page: .suggestions, title: "Recently used")
        case .inlineMacros: return .init(page: .suggestions, title: "Dates, math and units, like /tmrw or /5+5=", help: "Also currency, like /100usd->eur, and random picks, like /dice. Press your accept key to insert the result.")
        case .ghostTextColor: return .init(page: .look, title: "Color")
        case .ghostTextOpacity: return .init(page: .look, title: "Strength", help: "How faint a suggestion looks before you accept it.")
        case .ghostTextStyle: return .init(page: .look, title: "Bold and italic")
        case .matchHostTextSize: return .init(page: .look, title: "Same size as your text", help: "Turn this off to set the size yourself, with a smallest and largest limit.")
        case .ghostTextSize: return .init(page: .look, title: "Size")
        case .ghostTextSizeFloor: return .init(page: .look, title: "Never smaller than")
        case .ghostTextSizeCeiling: return .init(page: .look, title: "Never larger than")
        case .suggestionDisplay: return .init(page: .look, title: "Suggestions appear")
        case .showKeyHint: return .init(page: .look, title: "Show the key to press")
        case .showFieldIndicator: return .init(page: .look, title: "Mark the field when Cotabby is ready", help: "Shows a small icon at the edge of the text field.")
        case .streamWhileGenerating: return .init(page: .look, title: "Show words as they're written", help: "You can accept early, while the rest is still coming. Off waits for the whole suggestion.")
        case .fadeInSuggestions: return .init(page: .look, title: "Fade in", help: "Stays off if Reduce Motion is on in macOS.")
        case .useScreenContext: return .init(page: .context, title: "What's on your screen", help: "Reads the text in the window you are using, so suggestions fit what you are replying to. Needs Screen Recording.")
        case .includeClipboardContext: return .init(page: .context, title: "What you last copied", help: "Lets suggestions use whatever is on your clipboard.")
        case .includeAppContext: return .init(page: .context, title: "Where you're typing", note: "The app, window, website and field names")
        case .name: return .init(page: .context, title: "Name")
        case .languages: return .init(page: .context, title: "Languages", help: "Not every model knows every language.")
        case .customRules: return .init(page: .context, title: "Writing rules", help: "Short notes about how you write, like \"use British spelling\".")
        case .extendedContext: return .init(page: .context, title: "Reference notes", help: "Goes along with every suggestion, so shorter is faster.")
        case .typingHistory: return .init(page: .context, title: "Typing history", note: "Encrypted on this Mac. Never sent to an endpoint", help: "Finishes phrases you often type and shows the model how you write.")
        case .engine: return .init(page: .engine, title: "Engine", help: "Apple Intelligence is built into newer Macs. Open Source runs a model you download. Endpoint uses Ollama, LM Studio, OpenAI or another service.")
        case .appleIntelligenceAvailability: return .init(page: .engine, title: "Apple Intelligence status")
        case .appleLanguageFallback: return .init(page: .engine, title: "Another model for other languages", help: "Used when Apple Intelligence can't write a language. Turn this off to get no suggestions there. It shares the model you pick for Open Source.")
        case .appleLanguageFallbackModel: return .init(page: .engine, title: "Model for other languages")
        case .keepFallbackModelLoaded: return .init(page: .engine, title: "Keep it loaded", note: "Uses several GB of memory")
        case .selectedModel: return .init(page: .engine, title: "Model")
        case .modelStatus: return .init(page: .engine, title: "Model status")
        case .downloadModels: return .init(page: .engine, title: "Get more models")
        case .huggingFaceBrowser: return .init(page: .engine, title: "Search Hugging Face")
        case .modelsFolder: return .init(page: .engine, title: "Model folder")
        case .lmStudio: return .init(page: .engine, title: "Include models from LM Studio", help: "Adds the models you already have in LM Studio to the list.")
        case .endpointStatus: return .init(page: .engine, title: "Endpoint connection")
        case .endpointProvider: return .init(page: .engine, title: "Provider")
        case .endpointBaseURL: return .init(page: .engine, title: "Address")
        case .endpointAPIKey: return .init(page: .engine, title: "API key", help: "Only sent to this endpoint. Endpoints on your own Mac usually need none.")
        case .endpointModel: return .init(page: .engine, title: "Endpoint model")
        case .endpointAPIMode: return .init(page: .engine, title: "API format", help: "Chat works with almost every model. Text completions is for base models on your own server.")
        case .endpointExtraParameters: return .init(page: .engine, title: "Extra request parameters", help: "JSON added to every request, for switches Cotabby doesn't have, like turning off a model's thinking.")
        case .lowPowerModeAutoDisable: return .init(page: .engine, title: "Pause in Low Power Mode")
        case .powerBasedModelSwitching: return .init(page: .engine, title: "Use a different engine on battery", help: "For example, Apple Intelligence on battery and a larger model while charging.")
        case .batteryModel: return .init(page: .engine, title: "On battery")
        case .pluggedInModel: return .init(page: .engine, title: "Plugged in")
        case .performanceTracking: return .init(page: .engine, title: "Keep a record of response times", help: "Saves the time, model and duration of recent requests on this Mac.")
        case .resourceUsage: return .init(page: .engine, title: "Speed, memory and accepted suggestions")
        case .suggestionQualityStats: return .init(page: .engine, title: "Accepted suggestions")
        case .recentRequests: return .init(page: .engine, title: "Recent response times")
        case .acceptWord: return .init(page: .keys, title: "Accept")
        case .acceptanceMode: return .init(page: .keys, title: "Each press takes a", help: "Phrase takes everything up to the next sentence break.")
        case .acceptEntireSuggestion: return .init(page: .keys, title: "Accept all of it", help: "Inserts the whole suggestion at once. You can also set it to two quick presses of your accept key.")
        case .toggleTabby: return .init(page: .keys, title: "Turn Cotabby on or off")
        case .tabLeavesSingleLineFields: return .init(page: .keys, title: "Tab still moves between form fields", help: "In one-line fields like web forms, Tab goes to the next field instead of accepting.")
        case .disabledApps: return .init(page: .keys, title: "In specific apps", help: "Turn suggestions off in an app, or give it its own keys.")
        case .suggestInIntegratedTerminals: return .init(page: .keys, title: "Suggest in VS Code and Cursor terminals", help: "Off keeps suggestions out of your shell prompt. The editor and chat are not affected.")
        case .suggestInGhostty: return .init(page: .keys, title: "Suggest in Ghostty", note: "Experimental. Takes pictures of the terminal to find the cursor", help: "Needs Screen Recording. Only finishes the line you are typing, after a short pause.")
        case .checkForUpdates: return .init(page: .about, title: "Version")
        case .githubRepository: return .init(page: .about, title: "Source code")
        case .wiki: return .init(page: .about, title: "Contributor guide")
        case .support: return .init(page: .about, title: "Support Cotabby")
        case .acknowledgements: return .init(page: .about, title: "Open source licenses")
        case .uninstall: return .init(page: .about, title: "Remove Cotabby", note: "Move the app to the Trash, then delete this folder")
        }
    }
    // swiftlint:enable line_length

    /// Settings that share a row with another, or are reached through it. Search and links to these land
    /// on the row that is really there.
    fileprivate var sharedRow: SettingsItem {
        switch self {
        case .hideSuggestionsOnTypo, .automaticallyFixTypos: return .offerTypoCorrections
        case .huggingFaceBrowser: return .downloadModels
        case .suggestionQualityStats, .recentRequests: return .resourceUsage
        default: return self
        }
    }

    /// The row to show for this setting. A setting that only appears once another is on leads to that one.
    func visibleRow(_ visibility: SettingsRowVisibility) -> SettingsItem {
        let item = sharedRow
        return item.controller(visibility) ?? item
    }

    /// The engine this setting is about, nil when it does not matter which one is chosen.
    fileprivate var engine: SuggestionEngineKind? {
        switch self {
        case .appleIntelligenceAvailability, .appleLanguageFallback, .appleLanguageFallbackModel, .keepFallbackModelLoaded:
            return .appleIntelligence
        case .selectedModel, .modelStatus, .downloadModels, .modelsFolder, .lmStudio:
            return .llamaOpenSource
        case .endpointStatus, .endpointProvider, .endpointBaseURL, .endpointAPIKey, .endpointModel,
             .endpointAPIMode, .endpointExtraParameters:
            return .openAICompatible
        default:
            return nil
        }
    }

    /// Always a row that is on screen itself.
    private func controller(_ visibility: SettingsRowVisibility) -> SettingsItem? {
        if let engine, engine != visibility.engine { return .engine }
        switch self {
        case .showWordCount, .wordCountPeriod:
            // The count hides with the icon, and its period also hides with the count.
            let isCountOff = self == .wordCountPeriod && !visibility.showsWordCount
            return !visibility.showsMenuBarIcon ? .showMenuBarIcon : isCountOff ? .showWordCount : nil
        case .emojiSkinTone, .emojiPeopleStyle, .emojiHistory:
            return visibility.usesEmojiPicker ? nil : .emojiPicker
        case .keptSpellings:
            return visibility.hasKeptSpellings ? nil : .offerTypoCorrections
        case .ghostTextSize, .ghostTextSizeFloor, .ghostTextSizeCeiling:
            return visibility.matchesTextSize ? .matchHostTextSize : nil
        case .appleLanguageFallbackModel, .keepFallbackModelLoaded:
            return visibility.usesLanguageFallback ? nil : .appleLanguageFallback
        case .batteryModel, .pluggedInModel:
            return visibility.switchesOnBattery ? nil : .powerBasedModelSwitching
        default:
            return nil
        }
    }

    /// False for what has no row in this window, so search never offers something that is not there.
    var isOffered: Bool {
        switch self {
        case .customRules: return CustomRulesCatalog.isUserFacingEnabled
        // Only the old window has these. Here, support is a button in the sidebar.
        case .support, .wiki: return false
        default: return true
        }
    }
}

/// The choices that decide which rows are on screen, as plain values so the rule can be tested alone.
struct SettingsRowVisibility: Equatable {
    var engine: SuggestionEngineKind
    var showsMenuBarIcon = true
    var showsWordCount = true
    var usesEmojiPicker = true
    var hasKeptSpellings = false
    var matchesTextSize = false
    var usesLanguageFallback = false
    var switchesOnBattery = false
}

extension SettingsRowVisibility {
    init(_ settings: SuggestionSettingsModel) {
        self.init(
            engine: settings.selectedEngine,
            showsMenuBarIcon: settings.isMenuBarIconVisible,
            showsWordCount: settings.isMenuBarWordCountVisible,
            usesEmojiPicker: settings.isEmojiPickerEnabled,
            hasKeptSpellings: !settings.keptSpellings.isEmpty,
            matchesTextSize: settings.matchesHostTextSize,
            usesLanguageFallback: settings.isAppleLanguageFallbackEnabled,
            switchesOnBattery: settings.isPowerBasedModelSwitchingEnabled
        )
    }
}

// MARK: - Search

/// One searchable setting in the redesigned window. It matches the new wording, and the old name and
/// keywords too, so people who remember what a setting used to be called still find it.
private struct SettingsRowSearchEntry: SettingsSearchable {
    let item: SettingsItem

    var searchTitle: String { item.row.title }
    var searchKeywords: [String] { item.keywords + [item.title] }
    var searchGroupLabel: String { item.row.page.title }
    var searchSummary: String { [item.row.note, item.row.help, item.summary].compactMap { $0 }.joined(separator: " ") }
}

/// One line of the search results.
struct SettingsSearchResult: Identifiable, Equatable {
    /// The setting it names. Several can open the same row.
    let id: SettingsItem
    /// The row it opens.
    let item: SettingsItem
    let title: String
    let place: String

    init(match: SettingsItem, visibility: SettingsRowVisibility) {
        item = match.visibleRow(visibility)
        let page = item.row.page.title
        // The settings of another engine all open the choice of engine. "Engine" alone would not say what
        // that has to do with the search, so these are named as they will be once that engine is chosen.
        if let engine = match.sharedRow.engine, engine != visibility.engine {
            // Not simply the setting itself: some also wait for a switch, and naming those would send people
            // to a row that is still not there.
            var chosen = visibility
            chosen.engine = engine
            id = match.visibleRow(chosen)
            title = id.row.title
            place = "\(page), with \(engine.displayLabel)"
        } else {
            id = item
            title = item.row.title
            place = page
        }
    }
}

enum SettingsRowSearch {
    private static let entries = SettingsItem.allCases.filter(\.isOffered).map(SettingsRowSearchEntry.init)

    /// Best match first, each setting named once.
    static func results(for query: String, visibility: SettingsRowVisibility) -> [SettingsSearchResult] {
        var seen: Set<SettingsItem> = []
        return SettingsSearchRanker.rank(query, in: entries)
            .map { SettingsSearchResult(match: $0.item, visibility: visibility) }
            .filter { seen.insert($0.id).inserted }
    }
}
