import XCTest
@testable import Cotabby

/// Pins that the Settings key field never carries one provider's key over to another provider.
final class OpenAICompatibleAPIKeyDraftsTests: XCTestCase {
    func test_aSavedKeyIsShownForItsProviderAndIsNotAnEdit() {
        var drafts = OpenAICompatibleAPIKeyDrafts()
        XCTAssertTrue(drafts.needsSavedKey(for: .openAI))
        drafts.setSavedKey("openai-key", for: .openAI)

        XCTAssertEqual(drafts.text(for: .openAI), "openai-key")
        XCTAssertFalse(drafts.needsSavedKey(for: .openAI))
        XCTAssertEqual(drafts.text(for: .groq), "")
        drafts.type("openai-key", for: .openAI)
        XCTAssertNil(drafts.typedKey(for: .openAI), "The field writing its own text back changes nothing")
    }

    func test_typedKeysStayWithTheProviderTheyWereTypedFor() {
        var drafts = OpenAICompatibleAPIKeyDrafts()
        drafts.setSavedKey("openai-key", for: .openAI)
        drafts.type("new-openai-key", for: .openAI)
        drafts.type("groq-key", for: .groq)

        XCTAssertEqual(drafts.typedKey(for: .groq), "groq-key")
        XCTAssertNil(drafts.typedKey(for: .custom))
        XCTAssertEqual(drafts.text(for: .openAI), "new-openai-key", "Comes back with its address")
    }

    func test_anEmptiedFieldIsAnEditButAnUnreadKeyIsNot() {
        var drafts = OpenAICompatibleAPIKeyDrafts()
        XCTAssertEqual(drafts.text(for: .openAI), "")
        XCTAssertNil(drafts.typedKey(for: .openAI), "Connect must not delete a key it could not read")

        drafts.setSavedKey("openai-key", for: .openAI)
        drafts.type("", for: .openAI)
        XCTAssertEqual(drafts.typedKey(for: .openAI), "")

        drafts.commit(nil, for: .openAI)
        XCTAssertNil(drafts.typedKey(for: .openAI))
        XCTAssertEqual(drafts.text(for: .openAI), "")
    }
}
