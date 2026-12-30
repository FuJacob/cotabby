import XCTest
@testable import Cotabby

/// Pins that the Settings key field never carries one server's key, or its error, over to another.
final class OpenAICompatibleAPIKeyDraftsTests: XCTestCase {
    private let openAI = OpenAICompatibleAPIKeyOwner(provider: .openAI, origin: "https://api.openai.com:443")
    private let groq = OpenAICompatibleAPIKeyOwner(provider: .groq, origin: "https://api.groq.com:443")
    private let first = OpenAICompatibleAPIKeyOwner(provider: .custom, origin: "https://first.example.com:443")
    private let second = OpenAICompatibleAPIKeyOwner(provider: .custom, origin: "https://second.example.com:443")
    private let openAIKey = OpenAICompatibleSavedAPIKey(origin: "https://api.openai.com:443", key: "openai-key")

    func test_aSavedKeyIsShownForItsServerAndIsNotAnEdit() {
        var drafts = OpenAICompatibleAPIKeyDrafts()
        XCTAssertTrue(drafts.needsSavedKey(for: .openAI))
        drafts.setSavedKey(openAIKey, for: .openAI)
        drafts.setSavedKey(nil, for: .groq)

        XCTAssertEqual(drafts.text(for: openAI), "openai-key")
        XCTAssertFalse(drafts.needsSavedKey(for: .openAI))
        XCTAssertFalse(drafts.needsSavedKey(for: .groq), "Having no key is an answer too")
        XCTAssertEqual(drafts.text(for: groq), "")
        drafts.type("openai-key", for: openAI)
        XCTAssertNil(drafts.typedKey(for: openAI), "The field writing its own text back changes nothing")
    }

    /// Connect forgets what was read so a key saved elsewhere since (Settings, while onboarding is
    /// open) is seen, but the user's own edit survives.
    func test_forgettingTheSavedKeyRereadsItAndKeepsEdits() {
        var drafts = OpenAICompatibleAPIKeyDrafts()
        drafts.setSavedKey(nil, for: .openAI)
        drafts.type("typed-groq", for: groq)
        XCTAssertEqual(drafts.knownKey(for: openAI), "")

        drafts.forgetSavedKey(for: .openAI)
        XCTAssertTrue(drafts.needsSavedKey(for: .openAI))
        XCTAssertNil(drafts.knownKey(for: openAI), "Unknown until read again")
        drafts.setSavedKey(openAIKey, for: .openAI)
        XCTAssertEqual(drafts.knownKey(for: openAI), "openai-key")

        drafts.forgetSavedKey(for: .groq)
        XCTAssertEqual(drafts.typedKey(for: groq), "typed-groq")
    }

    func test_customServersDoNotShareSavedOrTypedKeys() {
        var drafts = OpenAICompatibleAPIKeyDrafts()
        drafts.setSavedKey(OpenAICompatibleSavedAPIKey(origin: "https://first.example.com:443", key: "first-key"), for: .custom)
        XCTAssertEqual(drafts.text(for: first), "first-key")
        XCTAssertEqual(drafts.text(for: second), "")
        XCTAssertEqual(drafts.text(for: .init(provider: .custom, origin: nil)), "", "A half-typed address has no key")

        drafts.type("second-key", for: second)
        XCTAssertEqual(drafts.typedKey(for: second), "second-key")
        XCTAssertNil(drafts.typedKey(for: first))
        XCTAssertEqual(drafts.text(for: first), "first-key", "Comes back with its address")
    }

    func test_whatWasTypedBesideAnInvalidAddressDoesNotFollowToTheNext() {
        var drafts = OpenAICompatibleAPIKeyDrafts()
        let invalid = OpenAICompatibleAPIKeyOwner(provider: .custom, origin: nil)
        drafts.type("first-key", for: first)
        drafts.type("stray-key", for: invalid)
        drafts.setError("Invalid address", for: invalid)

        drafts.discardUnaddressedEdits()

        XCTAssertNil(drafts.typedKey(for: invalid))
        XCTAssertNil(drafts.error(for: invalid))
        XCTAssertEqual(drafts.typedKey(for: first), "first-key")
    }

    func test_anEmptiedFieldIsAnEditButAnUnreadKeyIsNot() {
        var drafts = OpenAICompatibleAPIKeyDrafts()
        XCTAssertEqual(drafts.text(for: openAI), "")
        XCTAssertNil(drafts.typedKey(for: openAI), "Connect must not delete a key it could not read")

        drafts.setSavedKey(openAIKey, for: .openAI)
        drafts.type("", for: openAI)
        XCTAssertEqual(drafts.typedKey(for: openAI), "")

        drafts.finishEdit(for: openAI)
        XCTAssertNil(drafts.typedKey(for: openAI))
        XCTAssertEqual(drafts.text(for: openAI), "")
        XCTAssertTrue(drafts.needsSavedKey(for: .openAI), "Read again after a change")
    }

    func test_anErrorStaysBesideItsOwnServer() {
        var drafts = OpenAICompatibleAPIKeyDrafts()
        drafts.setSavedKey(openAIKey, for: .openAI)
        drafts.setError("Keychain locked", for: groq)
        XCTAssertNil(drafts.error(for: openAI), "A working provider does not show another one's error")
        XCTAssertEqual(drafts.error(for: groq), "Keychain locked")
        drafts.setSavedKey(nil, for: .groq)
        XCTAssertNil(drafts.error(for: groq))
    }

    func test_savedKeyRecord_roundTripsAndNeedsAServer() {
        XCTAssertEqual(OpenAICompatibleSavedAPIKey(record: openAIKey.record), openAIKey)
        XCTAssertNil(OpenAICompatibleSavedAPIKey(record: "openai-key"), "A key without a server belongs to none")
        XCTAssertNil(openAIKey.key(for: nil))
    }

    func test_knownKey_isNilOnlyWhileTheSavedKeyIsUnread() {
        let owner = OpenAICompatibleAPIKeyOwner(provider: .openAI, origin: "https://api.openai.com")
        var drafts = OpenAICompatibleAPIKeyDrafts()
        XCTAssertNil(drafts.knownKey(for: owner), "Unread is not the same as missing")
        XCTAssertNil(OpenAICompatibleProvider.openAI.profile.apiKeyProblem(drafts.knownKey(for: owner), address: "https://api.openai.com/v1"))

        drafts.setSavedKey(nil, for: .openAI)
        XCTAssertEqual(drafts.knownKey(for: owner), "")
        XCTAssertNotNil(OpenAICompatibleProvider.openAI.profile.apiKeyProblem(drafts.knownKey(for: owner), address: "https://api.openai.com/v1"))

        drafts.type("sk-new", for: owner)
        XCTAssertEqual(drafts.knownKey(for: owner), "sk-new")
    }

    func test_hasUnsavedEdit_onlyWhenConnectWouldChangeTheSavedKey() {
        let owner = OpenAICompatibleAPIKeyOwner(provider: .openAI, origin: "https://api.openai.com:443")
        var drafts = OpenAICompatibleAPIKeyDrafts()
        drafts.setSavedKey(.init(origin: "https://api.openai.com:443", key: "saved"), for: .openAI)
        XCTAssertFalse(drafts.hasUnsavedEdit(for: owner))

        drafts.type("edited", for: owner)
        XCTAssertTrue(drafts.hasUnsavedEdit(for: owner))
        drafts.type("", for: owner)
        XCTAssertTrue(drafts.hasUnsavedEdit(for: owner), "Emptying the field removes the key")
        drafts.type("saved", for: owner)
        XCTAssertFalse(drafts.hasUnsavedEdit(for: owner))
    }
}
