import Foundation

/// File overview:
/// A searchable index of individual settings that powers Settings search (the sidebar field and
/// the Home hero search). Each item knows its display title, the pane (`SettingsCategory`) that
/// hosts it, an SF Symbol, a one-line summary, and extra keywords so a query like "dark", "tab",
/// or "startup" lands on the right row. Relevance ordering comes from the pure
/// `SettingsSearchRanker`; this file only declares the catalog.
///
/// This is a navigational map, not the rendering source: panes still own their own rows and labels.
/// Keeping the index here means search coverage is reviewed in one place and a new setting is one
/// case away from being findable. Panes mark the matching row with `.settingsItem(_:)` so search
/// can scroll to and highlight it on arrival.
enum SettingsItem: String, CaseIterable, Identifiable {
    // General
    case enableGlobally
    case useScreenContext
    case openAtLogin
    case includeClipboardContext
    case includeAppContext
    case allowMultiLine
    case suggestWithinWords
    case predictAheadWhileTyping
    case showFollowingWords
    case suppressedTriggerPrefixes
    case inlineMacros
    case onboarding
    case resetAllSettings
    #if DEBUG
    case developmentDebugOverlays
    #endif
    // Appearance
    case suggestionDisplay
    case streamWhileGenerating
    case fadeInSuggestions
    case showFieldIndicator
    case showWordCount
    case showMenuBarIcon
    case showKeyHint
    case ghostTextColor
    case ghostTextStyle
    case ghostTextOpacity
    case matchHostTextSize
    case ghostTextSize
    case ghostTextSizeFloor
    case ghostTextSizeCeiling
    // Emoji
    case emojiPicker
    case emojiSkinTone
    case emojiPeopleStyle
    case emojiHistory
    // Writing
    case length
    case acceptPunctuation
    case addSpaceAfterAccept
    case name
    case languages
    case customRules
    case hideSuggestionsOnTypo
    case offerTypoCorrections
    case spellingDictionaries
    case automaticallyFixTypos
    case keptSpellings
    // Context
    case extendedContext
    case typingHistory
    case contextLivePreview
    // Engine & Model
    case engine
    case appleIntelligenceAvailability
    case appleLanguageFallback
    case keepFallbackModelLoaded
    case appleLanguageFallbackModel
    case modelStatus
    case selectedModel
    case lowPowerModeAutoDisable
    case powerBasedModelSwitching
    case batteryModel
    case pluggedInModel
    case downloadModels
    case huggingFaceBrowser
    case modelsFolder
    case lmStudio
    case endpointProvider
    case endpointBaseURL
    case endpointAPIMode
    case endpointExtraParameters
    case endpointAPIKey
    case endpointStatus
    case endpointModel
    // Shortcuts
    case acceptanceMode
    case acceptWord
    case acceptEntireSuggestion
    case tabLeavesSingleLineFields
    case toggleTabby
    // Apps
    case disabledApps
    case suggestInIntegratedTerminals
    case suggestInGhostty
    // Permissions
    case accessibility
    case screenRecording
    // Performance
    case performanceTracking
    case suggestionQualityStats
    case resourceUsage
    case recentRequests
    // About
    case checkForUpdates
    case support
    case githubRepository
    case wiki
    case acknowledgements
    case uninstall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .enableGlobally: return "Enable Globally"
        case .useScreenContext: return "Use screen context"
        case .openAtLogin: return "Open at Login"
        case .includeClipboardContext: return "Include Clipboard Context"
        case .includeAppContext: return "Include App Context"
        case .allowMultiLine: return "Allow Multi-line Suggestions"
        case .predictAheadWhileTyping: return "Predict Ahead While Typing"
        case .suggestWithinWords: return "Suggest while typing a word"
        case .showFollowingWords: return "Show following words"
        case .suppressedTriggerPrefixes: return "Pause After Triggers"
        case .acceptPunctuation: return "Accept Punctuation With Word"
        case .addSpaceAfterAccept: return "Add Space After Accepting"
        case .inlineMacros: return "Inline Macros"
        case .onboarding: return "Onboarding"
        case .resetAllSettings: return "Reset All Settings"
        #if DEBUG
        case .developmentDebugOverlays: return "Show Development Debug Overlays"
        #endif
        case .suggestionDisplay: return "Suggestion Display"
        case .streamWhileGenerating: return "Stream Suggestions While Generating"
        case .fadeInSuggestions: return "Fade In Suggestions"
        case .showFieldIndicator: return "Show Field Indicator"
        case .showWordCount: return "Show Word Count in Menu Bar"
        case .showMenuBarIcon: return "Show Cotabby in Menu Bar"
        case .showKeyHint: return "Show Accept-Key Hint"
        case .ghostTextColor: return "Ghost Text Color"
        case .ghostTextStyle: return "Ghost Text Style"
        case .ghostTextOpacity: return "Ghost Text Opacity"
        case .matchHostTextSize: return "Match Original Text Size"
        case .ghostTextSize: return "Ghost Text Size"
        case .ghostTextSizeFloor: return "Smallest Ghost Text"
        case .ghostTextSizeCeiling: return "Largest Ghost Text"
        case .emojiPicker: return "Inline Emoji Picker"
        case .emojiSkinTone: return "Skin Tone"
        case .emojiPeopleStyle: return "People Emoji Style"
        case .emojiHistory: return "Emoji History"
        case .length: return "Length"
        case .name: return "Name"
        case .languages: return "Languages"
        case .customRules: return "Custom Rules"
        case .hideSuggestionsOnTypo: return "Hide Suggestions on Typo"
        case .offerTypoCorrections: return "Offer Corrections on Typo"
        case .spellingDictionaries: return "Spelling Dictionaries"
        case .automaticallyFixTypos: return "Automatically Fix Typos"
        case .keptSpellings: return "Words Left Alone"
        case .extendedContext: return "Extended Context"
        case .typingHistory: return "Typing History"
        case .contextLivePreview: return "Live Preview"
        case .engine: return "Engine"
        case .appleIntelligenceAvailability: return "Apple Intelligence Availability"
        case .appleLanguageFallback: return "Fall Back to Open Source Model"
        case .keepFallbackModelLoaded: return "Keep Fallback Model Loaded"
        case .appleLanguageFallbackModel: return "Fallback Model"
        case .modelStatus: return "Model Status"
        case .selectedModel: return "Selected Model"
        case .lowPowerModeAutoDisable: return "Pause in Low Power Mode"
        case .powerBasedModelSwitching: return "Switch Based on Power Source"
        case .batteryModel: return "On Battery"
        case .pluggedInModel: return "Plugged In"
        case .downloadModels: return "Download Models"
        case .huggingFaceBrowser: return "Hugging Face Model Browser"
        case .modelsFolder: return "Models Folder"
        case .lmStudio: return "LM Studio Models"
        case .endpointProvider: return "Endpoint Provider"
        case .endpointBaseURL: return "Endpoint Address"
        case .endpointAPIMode: return "Endpoint API Format"
        case .endpointExtraParameters: return "Extra Request Parameters"
        case .endpointAPIKey: return "Endpoint API Key"
        case .endpointStatus: return "Endpoint Status"
        case .endpointModel: return "Endpoint Model"
        case .acceptanceMode: return "Acceptance Mode"
        case .acceptWord: return "Accept Word"
        case .acceptEntireSuggestion: return "Accept Entire Suggestion"
        case .tabLeavesSingleLineFields: return "Tab Moves to Next Field"
        case .toggleTabby: return "Toggle Cotabby"
        case .disabledApps: return "Disabled Apps"
        case .suggestInIntegratedTerminals: return "Suggest in Integrated Terminals"
        case .suggestInGhostty: return "Suggest in Ghostty (Experimental)"
        case .accessibility: return CotabbyPermissionKind.accessibility.title
        case .screenRecording: return "Screen Recording"
        case .performanceTracking: return "Enable Performance Tracking"
        case .suggestionQualityStats: return "Suggestion Quality"
        case .resourceUsage: return "Live Resource Usage"
        case .recentRequests: return "Recent Requests"
        case .checkForUpdates: return "Check for Updates"
        case .support: return "Contribute to Cotabby"
        case .githubRepository: return "GitHub Repository"
        case .wiki: return "Contributor Guide"
        case .acknowledgements: return "Acknowledgements"
        case .uninstall: return "Uninstall"
        }
    }

    /// How many lines a search result may use for the title.
    ///
    /// The Accessibility row is named after the list macOS keeps the grant in, and the user has to find
    /// that exact name in System Settings. From macOS 27 it is too long for the narrow sidebar, so it
    /// wraps instead of being cut off.
    var titleLineLimit: Int {
        self == .accessibility ? 2 : 1
    }

    var systemImage: String {
        switch self {
        case .enableGlobally: return "power"
        case .useScreenContext: return "text.viewfinder"
        case .openAtLogin: return "arrow.right.circle"
        case .includeClipboardContext: return "doc.on.clipboard"
        case .includeAppContext: return "macwindow"
        case .allowMultiLine: return "text.alignleft"
        case .predictAheadWhileTyping: return "bolt.horizontal.circle"
        case .suggestWithinWords: return "text.cursor"
        case .showFollowingWords: return "text.word.spacing"
        case .suppressedTriggerPrefixes: return "at.circle"
        case .acceptPunctuation: return "textformat.abc"
        case .addSpaceAfterAccept: return "space"
        case .inlineMacros: return "slash.circle"
        case .onboarding: return "graduationcap"
        case .resetAllSettings: return "arrow.counterclockwise"
        #if DEBUG
        case .developmentDebugOverlays: return "ladybug"
        #endif
        case .suggestionDisplay: return "text.cursor"
        case .streamWhileGenerating: return "text.append"
        case .fadeInSuggestions: return "sparkles"
        case .showFieldIndicator: return "dot.viewfinder"
        case .showWordCount: return "number"
        case .showMenuBarIcon: return "menubar.rectangle"
        case .showKeyHint: return "keyboard"
        case .ghostTextColor: return "paintpalette"
        case .ghostTextStyle: return "bold.italic.underline"
        case .ghostTextOpacity: return "circle.lefthalf.filled"
        case .matchHostTextSize: return "equal.square"
        case .ghostTextSize: return "textformat.size"
        case .ghostTextSizeFloor: return "arrow.down.to.line"
        case .ghostTextSizeCeiling: return "arrow.up.to.line"
        case .emojiPicker: return "face.smiling"
        case .emojiSkinTone: return "hand.raised.fingers.spread"
        case .emojiPeopleStyle: return "person.2"
        case .emojiHistory: return "clock.arrow.circlepath"
        case .length: return "ruler"
        case .name: return "person"
        case .languages: return "globe"
        case .customRules: return "list.bullet.rectangle"
        case .hideSuggestionsOnTypo: return "eye.slash"
        case .offerTypoCorrections: return "checkmark.bubble"
        case .spellingDictionaries: return "character.book.closed"
        case .automaticallyFixTypos: return "checkmark.circle"
        case .keptSpellings: return "arrow.uturn.backward.circle"
        case .extendedContext: return "doc.text"
        case .typingHistory: return "clock.arrow.circlepath"
        case .contextLivePreview: return "text.cursor"
        case .engine: return "cpu"
        case .appleIntelligenceAvailability: return "apple.logo"
        case .appleLanguageFallback: return "arrow.triangle.branch"
        case .keepFallbackModelLoaded: return "memorychip"
        case .appleLanguageFallbackModel: return "shippingbox"
        case .modelStatus: return "info.circle"
        case .selectedModel: return "shippingbox"
        case .lowPowerModeAutoDisable: return "bolt.slash.circle"
        case .powerBasedModelSwitching: return "battery.100.bolt"
        case .batteryModel: return "battery.25"
        case .pluggedInModel: return "powerplug"
        case .downloadModels: return "arrow.down.circle"
        case .huggingFaceBrowser: return "magnifyingglass"
        case .modelsFolder: return "folder"
        case .lmStudio: return "square.stack.3d.up"
        case .endpointProvider: return "square.grid.2x2"
        case .endpointBaseURL: return "network"
        case .endpointAPIMode: return "arrow.left.arrow.right"
        case .endpointExtraParameters: return "curlybraces"
        case .endpointAPIKey: return "key"
        case .endpointStatus: return "info.circle"
        case .endpointModel: return "shippingbox"
        case .acceptanceMode: return "textformat.abc"
        case .acceptWord: return "arrow.right.to.line"
        case .acceptEntireSuggestion: return "text.insert"
        case .tabLeavesSingleLineFields: return "arrow.right.to.line.compact"
        case .toggleTabby: return "power.circle"
        case .disabledApps: return "nosign"
        case .suggestInIntegratedTerminals: return "terminal"
        case .suggestInGhostty: return "terminal.fill"
        case .accessibility: return "accessibility"
        case .screenRecording: return "camera.viewfinder"
        case .performanceTracking: return "stopwatch"
        case .suggestionQualityStats: return "checkmark.seal"
        case .resourceUsage: return "chart.line.uptrend.xyaxis"
        case .recentRequests: return "list.bullet.clipboard"
        case .checkForUpdates: return "arrow.triangle.2.circlepath"
        case .support: return "heart.fill"
        case .githubRepository: return "chevron.left.forwardslash.chevron.right"
        case .wiki: return "book"
        case .acknowledgements: return "doc.text"
        case .uninstall: return "trash"
        }
    }

    var category: SettingsCategory {
        switch self {
        #if DEBUG
        case .developmentDebugOverlays: return .general
        #endif
        case .enableGlobally, .useScreenContext, .openAtLogin, .includeClipboardContext, .includeAppContext,
             .allowMultiLine, .suggestWithinWords, .predictAheadWhileTyping, .showFollowingWords,
             .suppressedTriggerPrefixes, .inlineMacros, .onboarding, .resetAllSettings:
            return .general
        case .suggestionDisplay, .streamWhileGenerating, .fadeInSuggestions, .showFieldIndicator,
             .showWordCount, .showMenuBarIcon, .showKeyHint, .ghostTextColor, .ghostTextStyle,
             .ghostTextOpacity, .matchHostTextSize, .ghostTextSize, .ghostTextSizeFloor, .ghostTextSizeCeiling:
            return .appearance
        case .emojiPicker, .emojiSkinTone, .emojiPeopleStyle, .emojiHistory:
            return .emoji
        case .length, .acceptPunctuation, .addSpaceAfterAccept, .name, .languages, .customRules,
             .hideSuggestionsOnTypo, .offerTypoCorrections, .spellingDictionaries, .automaticallyFixTypos,
             .keptSpellings:
            return .writing
        case .extendedContext, .contextLivePreview, .typingHistory:
            return .context
        case .engine, .appleIntelligenceAvailability, .appleLanguageFallback, .keepFallbackModelLoaded,
             .appleLanguageFallbackModel, .modelStatus, .selectedModel, .lowPowerModeAutoDisable,
             .powerBasedModelSwitching, .batteryModel, .pluggedInModel,
             .downloadModels, .huggingFaceBrowser, .modelsFolder, .lmStudio,
             .endpointProvider, .endpointBaseURL, .endpointAPIMode, .endpointExtraParameters, .endpointAPIKey,
             .endpointStatus, .endpointModel:
            return .engineAndModel
        case .acceptanceMode, .acceptWord, .acceptEntireSuggestion, .tabLeavesSingleLineFields, .toggleTabby:
            return .shortcuts
        case .disabledApps, .suggestInIntegratedTerminals, .suggestInGhostty:
            return .apps
        case .accessibility, .screenRecording:
            return .permissions
        case .performanceTracking, .suggestionQualityStats, .resourceUsage, .recentRequests:
            return .performance
        case .checkForUpdates, .support, .githubRepository, .wiki,
             .acknowledgements, .uninstall:
            return .about
        }
    }

    /// The engine whose controls include this row, for rows the Engine & Model pane renders only then.
    private var requiredEngine: SuggestionEngineKind? {
        switch self {
        case .endpointProvider, .endpointBaseURL, .endpointAPIMode, .endpointExtraParameters, .endpointAPIKey,
             .endpointStatus, .endpointModel:
            return .openAICompatible
        default:
            return nil
        }
    }

    /// Whether the Engine & Model pane renders this row only while power-based switching is on.
    private var requiresPowerSwitching: Bool {
        self == .batteryModel || self == .pluggedInModel
    }

    /// The row search should scroll to and highlight. A row that belongs to another engine, or to
    /// power-based switching while that is off, is not on screen, so search lands on the control that
    /// reveals it instead. It never changes that control itself: looking for a setting is not a
    /// decision about where typed text goes.
    func visibleItem(selectedEngine: SuggestionEngineKind, isPowerSwitchingEnabled: Bool) -> SettingsItem {
        if let requiredEngine, requiredEngine != selectedEngine { return .engine }
        if requiresPowerSwitching, !isPowerSwitchingEnabled { return .powerBasedModelSwitching }
        return self
    }

    /// Why search landed on another control, or nil when the row itself is on screen.
    func hiddenExplanation(selectedEngine: SuggestionEngineKind, isPowerSwitchingEnabled: Bool) -> String? {
        if let requiredEngine, requiredEngine != selectedEngine {
            return "\(title) belongs to the \(requiredEngine.displayLabel) engine. Choose that engine above to see it."
        }
        if requiresPowerSwitching, !isPowerSwitchingEnabled {
            return "Turn on \(SettingsItem.powerBasedModelSwitching.title) above to see \(title)."
        }
        return nil
    }

    /// One-line caption shown under the title in search results, and searched for descriptive
    /// phrasing the title doesn't carry ("looks too big", "on every keystroke").
    var summary: String {
        switch self {
        case .enableGlobally: return "Turn Cotabby on or off everywhere without quitting."
        case .useScreenContext: return "Help suggestions understand surrounding text using screenshots of the focused window."
        case .openAtLogin: return "Start Cotabby automatically when you log in."
        case .includeClipboardContext: return "Let suggestions reference what you last copied."
        case .includeAppContext: return "Tell the model which app and window you are typing in."
        case .allowMultiLine: return "Allow continuations that span more than one line."
        case .predictAheadWhileTyping: return "Keep on-device predictions ready through matching typing for a faster pause."
        case .suggestWithinWords: return "Show new suggestions inside a word, or wait for a space or punctuation."
        case .showFollowingWords: return "Preview the following phrase, or reveal one word at a time as you type or accept."
        case .suppressedTriggerPrefixes:
            return "Pause suggestions while typing tokens starting with prefixes like @, #, /, or :."
        case .acceptPunctuation: return "Also accept trailing commas and periods with a word."
        case .addSpaceAfterAccept: return "Add a space when an accept finishes a word."
        case .inlineMacros: return "Type / for dates, math, units, currency, and randoms."
        case .onboarding: return "Replay the first-run setup walkthrough."
        case .resetAllSettings: return "Restore every Cotabby setting to its original default."
        #if DEBUG
        case .developmentDebugOverlays: return "Show caret, field, focus polling, and screen-context debug panels."
        #endif
        case .suggestionDisplay: return "Inline ghost text, popup card, or automatic per app."
        case .streamWhileGenerating: return "Reveal ghost text token by token as the model writes."
        case .fadeInSuggestions: return "Fade new suggestions in smoothly instead of all at once."
        case .showFieldIndicator: return "Show a small icon when a field is ready for suggestions."
        case .showWordCount: return "Count accepted words next to the menu bar icon."
        case .showMenuBarIcon: return "Hide menu bar clutter while Cotabby keeps running."
        case .showKeyHint: return "Show the accept-key badge beside the ghost text."
        case .ghostTextColor: return "Pick the color of the inline suggestion."
        case .ghostTextStyle: return "Draw suggestions bold, italic, or both."
        case .ghostTextOpacity: return "How faint the suggestion looks before you accept it."
        case .matchHostTextSize: return "Draw suggestions at exactly the size of the text you are typing."
        case .ghostTextSize: return "Scale suggestions if the ghost text looks too big or small."
        case .ghostTextSizeFloor:
            return "The smallest point size ghost text may render at."
        case .ghostTextSizeCeiling:
            return "The largest point size ghost text may render at."
        case .emojiPicker: return "Type :name to search and insert emoji inline."
        case .emojiSkinTone: return "Prefer a skin tone in emoji suggestions."
        case .emojiPeopleStyle: return "Person, man, or woman variants when available."
        case .emojiHistory: return "Clear recently and frequently used emoji."
        case .length: return "How many words Cotabby aims for per suggestion."
        case .name: return "What Cotabby should call you."
        case .languages: return "Languages suggestions should be written in."
        case .customRules: return "Your own style rules passed to the model."
        case .hideSuggestionsOnTypo: return "Pause completions while a word looks misspelled."
        case .offerTypoCorrections: return "Offer a green replacement for the misspelled word."
        case .spellingDictionaries: return "Dictionaries used to detect typos."
        case .automaticallyFixTypos: return "Replace a misspelled word right after you press Space."
        case .keptSpellings: return "Words you put back after a fix. Listed under Writing once there is one."
        case .extendedContext: return "A glossary or notes sent with every suggestion."
        case .typingHistory: return "Learn from what you type, and import Cotypist history."
        case .contextLivePreview: return "A real field that exercises the full pipeline."
        case .engine: return "Apple Intelligence, bundled Open Source, or an endpoint you choose."
        case .appleIntelligenceAvailability: return "Whether this Mac can run Apple Intelligence."
        case .appleLanguageFallback: return "Use the local model for languages Apple Intelligence doesn't support."
        case .keepFallbackModelLoaded: return "Preload the fallback model so its first suggestion is fast."
        case .appleLanguageFallbackModel: return "Which downloaded model the language fallback uses."
        case .modelStatus: return "Whether the local model is loaded and ready."
        case .selectedModel: return "Which downloaded model generates suggestions."
        case .lowPowerModeAutoDisable: return "Pause suggestions while Low Power Mode is active."
        case .powerBasedModelSwitching: return "Use a different engine or model by power source."
        case .batteryModel: return "Engine and model used while on battery."
        case .pluggedInModel: return "Engine and model used while plugged in."
        case .downloadModels: return "Curated models you can download and run."
        case .huggingFaceBrowser: return "Search Hugging Face for GGUF models."
        case .modelsFolder: return "Where downloaded model files live on this Mac."
        case .lmStudio: return "Also load models from your LM Studio library."
        case .endpointProvider: return "Ollama, LM Studio, llama.cpp, OpenAI, OpenRouter, DeepSeek, Groq, or a custom endpoint."
        case .endpointBaseURL: return "The OpenAI-compatible endpoint address; /v1 is added when omitted."
        case .endpointAPIMode: return "Choose Chat Completions or Text Completions for this model."
        case .endpointExtraParameters: return "JSON added to every request, for example to turn off a model's thinking."
        case .endpointAPIKey: return "Optional bearer token stored securely in Keychain."
        case .endpointStatus: return "Whether suggestions from the endpoint work, tested when you connect."
        case .endpointModel: return "The model identifier sent to the configured endpoint."
        case .acceptanceMode: return "Whether the accept key takes a word or a phrase."
        case .acceptWord: return "The key that inserts the next word."
        case .acceptEntireSuggestion: return "The key, or the Accept Word key pressed twice, that inserts the whole suggestion."
        case .tabLeavesSingleLineFields: return "Let Tab move between form fields instead of accepting in one-line fields."
        case .toggleTabby: return "A global hotkey that turns Cotabby on or off."
        case .disabledApps: return "Apps where Cotabby never autocompletes."
        case .suggestInIntegratedTerminals: return "Ghost text in VS Code and Cursor terminals."
        case .suggestInGhostty: return "Ghost text on the line you are typing in Ghostty."
        case .accessibility: return "Required to read the focused field, typing, and the accept key."
        case .screenRecording: return "Optional visual context from the focused window."
        case .performanceTracking: return "Record timing for every model request."
        case .suggestionQualityStats: return "Shown, accepted, and withheld counters."
        case .resourceUsage: return "Live CPU, memory, and GPU graphs for the app."
        case .recentRequests: return "Latency log of the most recent generations."
        case .checkForUpdates: return "See if a newer Cotabby is available."
        case .support: return "Report bugs, suggest features, or contribute code."
        case .githubRepository: return "Browse the source code and issues."
        case .wiki: return "Documentation and the contributor guide."
        case .acknowledgements: return "Third-party packages Cotabby ships with."
        case .uninstall: return "Remove Cotabby and its data from this Mac."
        }
    }

    /// Extra terms a user might type that are not in the title, so search still finds the row.
    /// Lean toward generous synonyms (UI vocab, common typos, prior names, related features) so
    /// search behaves more like "find anything that mentions this" than strict label matching.
    var keywords: [String] {
        switch self {
        #if DEBUG
        case .developmentDebugOverlays:
            return ["development", "developer", "debug", "overlays", "caret", "outline", "focus", "ocr", "diagnostics"]
        #endif
        case .enableGlobally:
            return ["on", "off", "disable", "toggle", "global", "pause", "resume",
                    "active", "status", "stop", "start", "turn off", "turn on"]
        case .useScreenContext:
            return ["speed", "fast", "screenshot", "ocr", "context", "vision",
                    "quick", "performance", "screen", "image"]
        case .openAtLogin:
            return ["startup", "launch", "boot", "login", "start", "autostart",
                    "auto-start", "launch at login", "login items", "open at startup"]
        case .includeClipboardContext:
            return ["clipboard", "paste", "copy", "pasteboard", "context"]
        case .includeAppContext:
            return ["app", "window", "title", "surface", "domain", "site", "context",
                    "privacy", "metadata", "application"]
        case .allowMultiLine:
            return ["multiline", "multi-line", "line", "newline", "wrap", "paragraph",
                    "long", "multiple lines", "line break"]
        case .acceptPunctuation:
            return ["punctuation", "comma", "period", "accept", "trailing", "auto accept",
                    "auto-accept", "space"]
        case .predictAheadWhileTyping:
            return ["predict", "predictive", "ahead", "background", "typing", "latency", "faster", "pause",
                    "speculative", "reuse", "local", "on device", "power"]
        case .suggestWithinWords:
            return ["typing", "mid word", "midword", "unfinished", "word boundary", "space", "pause",
                    "wait", "complete word", "word ending", "autocomplete"]
        case .showFollowingWords:
            return ["following words", "next words", "phrase preview", "one word", "word at a time",
                    "preview length", "quiet", "distraction", "autocomplete"]
        case .suppressedTriggerPrefixes:
            return ["@", "mention", "mentions", "slack", "trigger", "triggers", "prefix", "prefixes",
                    "pause", "suppress", "tab", "popover", "hashtag", "slash", "colon"]
        case .addSpaceAfterAccept:
            return ["space", "spacebar", "trailing space", "auto space", "add space",
                    "accept", "after accept", "whitespace", "gap", "separator"]
        case .inlineMacros:
            return ["macro", "macros", "math", "convert", "currency", "date", "random",
                    "expansion", "slash", "snippet", "shortcut", "formula", "calculator"]
        case .onboarding:
            return ["welcome", "guide", "tutorial", "intro", "help", "getting started",
                    "first run", "walkthrough"]
        case .resetAllSettings:
            return ["reset", "defaults", "default", "restore", "factory reset", "factory settings",
                    "clear settings", "start over", "revert", "wipe", "erase", "restore defaults",
                    "reset everything"]
        case .suggestionDisplay:
            return ["inline", "popup", "ghost", "card", "display", "mirror", "auto",
                    "appearance", "style", "show suggestion", "rendering", "ui"]
        case .streamWhileGenerating:
            return ["stream", "streaming", "live", "typewriter", "token", "incremental",
                    "progressive", "word by word", "character by character", "reveal",
                    "while generating", "as it types", "decode", "partial", "all at once"]
        case .fadeInSuggestions:
            return ["fade", "fade in", "animation", "animate", "opacity", "transition", "smooth",
                    "appear", "instant", "instantly", "motion", "ease", "reveal", "gradual",
                    "reduce motion", "effect", "fade speed", "speed", "duration", "faster", "slower",
                    "quick", "ramp"]
        case .showFieldIndicator:
            return ["indicator", "icon", "field", "ready", "dot", "marker", "badge",
                    "show", "hide"]
        case .showWordCount:
            return ["word count", "words", "menu bar", "menubar", "stats", "counter",
                    "statistics", "show count"]
        case .showMenuBarIcon:
            return ["menu bar", "menubar", "status item", "icon", "hide", "hidden",
                    "clutter", "launch", "reopen", "settings"]
        case .showKeyHint:
            return ["hint", "badge", "keycap", "accept key", "tip", "label", "key hint",
                    "show key"]
        case .ghostTextColor:
            return ["color", "ghost", "theme", "dark", "light", "tint", "appearance",
                    "highlight", "shade", "white"]
        case .ghostTextStyle:
            return ["bold", "italic", "style", "font", "weight", "slant", "emphasis",
                    "ghost", "appearance"]
        case .ghostTextOpacity:
            return ["opacity", "transparency", "fade", "alpha", "translucent", "dim",
                    "brightness", "visibility"]
        case .matchHostTextSize:
            return ["match", "same size", "original", "host", "font size", "text size", "exact",
                    "native", "actual size", "size"]
        case .ghostTextSize:
            return ["size", "font size", "scale", "bigger", "smaller", "larger", "text size",
                    "zoom", "multiplier", "too big", "too small"]
        case .ghostTextSizeFloor:
            return ["smallest", "minimum", "floor", "limit", "min", "tiny", "too small",
                    "point size", "pt", "clamp", "size"]
        case .ghostTextSizeCeiling:
            return ["largest", "maximum", "ceiling", "cap", "limit", "max", "too big",
                    "oversized", "point size", "pt", "clamp", "size"]
        case .emojiPicker:
            return ["emoji", "smile", "picker", "inline", "colon", "emoticon", "face",
                    "symbol"]
        case .emojiSkinTone:
            return ["skin", "tone", "color", "skin tone", "complexion", "fitzpatrick"]
        case .emojiPeopleStyle:
            return ["gender", "person", "man", "woman", "people", "neutral", "default",
                    "people style"]
        case .emojiHistory:
            return ["history", "recent", "clear", "reset", "recents", "clear history",
                    "emoji history", "frequently used"]
        case .length:
            return ["length", "words", "short", "long", "count", "verbose", "brief",
                    "tokens", "size", "concise", "min", "max", "range", "custom"]
        case .name:
            return ["name", "persona", "profile", "you", "user", "first name",
                    "what to call", "identity"]
        case .languages:
            return ["language", "locale", "translate", "multilingual", "english", "spanish",
                    "french", "german", "japanese", "chinese", "lang", "bilingual"]
        case .customRules:
            return ["rules", "custom rules", "style", "guidelines", "constraints",
                    "instructions", "directives", "writing rules"]
        case .hideSuggestionsOnTypo:
            return ["typo", "misspell", "spelling", "hide", "suppress", "correction",
                    "error", "mistake"]
        case .offerTypoCorrections:
            return ["typo", "correct", "correction", "fix", "spelling", "autocorrect",
                    "spell check", "mistake", "rewrite"]
        case .spellingDictionaries:
            return ["dictionary", "dictionaries", "spelling", "language", "multilingual",
                    "english", "german", "spanish", "french", "hebrew", "italian",
                    "russian", "turkish", "macedonian", "ukrainian", "symspell", "autocorrect"]
        case .automaticallyFixTypos:
            return ["typo", "automatic", "automatically", "autocorrect", "fix", "spelling",
                    "replace", "space", "instant", "without accepting"]
        case .keptSpellings:
            return ["typo", "autocorrect", "ignore", "learned", "remembered", "kept", "undo", "backspace",
                    "names", "custom dictionary", "personal dictionary"]
        case .extendedContext:
            return ["context", "glossary", "reference", "notes", "jargon", "instructions",
                    "memory", "background", "system prompt", "vocabulary"]
        case .typingHistory:
            return ["history", "typing history", "personalize", "personalization", "learn", "record",
                    "cotypist", "import", "phrases", "my writing", "privacy", "delete"]
        case .contextLivePreview:
            return ["live", "preview", "test", "ghost", "try", "playground", "sandbox",
                    "demo", "try it", "test field"]
        case .engine:
            return ["engine", "apple intelligence", "open source", "llama", "backend",
                    "provider", "runtime", "foundation models", "oss", "local", "endpoint",
                    "ollama", "openai compatible", "lm studio", "vllm",
                    "on-device", "model engine", "server or api"]
        case .appleLanguageFallbackModel:
            return ["fallback model", "fallback", "model", "gemma", "gguf", "local model", "choose model"]
        case .appleLanguageFallback:
            return ["fallback", "fall back", "unsupported language", "language", "macedonian",
                    "open source", "local model", "gemma", "llama"]
        case .keepFallbackModelLoaded:
            return ["keep loaded", "preload", "warm", "memory", "ram", "resident", "fallback",
                    "first suggestion", "load time"]
        case .appleIntelligenceAvailability:
            return ["apple intelligence", "availability", "available", "supported",
                    "compatibility", "status", "macos", "device support"]
        case .modelStatus:
            return ["status", "loaded", "ready", "runtime", "running", "health",
                    "model loaded", "loading"]
        case .selectedModel:
            return ["model", "gguf", "pick", "selected", "active model", "choose model",
                    "current model", "default model"]
        case .lowPowerModeAutoDisable:
            return ["low power mode", "battery saver", "pause", "power", "automatic", "auto disable"]
        case .powerBasedModelSwitching:
            return ["power", "battery", "plugged", "energy", "ac", "charger",
                    "switch model", "power source", "auto switch", "adaptive",
                    "plugged in"]
        case .batteryModel:
            return ["battery", "unplugged", "low power", "energy saver", "on battery",
                    "battery model", "model", "power"]
        case .pluggedInModel:
            return ["plugged", "plugged in", "ac", "charger", "wall power", "wired",
                    "model", "power", "performance model"]
        case .downloadModels:
            return ["download", "models", "catalog", "fetch", "install model",
                    "get model", "downloadable", "library"]
        case .huggingFaceBrowser:
            return ["hugging face", "huggingface", "hf", "browse", "search models",
                    "discover", "find model", "model hub"]
        case .modelsFolder:
            return ["folder", "path", "directory", "models", "open folder", "reveal",
                    "finder", "location", "storage", "refresh"]
        case .lmStudio:
            return ["lm studio", "lmstudio", "import", "library", "external", "source",
                    "third party"]
        case .endpointProvider:
            return ["endpoint", "provider", "ollama", "lm studio", "llama.cpp", "openai", "openrouter", "deepseek",
                    "groq", "cloud", "api", "server", "custom", "remote", "hosted", "server or api"]
        case .endpointBaseURL:
            return ["endpoint", "url", "server", "host", "ollama", "localhost", "openai", "v1", "address"]
        case .endpointExtraParameters:
            return ["json", "thinking", "reasoning", "extra", "parameters", "fields", "body", "options",
                    "endpoint", "server", "deepseek"]
        case .endpointAPIMode:
            return ["endpoint", "completion", "chat completion", "text completion", "api", "format",
                    "mode", "request", "openai", "server"]
        case .endpointAPIKey:
            return ["endpoint", "api key", "token", "bearer", "credential", "keychain", "authentication", "provider"]
        case .endpointStatus:
            return ["endpoint", "connect", "connection", "server", "status", "refresh", "health", "models"]
        case .endpointModel:
            return ["model", "identifier", "ollama", "lm studio", "vllm", "endpoint", "server"]
        case .acceptanceMode:
            return ["acceptance", "word", "phrase", "mode", "tap", "hold", "behavior",
                    "how to accept"]
        case .acceptWord:
            return ["accept", "word", "tab", "key", "shortcut", "keybind", "binding",
                    "hotkey", "accept word", "next word"]
        case .acceptEntireSuggestion:
            return ["accept all", "entire", "full", "shortcut", "complete", "all",
                    "whole", "everything", "keybind", "binding", "double tap", "double-tap",
                    "twice", "tab tab", "press twice"]
        case .tabLeavesSingleLineFields:
            return ["tab", "form", "forms", "next field", "field navigation", "single line",
                    "one line", "input", "move focus", "tab order"]
        case .toggleTabby:
            return ["toggle", "global", "on off", "shortcut", "hotkey", "pause",
                    "enable", "disable", "keybind", "binding", "tabby"]
        case .disabledApps:
            return ["apps", "disable", "exclude", "block", "ignore", "blacklist",
                    "deny list", "exception", "app exclusion", "skip", "off in"]
        case .suggestInIntegratedTerminals:
            return ["terminal", "terminals", "integrated terminal", "vscode", "vs code",
                    "cursor", "shell", "xterm", "command line", "cli", "console",
                    "ghost text in terminal"]
        case .suggestInGhostty:
            return ["ghostty", "terminal", "shell", "command line", "cli", "console", "experimental",
                    "screen recording", "ghost text in terminal"]
        case .accessibility:
            return ["accessibility", "system & app protection override",
                    "device control and data access", "ax", "permission", "access", "system settings",
                    "privacy", "grant", "allow", "input", "monitoring", "keystrokes", "keyboard"]
        case .screenRecording:
            return ["screen", "recording", "screenshot", "permission", "ocr", "vision",
                    "privacy", "system settings", "grant", "allow"]
        case .performanceTracking:
            return ["performance", "tracking", "latency", "metrics", "timing",
                    "telemetry", "analytics", "diagnostics", "measure"]
        case .suggestionQualityStats:
            return ["quality", "acceptance", "accepted", "shown", "suppressed", "withheld",
                    "rate", "stats", "counters", "suggestions"]
        case .resourceUsage:
            return ["cpu", "memory", "ram", "gpu", "graphics", "metal", "usage", "resource", "graph",
                    "chart", "live", "load", "monitor"]
        case .recentRequests:
            return ["recent", "requests", "history", "log", "completions", "latency",
                    "clear", "list", "past"]
        case .checkForUpdates:
            return ["update", "version", "upgrade", "sparkle", "release", "new version",
                    "check updates", "auto update"]
        case .support:
            return ["support", "contribute", "bugs", "features", "feedback", "help"]
        case .githubRepository:
            return ["github", "repo", "repository", "source code", "code", "git",
                    "contribute", "issues", "open source"]
        case .wiki:
            return ["wiki", "docs", "documentation", "contributor", "guide", "help",
                    "manual", "readme"]
        case .acknowledgements:
            return ["licenses", "credits", "open source", "acknowledgements", "thanks",
                    "attribution", "third party", "notices"]
        case .uninstall:
            return ["uninstall", "remove", "delete", "wipe", "reset", "clean up",
                    "application support", "remove app"]
        }
    }

    /// Items matching the query, most relevant first. Empty for a blank query. Relevance and
    /// typo tolerance come from `SettingsSearchRanker`, so this stays a thin catalog accessor.
    static func results(for query: String) -> [SettingsItem] {
        SettingsSearchRanker.rank(query, in: allCases)
    }
}

/// The text typed into a settings search field. Both search surfaces (the sidebar and Home) hold
/// one, so "is there a query" and "what does it match" are answered by the same rule and the two
/// cannot disagree about whitespace-only input.
struct SettingsSearchQuery: Equatable {
    var text = ""

    var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whitespace alone is not a query: the surface keeps showing its idle content.
    var isBlank: Bool {
        trimmed.isEmpty
    }

    /// Matches most relevant first, optionally capped. The list a surface renders and the item its
    /// Return key opens must both come from here so the key always opens what the list shows.
    func results(limit: Int? = nil) -> [SettingsItem] {
        let ranked = SettingsItem.results(for: trimmed)
        guard let limit else { return ranked }
        return Array(ranked.prefix(limit))
    }
}

/// Feeds the catalog's fields to the pure ranker without the ranker importing this UI type.
extension SettingsItem: SettingsSearchable {
    var searchTitle: String { title }
    var searchKeywords: [String] { keywords }
    var searchGroupLabel: String { category.label }
    var searchSummary: String { summary }
}
