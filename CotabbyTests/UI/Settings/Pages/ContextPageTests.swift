import CryptoKit
import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class ContextPageTests: XCTestCase {
    // MARK: - The sentence

    func test_theSentenceNamesWhatGoesInAndWhereItGoes() {
        XCTAssertEqual(text(ContextSources().sentence(.thisMac)), "What you type stays on this Mac.")
        XCTAssertEqual(
            text(ContextSources(notes: true).sentence(.endpoint("api.example.com"))),
            "What you type and your notes are sent to api.example.com."
        )
        let languages = ContextSources(languages: true)
        XCTAssertEqual(
            text(languages.sentence(.endpoint("api.example.com"))),
            "What you type and your languages are sent to api.example.com."
        )
        XCTAssertEqual(text(languages.sentence(.thisMac)), "What you type stays on this Mac.")
        XCTAssertEqual(languages.summary, "what you type")
        let everything = ContextSources(
            screen: true, clipboard: true, place: .names, name: true, notes: true, typingHistory: true
        )
        XCTAssertEqual(
            text(everything.sentence(.thisMac)),
            "What you type, text on your screen, what you copied, where you're typing, your name, your notes "
                + "and your typing history stay on this Mac."
        )
    }

    /// Typing history and Apple's own look at the app's name never reach an endpoint, so what will be sent
    /// must not list them. They are used until then, so they are not left out either.
    func test_aLaterSwitchToAnEndpointNamesOnlyWhatItWillGet() {
        let sources = ContextSources(place: .appName, notes: true, typingHistory: true)
        XCTAssertEqual(
            text(sources.sentence(.endpointLater("api.example.com"))),
            "What you type and your notes stay on this Mac until your battery settings switch to api.example.com. "
                + "The app's name and your typing history always stay."
        )
        XCTAssertEqual(
            text(ContextSources(place: .names, typingHistory: true).sentence(.endpointLater("api.example.com"))),
            "What you type and where you're typing stay on this Mac until your battery settings switch to "
                + "api.example.com. Your typing history always stays."
        )
    }

    func test_theSentenceFollowsTheEngine() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let settings = services.settings
        settings.selectEngine(.appleIntelligence)
        XCTAssertEqual(ContextDestination(services: services), .thisMac)
        settings.selectEngine(.openAICompatible)
        settings.setOpenAICompatibleBaseURL("https://api.example.com/v1")
        // Never approved with Connect, so no text goes there yet.
        XCTAssertEqual(ContextDestination(services: services), .notConnected)
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "https://api.example.com/v1", provider: .custom)
        XCTAssertEqual(ContextDestination(services: services), .endpoint("api.example.com"))
        settings.setPowerProfileEngine(.openAICompatible, for: .battery)
        settings.setPowerBasedModelSwitchingEnabled(true)
        settings.selectEngine(.appleIntelligence)
        XCTAssertEqual(ContextDestination(services: services), .endpointLater("api.example.com"))
        settings.selectEngine(.openAICompatible)
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "http://localhost:11434/v1", provider: .custom)
        XCTAssertEqual(ContextDestination(services: services), .thisMac)
    }

    /// Builds real requests for every engine and every combination of what can be switched on or filled in,
    /// and checks that nothing goes into one that the sentence does not name.
    func test_nothingGoesIntoARequestUnnamed() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let settings = services.settings
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "https://api.example.com/v1", provider: .custom)
        for engine in SuggestionEngineKind.allCases {
            settings.selectEngine(engine)
            settings.setLanguages(["LANGUAGEMARK"])
            for combination in 0..<32 {
                settings.setClipboardContextEnabled(combination & 1 != 0)
                settings.setSurfaceContextEnabled(combination & 2 != 0)
                settings.setUserName(combination & 4 != 0 ? "NAMEMARK" : "")
                settings.setExtendedContext(combination & 8 != 0 ? "NOTEMARK is a product." : "")
                services.typingHistoryStore.setUsingHistory(combination & 16 != 0)
                let prompt = self.prompt(services)
                let sentence = text(sources(services).sentence(ContextDestination(services: services)))
                let said: [(mark: String, words: String)] = [
                    ("CLIPMARK", "what you copied"), ("WINDOWMARK", "where you're typing"),
                    ("sitemark.example", "where you're typing"), ("LABELMARK", "where you're typing"),
                    ("NAMEMARK", "your name"), ("NOTEMARK", "your notes"), ("HISTORYMARK", "your typing history")
                ]
                for (mark, words) in said {
                    let context = "\(engine) \(combination) \(mark): \(sentence)"
                    if prompt.contains(mark) { XCTAssertTrue(sentence.contains(words), context) }
                    // Sending is the serious claim, so there it has to be exact both ways.
                    if engine == .openAICompatible {
                        XCTAssertEqual(sentence.contains(words), prompt.contains(mark), context)
                    }
                }
                if engine == .openAICompatible {
                    XCTAssertTrue(prompt.contains("LANGUAGEMARK") && sentence.contains("your languages"), sentence)
                }
                if prompt.contains("APPMARK") {
                    XCTAssertTrue(sentence.contains("where you're typing") || sentence.contains("the app's name"), sentence)
                }
            }
        }
    }

    func test_theScreenIsNotClaimedWithoutPermission() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        services.settings.setFastModeEnabled(false)
        XCTAssertFalse(sources(services, canReadScreen: false).screen)
        XCTAssertTrue(sources(services, canReadScreen: true).screen)
    }

    func test_aHistoryThatCannotBeOpenedIsNotClaimed() async throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        services.settings.selectEngine(.appleIntelligence)
        let store = try await unreadableStore()
        store.setUsingHistory(true)
        XCTAssertFalse(ContextSources(settings: services.settings, history: store, canReadScreen: true).typingHistory)
    }

    func test_homeNamesTheScreenAndClipboardAndSumsUpTheRest() {
        XCTAssertEqual(ContextSources().summary, "what you type")
        XCTAssertEqual(ContextSources(place: .names).summary, "what you type and where you're typing")
        XCTAssertEqual(ContextSources(place: .names, notes: true).summary, "what you type and more")
        XCTAssertEqual(ContextSources(screen: true).summary, "what you type and text on your screen")
        XCTAssertEqual(
            ContextSources(screen: true, clipboard: true, place: .names).summary,
            "what you type, text on your screen, what you copied and more"
        )
    }

    // MARK: - Tags

    func test_aLanguageTypedButNotEnteredIsKeptWhenTheWindowCloses() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        let window = host(ContextTagField(prompt: "Add a language", add: settings.addLanguage, close: {}))
        let other = host(Text("Another window of Cotabby's"))
        try type("Swedish", in: window)
        other.close()
        settle()
        XCTAssertEqual(settings.responseLanguages, ["English"], "Still being typed")
        window.close()
        settle()
        XCTAssertEqual(settings.responseLanguages, ["English", "Swedish"])
    }

    func test_escapeThrowsAwayWhatWasTyped() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        var isClosed = false
        let window = host(ContextTagField(prompt: "Add a language", add: settings.addLanguage, close: { isClosed = true }))
        let editor = try type("Swe", in: window)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        settle()
        window.close()
        settle()
        XCTAssertTrue(isClosed)
        XCTAssertEqual(settings.responseLanguages, ["English"])
    }

    func test_aCommaIsKeptWhereItCanBePartOfAnEntry() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        var isClosed = false
        let window = host(ContextTagField(
            prompt: "Add a prefix", commaEndsEntry: false, add: settings.addSuppressedTriggerPrefix,
            close: { isClosed = true }
        ))
        try type("a,", in: window)
        XCTAssertFalse(isClosed, "Still being typed")
        window.close()
        settle()
        XCTAssertEqual(settings.suppressedTriggerPrefixes, ["@", "a,"])
    }

    // MARK: - Notes

    func test_theNotesBoxShowsOnlyWhatWasSaved() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        let limit = SuggestionSettingsStore.maximumExtendedContextCharacters
        settings.setExtendedContext(String(repeating: "a", count: limit - 1))
        let window = host(ReferenceNotesRow(settings: settings, destination: .thisMac).frame(width: 600))
        let editor = try XCTUnwrap(find(NSTextView.self, in: window.contentView))
        window.makeFirstResponder(editor)
        for letter in ["b", "c"] {
            editor.insertText(letter, replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
            settle()
            XCTAssertEqual(editor.string, String(repeating: "a", count: limit - 1) + "b")
            XCTAssertEqual(settings.extendedContext, editor.string)
        }
    }

    func test_theNotesSayWhereTheyGoBeforeAnythingIsTyped() {
        XCTAssertNil(ReferenceNotesWording.destination(.thisMac))
        for destination in [ContextDestination.endpoint("api.example.com"), .endpointLater("api.example.com")] {
            XCTAssertTrue(ReferenceNotesWording.destination(destination)?.hasPrefix("Sent to api.example.com") == true)
        }
        XCTAssertNotNil(ReferenceNotesWording.destination(.notConnected))
    }

    func test_theNotesLimitIsOnlyMentionedNearIt() {
        XCTAssertNil(ReferenceNotesWording.limit(89, of: 100))
        XCTAssertEqual(ReferenceNotesWording.limit(90, of: 100), "90 of 100 characters")
        XCTAssertEqual(ReferenceNotesWording.limit(100, of: 100), "100 of 100 characters. Anything more is cut off")
    }

    // MARK: - Typing history

    func test_typingHistoryIsOffAndShowsNothingElseUntilItIsOn() throws {
        let store = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).typingHistoryStore
        XCTAssertFalse(store.preferences.isUsingHistory)
        XCTAssertFalse(store.showsOptions || store.showsSavedEntries)
        store.turn(on: true)
        XCTAssertTrue(store.showsOptions)
        XCTAssertFalse(store.preferences.isRecording, "Recording is a choice of its own")
        store.setRecording(true)
        store.turn(on: false)
        XCTAssertFalse(store.preferences.isRecording, "Its switch is gone, so it must not go on")
        XCTAssertFalse(store.showsOptions)
    }

    func test_anImportStaysInSightWhenTypingHistoryIsTurnedOff() async throws {
        let store = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).typingHistoryStore
        XCTAssertFalse(store.showsImport(startedHere: false))
        store.turn(on: true)
        await store.importCotypistExport(from: try makeTemporaryDirectory().appendingPathComponent("missing.json"))
        store.turn(on: false)
        XCTAssertFalse(store.showsOptions)
        XCTAssertNotEqual(store.importState, .idle)
        XCTAssertTrue(store.showsImport(startedHere: true), "It failed, and only this row says so")
        XCTAssertFalse(store.showsImport(startedHere: false), "Old news once the page is opened again")
    }

    func test_recordingTurnedOnInTheOldWindowIsNotHidden() throws {
        let store = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).typingHistoryStore
        store.setRecording(true)
        XCTAssertTrue(store.showsOptions)
    }

    func test_whatWasSavedCanBeDeletedWhileTypingHistoryIsOff() async throws {
        let store = try await unreadableStore()
        XCTAssertFalse(store.showsOptions)
        XCTAssertTrue(store.showsSavedEntries)
        XCTAssertTrue(store.canDeleteAll)
    }

    func test_aFailedDeletionIsShownBeforeAnUnreadableHistory() {
        XCTAssertNil(TypingHistoryWording.problem(status: .ready, deletionError: nil))
        XCTAssertEqual(TypingHistoryWording.problem(status: .unavailable("closed"), deletionError: nil), "closed")
        XCTAssertEqual(TypingHistoryWording.problem(status: .unavailable("closed"), deletionError: "kept"), "kept")
    }

    func test_entriesAreCountedInWords() {
        XCTAssertEqual(TypingHistoryWording.entries(status: .ready, count: 0), "No saved entries")
        XCTAssertEqual(TypingHistoryWording.entries(status: .ready, count: 1), "1 saved entry")
        XCTAssertEqual(TypingHistoryWording.entries(status: .ready, count: 12), "12 saved entries")
        XCTAssertEqual(TypingHistoryWording.deleteButton(count: 0), "Delete typing history")
        XCTAssertEqual(TypingHistoryWording.deleteButton(count: 12), "Delete all 12 entries")
    }

    func test_ideasAlreadyAddedAreNotOffered() {
        let ideas = [ContextTagIdea(value: "German", label: "Deutsch"), ContextTagIdea(value: "French", label: "Français")]
        XCTAssertEqual(ContextTagIdea.remaining(ideas, without: ["german"]).map(\.value), ["French"])
    }

    func test_aCommaStaysInAnEntryOnlyWhereItCanBePartOfOne() {
        XCTAssertEqual(TagListEditor.entry(from: " German, ", commaEndsEntry: true), "German")
        XCTAssertEqual(TagListEditor.entry(from: " a,b ", commaEndsEntry: false), "a,b")
        XCTAssertEqual(TagListEditor.entry(from: ",", commaEndsEntry: false), ",")
    }

    // MARK: - Drawing

    func test_thePageDraws() throws {
        let plain = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        for (name, services) in [("default", plain), ("filled", try filledServices())] {
            // Tall enough for the whole page, which scrolls in the window.
            let page = ContextPage(services: services).frame(width: 674, height: 1040).background(DesignColor.background)
            try draw(page, "context-\(name)")
        }
        let rules = WritingRulesRow(settings: plain.settings).padding().frame(width: 602).background(DesignColor.background)
        plain.settings.setRules(["Use British spelling", "Keep it casual", "Write concisely", "Match my tone"])
        try draw(rules, "context-rules")
        let field = ContextTagField(prompt: "Add a language", add: { _ in }, close: {}).padding()
        try draw(field.background(DesignColor.background), "context-tag-field")
    }

    private func filledServices() throws -> SettingsServices {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let settings = services.settings
        settings.selectEngine(.openAICompatible)
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "https://api.example.com/v1", provider: .custom)
        settings.setClipboardContextEnabled(true)
        settings.setUserName("Maya")
        settings.setLanguages(["English", "German", "Simplified Chinese", "Portuguese", "Norwegian Nynorsk"])
        settings.setExtendedContext(String(repeating: "Cotabby, never CoTabby\n", count: 50))
        services.typingHistoryStore.setUsingHistory(true)
        services.typingHistoryStore.setExcluded("com.apple.MobileSMS", excluded: true)
        return services
    }

    private func draw(_ view: some View, _ name: String) throws {
        for dark in [true, false] {
            let image = try ViewSnapshot.capture(view, dark: dark, name: "settings-\(name)")
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5, name)
        }
    }

    // MARK: - Helpers

    private func sources(_ services: SettingsServices, canReadScreen: Bool = true) -> ContextSources {
        ContextSources(
            settings: services.settings, history: services.typingHistoryStore, canReadScreen: canReadScreen
        )
    }

    private func text(_ parts: [SettingsSentencePart]) -> String { parts.map(\.text).joined() }

    /// What the chosen engine would be given, with a recognizable word in everything Cotabby can read.
    private func prompt(_ services: SettingsServices) -> String {
        let request = SuggestionRequestFactory.buildRequest(
            context: CotabbyTestFixtures.focusedInputContext(
                applicationName: "APPMARK",
                bundleIdentifier: "com.apple.Safari",
                // Ends in a sign-off, the only place the user's name is used.
                precedingText: "The budget review is on Friday.\nThanks,\n",
                focusedURLString: "https://www.sitemark.example/inbox",
                windowTitle: "WINDOWMARK",
                fieldPlaceholder: "LABELMARK"
            ),
            settings: services.settings.snapshot,
            configuration: .standard,
            clipboardContext: "CLIPMARK budget review agenda",
            historyExamples: services.typingHistoryStore.preferences.isUsingHistory ? ["HISTORYMARK, as I always say."] : []
        ).request
        return services.settings.selectedEngine == .appleIntelligence
            ? FoundationModelPromptRenderer.promptPreview(for: request)
            : request.prompt
    }

    /// A file that is there but cannot be opened, in a temporary folder.
    private func unreadableStore() async throws -> TypingHistoryStore {
        let file = try makeTemporaryDirectory().appendingPathComponent("TypingHistory.sealed")
        try Data("not an archive".utf8).write(to: file)
        let store = TestLifetime.retain(TypingHistoryStore(
            vault: TypingHistoryVault(fileURL: file, keyStore: NoKeyStore()),
            userDefaults: IsolatedUserDefaults.make(), loadsArchive: false
        ))
        await store.loadArchive()
        return store
    }

    private func host(_ view: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 200), styleMask: .titled, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        settle()
        return TestLifetime.retain(window)
    }

    /// Types into the window's only field without entering it.
    @discardableResult
    private func type(_ text: String, in window: NSWindow) throws -> NSTextView {
        let field = try XCTUnwrap(find(NSTextField.self, in: window.contentView))
        window.makeFirstResponder(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText(text, replacementRange: editor.selectedRange())
        settle()
        return editor
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

    private func find<Found: NSView>(_ type: Found.Type, in view: NSView?) -> Found? {
        guard let view else { return nil }
        if let found = view as? Found { return found }
        for child in view.subviews {
            if let found = find(type, in: child) { return found }
        }
        return nil
    }
}

/// A Keychain that lost the key, so tests never touch the developer's own.
private struct NoKeyStore: TypingHistoryKeyStore {
    func existingKey() throws -> SymmetricKey? { nil }
    func createKey() throws -> SymmetricKey { SymmetricKey(size: .bits256) }
    func deleteKey() throws {}
}
