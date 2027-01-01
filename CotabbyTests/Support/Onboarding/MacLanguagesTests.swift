import XCTest
@testable import Cotabby

@MainActor
final class MacLanguagesTests: XCTestCase {
    func test_languagesKeepTheirOrder() {
        XCTAssertEqual(names("de-DE", "en-US"), ["German", "English"])
        XCTAssertEqual(names("pt-BR"), ["Portuguese"])
    }

    func test_regionsOfOneLanguageCountOnce() {
        XCTAssertEqual(names("en-GB", "en-US", "fr-CA", "fr-FR"), ["English", "French"])
    }

    func test_onlySimplifiedChineseIsInTheCatalog() {
        XCTAssertEqual(names("zh-Hans-CN"), ["Simplified Chinese"])
        XCTAssertEqual(names("zh"), ["Simplified Chinese"])
        XCTAssertEqual(names("zh-Hant-TW", "en"), ["English"])
        XCTAssertEqual(names("zh-HK", "ja"), ["Japanese"])
    }

    func test_unknownLanguagesAreSkippedButSomethingIsLeft() {
        XCTAssertEqual(names("sv-SE", "es"), ["Spanish"])
        XCTAssertEqual(names("sv-SE"), LanguageCatalog.defaultLanguages)
        XCTAssertEqual(names(), LanguageCatalog.defaultLanguages)
        XCTAssertEqual(names("", "not a language"), LanguageCatalog.defaultLanguages)
    }

    func test_englishSurvivesTheLimit() {
        let result = names("de", "fr", "es", "it", "pt", "nl", "ru", "en")
        XCTAssertEqual(result, ["German", "French", "Spanish", "Italian", "Portuguese", "English"])
        XCTAssertEqual(result.count, LanguageCatalog.maxLanguages)
    }

    private func names(_ preferred: String...) -> [String] { MacLanguages.responseLanguages(preferred: preferred) }
}
