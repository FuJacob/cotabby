import XCTest
@testable import Cotabby

@MainActor
final class SetupDoneFactsTests: XCTestCase {
    // MARK: - Titles

    func test_readyIsOnlySaidWhenItIsTrue() {
        XCTAssertEqual(facts(.ready).title, "You're ready. Start typing anywhere")
        for readiness in [SetupReadiness.downloading(percent: 80), .loadingModel, .connecting] {
            XCTAssertEqual(facts(readiness).title, "You're set up. Suggestions start soon")
        }
        for readiness in [
            SetupReadiness.downloadPaused, .turnedOff, .paused, .lowPower, .needsAccessibility, .notSetUp, .trouble("Endpoint error")
        ] {
            XCTAssertFalse(facts(readiness).title.contains("ready"), facts(readiness).title)
            XCTAssertTrue(facts(readiness).visibleFeatures.isEmpty)
        }
    }

    func test_aFailedDownloadDoesNotHideAnEngineThatWorks() {
        let working = facts(.ready, .failed("Offline"))
        XCTAssertEqual(working.title, "You're ready. Start typing anywhere")
        XCTAssertFalse(working.visibleFeatures.isEmpty)
        XCTAssertEqual(working.downloadStatus, "Didn't download")
        XCTAssertEqual(facts(.trouble("Model error"), .downloaded).downloadStatus, "Downloaded")
    }

    func test_withoutAnEngineItSaysWhereToSetOneUp() {
        XCTAssertEqual(facts(.notSetUp).title, "One thing left. Set up an engine")
        XCTAssertTrue(facts(.notSetUp).line.contains("in Settings, under Engine"))
        XCTAssertTrue(facts(.trouble("Endpoint error")).line.hasPrefix("Endpoint error. You can fix it"))
    }

    func test_aHiddenIconIsNotPromised() {
        for readiness in [SetupReadiness.ready, .turnedOff, .paused, .lowPower, .needsAccessibility, .notSetUp, .trouble("x")] {
            var facts = facts(readiness)
            XCTAssertTrue(facts.line.contains("the cat"), facts.line)
            facts.isMenuBarIconVisible = false
            XCTAssertFalse(facts.line.contains("the cat"), facts.line)
        }
    }

    // MARK: - Download

    func test_theDownloadIsDescribed() {
        XCTAssertNil(facts(.ready).downloadStatus)
        XCTAssertNil(facts(.notSetUp, .idle).downloadStatus)
        XCTAssertEqual(facts(.downloading(percent: 80), .downloading(progress: 0.8)).downloadStatus, "Downloading 80%")
        XCTAssertEqual(facts(.downloading(percent: nil), .downloading(progress: nil)).downloadStatus, "Starting download")
        XCTAssertEqual(facts(.downloadPaused, .paused(progress: 0.42)).downloadStatus, "Paused at 42%")
        XCTAssertEqual(facts(.loadingModel, .downloaded).downloadStatus, "Loading")
        XCTAssertEqual(facts(.ready, .downloaded).downloadStatus, "Ready")
        XCTAssertNil(facts(.ready, .downloaded).downloadFraction)
    }

    func test_aFailedDownload() {
        var failed = facts(.downloadFailed, .failed("The network connection was lost."))
        XCTAssertEqual(failed.title, "One thing left. Your model didn't download")
        XCTAssertEqual(failed.line, "The network connection was lost.")
        XCTAssertNil(failed.downloadStatus)
        XCTAssertNil(failed.downloadFraction)
        XCTAssertTrue(failed.visibleFeatures.isEmpty)
        failed.stoppedAt = 0.42
        XCTAssertEqual(failed.downloadStatus, "Stopped at 42%")
        XCTAssertEqual(failed.downloadFraction, 0.42)
    }

    func test_longReasonsAreCutToTheirFirstSentence() {
        XCTAssertEqual(SetupDoneFacts.shortReason("It failed. Try this. Or that."), "It failed.")
        let generic = "The download stopped before it finished."
        XCTAssertEqual(SetupDoneFacts.shortReason("  "), generic)
        XCTAssertEqual(SetupDoneFacts.shortReason(String(repeating: "long ", count: 60)), generic)
    }

    // MARK: - Features

    func test_everyFeatureIsShownByDefault() {
        let settings = TestLifetime.retain(
            SuggestionSettingsModel(configuration: .standard, userDefaults: IsolatedUserDefaults.make())
        )
        let features = SetupDoneFeature.available(
            typos: .init(
                suppressCompletionsOnTypo: settings.suppressCompletionsOnTypo,
                offerTypoCorrections: settings.offerTypoCorrections,
                automaticallyFixTypos: settings.automaticallyFixTypos
            ),
            checksEnglish: settings.isSpellingDictionaryEnabled(.english),
            hasEmoji: settings.isEmojiPickerEnabled, hasMacros: settings.isMacroExpansionEnabled,
            keys: settings.setupTryItKeys
        )
        XCTAssertEqual(features, [.typo(key: "Tab"), .emoji(key: "Tab"), .math(key: "Tab")])
    }

    func test_whatIsOffIsLeftOut() {
        XCTAssertEqual(available(emoji: false, macros: false), [.typo(key: "Tab")])
        XCTAssertEqual(available(checksEnglish: false), [.emoji(key: "Tab"), .math(key: "Tab")])
        XCTAssertEqual(available(notices: false), [.emoji(key: "Tab"), .math(key: "Tab")])
        XCTAssertEqual(available(offers: false), [.emoji(key: "Tab"), .math(key: "Tab")])
        XCTAssertEqual(available(offers: false, fixes: true).first, .typo(key: nil))
    }

    func test_withoutAnAcceptKeyOnlyWhatStillWorksIsShown() {
        let none = SetupTryItKeys(shortcuts: .init(acceptWord: .unbound, acceptEntireSuggestion: .unbound))
        XCTAssertEqual(available(keys: none), [.emoji(key: nil)])
    }

    // MARK: - The examples themselves

    func test_theMathExampleGivesWhatThePageShows() {
        XCTAssertEqual(ArithmeticEvaluator().evaluate("5+5=")?.insertionText, "10")
    }

    // MARK: - Helpers

    private func facts(_ readiness: SetupReadiness, _ download: ModelDownloadState? = nil) -> SetupDoneFacts {
        SetupDoneFacts(readiness: readiness, download: download, modelName: "Everyday", features: [.math(key: "Tab")])
    }

    private func available(
        notices: Bool = true, offers: Bool = true, fixes: Bool = false, checksEnglish: Bool = true,
        emoji: Bool = true, macros: Bool = true, keys: SetupTryItKeys? = nil
    ) -> [SetupDoneFeature] {
        SetupDoneFeature.available(
            typos: .init(suppressCompletionsOnTypo: notices, offerTypoCorrections: offers, automaticallyFixTypos: fixes),
            checksEnglish: checksEnglish, hasEmoji: emoji, hasMacros: macros, keys: keys ?? SetupTryItKeys()
        )
    }

    func test_theLastButtonDoesNotPromiseWhatIsNotSetUp() {
        for (readiness, title) in [
            (SetupReadiness.ready, "Start using Cotabby"), (.downloading(percent: 5), "Start using Cotabby"),
            (.notSetUp, "Done"), (.turnedOff, "Done"), (.downloadPaused, "Done")
        ] {
            XCTAssertEqual(SetupDoneFacts(readiness: readiness, modelName: "Quick").finishTitle, title)
        }
    }
}
