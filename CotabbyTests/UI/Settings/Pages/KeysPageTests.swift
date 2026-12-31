import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class KeysPageTests: XCTestCase {
    private let slack = ApplicationBundleMetadata(bundleIdentifier: "com.tinyspeck.slackmacgap", displayName: "Slack")
    private let arrow = SuggestionShortcutBindingSettings(keyCode: 124, modifiers: [], label: "→")

    // MARK: - Words

    func test_theSentenceCoversEveryCombinationOfKeys() {
        XCTAssertEqual(sentence("Tab", .word, "`", false), "Tab takes one word. ` takes all of it.")
        XCTAssertEqual(sentence("Tab", .phrase, nil, false), "Tab takes a phrase. No key takes all of it.")
        XCTAssertEqual(sentence("Tab", .word, "Tab Tab", true), "Tab takes one word. Tab twice takes all of it.")
        XCTAssertEqual(sentence(nil, .word, nil, false), "No key accepts suggestions.")
    }

    func test_theFormFieldsNoteSaysWhenTheSettingDoesNothing() {
        XCTAssertNil(KeysWording.formFieldsNote(acceptIsTab: true, isDoubleTap: false))
        XCTAssertNotNil(KeysWording.formFieldsNote(acceptIsTab: true, isDoubleTap: true))
        XCTAssertNotNil(KeysWording.formFieldsNote(acceptIsTab: false, isDoubleTap: false))
    }

    func test_theGhosttyNoteAlwaysKeepsTheWarning() throws {
        // Nil leaves the row's own note in place.
        XCTAssertNil(KeysWording.ghosttyNote(isOn: false, canReadScreen: true))
        let warning = try XCTUnwrap(SettingsItem.suggestInGhostty.row.note)
        for canReadScreen in [true, false] {
            let note = try XCTUnwrap(KeysWording.ghosttyNote(isOn: true, canReadScreen: canReadScreen))
            XCTAssertTrue(note.hasPrefix(warning), note)
        }
    }

    func test_aConflictNamesTheRowItIsOn() {
        for action in ShortcutAction.allCases {
            XCTAssertEqual(
                KeysWording.rowName(forConflict: action.displayName), "\"\(action.settingsItem.row.title)\""
            )
        }
        XCTAssertEqual(KeysWording.rowName(forConflict: "Something new"), "Something new")
    }

    // MARK: - Apps

    func test_anAppInBothListsIsOneRow() {
        let rows = AppRule.joined(
            disabled: [
                DisabledApplicationRule(bundleIdentifier: "b", displayName: "beta"),
                DisabledApplicationRule(bundleIdentifier: "a", displayName: "Alpha")
            ],
            overrides: [
                PerAppShortcutOverride(bundleIdentifier: "c", displayName: "Gamma"),
                PerAppShortcutOverride(bundleIdentifier: "b", displayName: "beta", acceptance: arrow)
            ]
        )
        XCTAssertEqual(rows.map(\.name), ["Alpha", "beta", "Gamma"])
        XCTAssertEqual(rows.map(\.isOff), [true, true, false])
        XCTAssertEqual(rows[1].acceptKey, arrow)
    }

    func test_turningAnAppBackOnKeepsItsRow() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        settings.disableApplication(bundleIdentifier: slack.bundleIdentifier, displayName: slack.displayName)
        settings.setSuggests(true, in: try XCTUnwrap(settings.appRules.first))
        XCTAssertFalse(settings.isApplicationDisabled(bundleIdentifier: slack.bundleIdentifier))
        XCTAssertEqual(settings.appRules.map(\.isOff), [false])

        settings.setSuggests(false, in: try XCTUnwrap(settings.appRules.first))
        XCTAssertTrue(settings.isApplicationDisabled(bundleIdentifier: slack.bundleIdentifier))
        settings.removeAppRule(try XCTUnwrap(settings.appRules.first))
        XCTAssertTrue(settings.appRules.isEmpty)
        XCTAssertFalse(settings.isApplicationDisabled(bundleIdentifier: slack.bundleIdentifier))
    }

    func test_anAppsKeyCanBeSetTurnedOffAndInheritedAgain() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        settings.addPerAppShortcutApp(bundleIdentifier: slack.bundleIdentifier, displayName: slack.displayName)
        for slot in [AppKeySlot.accept, .acceptAll] {
            func choice() throws -> AppKeyChoice {
                let rule = try XCTUnwrap(settings.appRules.first)
                return AppKeyChoice(slot == .accept ? rule.acceptKey : rule.acceptAllKey)
            }
            XCTAssertEqual(try choice(), .same)
            settings.setKey(arrow, for: slot, in: try XCTUnwrap(settings.appRules.first))
            XCTAssertEqual(try choice(), .key("→"))
            settings.setKey(.unbound, for: slot, in: try XCTUnwrap(settings.appRules.first))
            XCTAssertEqual(try choice(), .noKey)
            settings.setKey(nil, for: slot, in: try XCTUnwrap(settings.appRules.first))
            XCTAssertEqual(try choice(), .same)
        }
    }

    func test_runningAppsAreListedOnceByName() {
        let notes = ApplicationBundleMetadata(bundleIdentifier: "com.apple.Notes", displayName: "Notes")
        XCTAssertEqual(InstalledApps.sortedOnce([slack, notes, slack]), [notes, slack])
        let beta = ApplicationBundleMetadata(bundleIdentifier: "com.example.beta", displayName: slack.displayName)
        XCTAssertEqual(InstalledApps.label(for: notes, among: [notes, slack, beta]), notes.displayName)
        XCTAssertEqual(
            InstalledApps.label(for: beta, among: [notes, slack, beta]), "\(slack.displayName) (com.example.beta)"
        )
    }

    func test_onlyAppsThatAreNotInTheListCanBeAdded() {
        let notes = ApplicationBundleMetadata(bundleIdentifier: "com.apple.Notes", displayName: "Notes")
        let rules = AppRule.joined(
            disabled: [DisabledApplicationRule(bundleIdentifier: slack.bundleIdentifier, displayName: "Slack")], overrides: []
        )
        XCTAssertEqual(AppRule.unlisted([notes, slack], in: rules), [notes])
        XCTAssertFalse(InstalledApps.running().contains { $0.bundleIdentifier == Bundle.main.bundleIdentifier })
    }

    /// Removing an app never turns on what is off for privacy, so the question must not promise suggestions.
    func test_removingATerminalPromisesNothing() throws {
        func note(_ identifier: String, _ suggestsInGhostty: Bool, canReadScreen: Bool = true) -> String {
            KeysWording.removalNote(
                bundleIdentifier: identifier, suggestsInGhostty: suggestsInGhostty, canReadScreen: canReadScreen
            )
        }
        let promise = note(slack.bundleIdentifier, false)
        XCTAssertTrue(promise.hasPrefix("Cotabby will suggest there"), promise)
        XCTAssertEqual(note(TerminalAppDetector.ghosttyBundleIdentifier, true), promise)
        XCTAssertTrue(note(TerminalAppDetector.ghosttyBundleIdentifier, false).contains("Suggest in Ghostty"))
        // Its cursor is found in pictures of the window, so the switch alone is not enough.
        let blind = note(TerminalAppDetector.ghosttyBundleIdentifier, true, canReadScreen: false)
        XCTAssertTrue(blind.contains("Screen Recording"), blind)
        XCTAssertEqual(note(slack.bundleIdentifier, false, canReadScreen: false), promise)
        XCTAssertNotEqual(note("com.apple.Terminal", true), promise)

        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        settings.disableApplication(bundleIdentifier: TerminalAppDetector.ghosttyBundleIdentifier, displayName: "Ghostty")
        settings.removeAppRule(try XCTUnwrap(settings.appRules.first))
        XCTAssertTrue(settings.appRules.isEmpty)
        XCTAssertFalse(settings.suggests(inApplication: TerminalAppDetector.ghosttyBundleIdentifier))
    }

    // MARK: - Recording

    /// The menu bar can take an app out of the list while its key is being recorded, and put it back later.
    func test_aRecorderThatLeftTheScreenDoesNotStartAgain() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        settings.disableApplication(bundleIdentifier: slack.bundleIdentifier, displayName: slack.displayName)
        let recording = TestLifetime.retain(RecordingBox())
        recording.target = KeyRecordingTarget(action: .acceptWord, bundleIdentifier: slack.bundleIdentifier)
        let window = host(RecordingTable(settings: settings, recording: recording))
        XCTAssertNotNil(recording.target)

        settings.removeDisabledApplication(bundleIdentifier: slack.bundleIdentifier)
        settle(window)
        settings.disableApplication(bundleIdentifier: slack.bundleIdentifier, displayName: slack.displayName)
        settle(window)
        XCTAssertNil(recording.target)
    }

    /// The first recorder ends as it leaves the screen, which must not end the one that replaced it.
    func test_switchingToAnAppsOtherKeyKeepsRecording() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        settings.disableApplication(bundleIdentifier: slack.bundleIdentifier, displayName: slack.displayName)
        let recording = TestLifetime.retain(RecordingBox())
        recording.target = KeyRecordingTarget(action: .acceptWord, bundleIdentifier: slack.bundleIdentifier)
        let window = host(RecordingTable(settings: settings, recording: recording))

        let other = KeyRecordingTarget(action: .acceptEntireSuggestion, bundleIdentifier: slack.bundleIdentifier)
        recording.target = other
        settle(window)
        XCTAssertEqual(recording.target, other)

        // The window outlives this test, and a recorder left in it would take the keys of later ones.
        recording.target = nil
        settle(window)
    }

    /// A recorder takes every key press in the app, so one left behind would turn a search for "color" into
    /// an accept key of "c".
    func test_goingToTheSearchFieldEndsARecording() throws {
        for isSearching in [false, true] {
            let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
            let page = TestLifetime.retain(SearchedPage())
            let window = host(RecordingPage(services: services, page: page))
            page.isSearching = isSearching
            settle(window)
            NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                // For no window, so nothing beeps when no recorder takes it.
                windowNumber: 0, context: nil,
                characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8
            )))
            settle(window)
            XCTAssertEqual(services.settings.acceptanceKeyCode, isSearching ? 48 : 8)
        }
    }

    private func settle(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func host(_ view: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 674, height: 640), styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        settle(window)
        return TestLifetime.retain(window)
    }

    // MARK: - Drawing

    func test_thePageDraws() throws {
        let plain = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let filled = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        fill(filled.settings)
        let noKeys = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        noKeys.settings.clearAcceptanceKey()
        noKeys.settings.clearFullAcceptanceKey()
        for (name, services) in [("default", plain), ("filled", filled), ("no-keys", noKeys)] {
            let page = KeysPage(services: services).frame(width: 674, height: 760).background(DesignColor.background)
            try draw(page, "keys-\(name)")
        }
    }

    func test_recordingAKeyDraws() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        fill(settings)
        let target = KeyRecordingTarget(action: .acceptWord, bundleIdentifier: slack.bundleIdentifier)
        let table = AppRulesTable(settings: settings, canReadScreen: true, recording: .constant(target))
        try draw(table.frame(width: 602).padding(DesignSpacing.page).background(DesignColor.background), "keys-recording")
    }

    private func fill(_ settings: SuggestionSettingsModel) {
        settings.setDoubleTapFullAcceptance()
        settings.setAcceptanceGranularity(.phrase)
        settings.setGlobalToggleKey(keyCode: 17, modifiers: [.command, .shift], label: "⇧⌘T")
        settings.setSuggestInGhostty(true)
        settings.addPerAppShortcutApp(bundleIdentifier: slack.bundleIdentifier, displayName: slack.displayName)
        settings.setPerAppAcceptKey(
            bundleIdentifier: "com.microsoft.VSCode", displayName: "Visual Studio Code",
            keyCode: arrow.keyCode, modifiers: arrow.modifiers, label: arrow.label
        )
        settings.disableApplication(bundleIdentifier: "com.runningwithcrayons.Alfred", displayName: "Alfred")
    }

    private func draw(_ view: some View, _ name: String) throws {
        for dark in [true, false] {
            let image = try ViewSnapshot.capture(view, dark: dark, name: "settings-\(name)")
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5, name)
        }
    }

    private func sentence(
        _ accept: String?, _ granularity: AcceptanceGranularity, _ acceptAll: String?, _ isDoubleTap: Bool
    ) -> String {
        KeysWording.sentence(accept: accept, takes: granularity, acceptAll: acceptAll, isDoubleTap: isDoubleTap)
            .map(\.text).joined()
    }
}

/// Stands in for the page, which holds the one key being recorded.
private final class RecordingBox: ObservableObject {
    @Published var target: KeyRecordingTarget?
}

private struct RecordingTable: View {
    let settings: SuggestionSettingsModel
    @ObservedObject var recording: RecordingBox

    var body: some View {
        AppRulesTable(settings: settings, canReadScreen: true, recording: $recording.target).frame(width: 602, height: 400)
    }
}

/// Stands in for the window, which tells the page when the search field has the keyboard.
private final class SearchedPage: ObservableObject {
    @Published var isSearching = false
}

private struct RecordingPage: View {
    let services: SettingsServices
    @ObservedObject var page: SearchedPage

    var body: some View {
        KeysPage(services: services, recording: KeyRecordingTarget(action: .acceptWord))
            .environment(\.isSearchingSettings, page.isSearching)
    }
}
