import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class ContextPageTests: XCTestCase {
    // MARK: - The sentence

    func test_theSentenceNamesWhatIsReadAndWhereItGoes() {
        let sources = ContextSources(screen: true, clipboard: true, appName: true)
        XCTAssertEqual(
            text(sources.sentence(destination: nil)),
            "Reads your screen, what you copied and the app and window name. Stays on this Mac."
        )
        XCTAssertEqual(
            text(ContextSources(clipboard: true).sentence(destination: "api.example.com")),
            "Reads what you copied. Sent to api.example.com."
        )
    }

    func test_evenTheTypedTextIsSaidToBeSent() {
        XCTAssertEqual(
            text(ContextSources().sentence(destination: "api.example.com")),
            "Only reads the text you're typing. Sent to api.example.com."
        )
    }

    func test_theSentenceFollowsTheEngine() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let settings = services.settings
        settings.selectEngine(.openAICompatible)
        settings.setOpenAICompatibleBaseURL("https://api.example.com/v1")
        XCTAssertTrue(sentence(services).hasSuffix("Sent to api.example.com."), sentence(services))
        settings.setOpenAICompatibleBaseURL("http://localhost:11434/v1")
        XCTAssertTrue(sentence(services).hasSuffix("Stays on this Mac."), sentence(services))
    }

    func test_typingHistoryIsNotClaimedForAnEndpoint() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        services.typingHistoryStore.setUsingHistory(true)
        services.settings.selectEngine(.appleIntelligence)
        XCTAssertTrue(sentence(services).contains("your typing history"))
        services.settings.selectEngine(.openAICompatible)
        XCTAssertFalse(sentence(services).contains("your typing history"))
    }

    func test_theScreenIsNotClaimedWithoutPermission() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        services.settings.setFastModeEnabled(false)
        XCTAssertFalse(sources(services, canReadScreen: false).screen)
        XCTAssertTrue(sources(services, canReadScreen: true).screen)
    }

    // MARK: - Notes and history

    func test_notesWarnInWordsNearTheLimit() {
        XCTAssertFalse(ReferenceNotesWording.isNearLimit(89, of: 100))
        XCTAssertEqual(ReferenceNotesWording.count(89, of: 100), "89 of 100 characters")
        XCTAssertEqual(ReferenceNotesWording.count(90, of: 100), "90 of 100 characters. Almost full")
        XCTAssertEqual(ReferenceNotesWording.count(100, of: 100), "100 of 100 characters. Anything more is cut off")
    }

    func test_notesSayWhereTheyGo() {
        XCTAssertTrue(ReferenceNotesWording.cost(destination: nil).contains("stay on this Mac"))
        XCTAssertTrue(ReferenceNotesWording.cost(destination: "api.example.com").contains("go to api.example.com"))
    }

    func test_theHistorySummaryCoversEveryState() {
        func summary(_ status: TypingHistoryStore.Status, _ isUsing: Bool, _ isRecording: Bool) -> String {
            let preferences = TypingHistoryPreferences(
                isUsingHistory: isUsing, isRecording: isRecording, excludedBundleIdentifiers: []
            )
            return TypingHistoryWording.summary(status: status, preferences: preferences).text
        }
        XCTAssertEqual(summary(.ready, true, true), "On")
        XCTAssertEqual(summary(.ready, true, false), "On, not recording")
        XCTAssertEqual(summary(.ready, false, true), "Only recording")
        XCTAssertEqual(summary(.ready, false, false), "Off")
        XCTAssertEqual(summary(.loading, true, true), "Opening…")
        XCTAssertEqual(summary(.unavailable("x"), true, true), "Can't be opened")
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
        let filled = try filledServices()
        for (name, services) in [("default", plain), ("endpoint", filled)] {
            let page = ContextPage(services: services).frame(width: 674, height: 640).background(DesignColor.background)
            try draw(page, "context-\(name)")
        }
    }

    func test_theSheetsDraw() throws {
        for (name, services) in [
            ("empty", try SettingsServicesFixture.make(directory: makeTemporaryDirectory())), ("filled", try filledServices())
        ] {
            try draw(LanguagesSheet(settings: services.settings), "context-languages-\(name)")
            try draw(WritingRulesSheet(settings: services.settings), "context-rules-\(name)")
            try draw(PauseTriggersSheet(settings: services.settings), "context-triggers-\(name)")
            try draw(ReferenceNotesSheet(settings: services.settings), "context-notes-\(name)")
            try draw(TypingHistorySheet(store: services.typingHistoryStore), "context-history-\(name)")
        }
    }

    private func filledServices() throws -> SettingsServices {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let settings = services.settings
        settings.selectEngine(.openAICompatible)
        settings.setOpenAICompatibleBaseURL("https://api.example.com/v1")
        settings.setClipboardContextEnabled(true)
        settings.setUserName("Maya")
        settings.setSuppressedTriggerPrefixes(["@", "#", "/", ":", "[[", "a,b"])
        settings.setLanguages(["English", "German", "Simplified Chinese", "Portuguese"])
        settings.setRules(["Use British spelling", "Keep it casual"])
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

    private func sources(_ services: SettingsServices, canReadScreen: Bool) -> ContextSources {
        ContextSources(
            settings: services.settings, canReadScreen: canReadScreen, history: services.typingHistoryStore.preferences
        )
    }

    private func sentence(_ services: SettingsServices) -> String {
        text(sources(services, canReadScreen: true).sentence(destination: services.settings.textDestination))
    }

    private func text(_ parts: [SettingsSentencePart]) -> String { parts.map(\.text).joined() }
}
