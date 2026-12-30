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
        let table = AppRulesTable(settings: settings, recording: .constant(target), addApp: {})
        try draw(table.frame(width: 602).padding(DesignSpacing.page).background(DesignColor.background), "keys-recording")
    }

    func test_theAddAppSheetDraws() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        try draw(AddAppSheet(settings: settings, running: [slack]), "keys-add-app")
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
