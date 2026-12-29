import CryptoKit
import XCTest
@testable import Cotabby

/// Keeps vault keys in memory so tests never touch the developer's login Keychain.
private final class InMemoryKeyStore: TypingHistoryKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var key: SymmetricKey?
    private var deletionFails = false

    var hasKey: Bool { lock.withLock { key != nil } }

    /// Makes `deleteKey()` fail, the way a locked or denied Keychain would.
    func setDeletionFails(_ fails: Bool) { lock.withLock { deletionFails = fails } }

    func existingKey() throws -> SymmetricKey? { lock.withLock { key } }
    func createKey() throws -> SymmetricKey {
        lock.withLock {
            let created = SymmetricKey(size: .bits256)
            key = created
            return created
        }
    }
    func deleteKey() throws {
        try lock.withLock {
            if deletionFails { throw TypingHistoryVault.VaultError.keychain(errSecInteractionNotAllowed) }
            key = nil
        }
    }
}

/// Holds the first key lookup, which happens inside the first archive write, until released, so a
/// test can quit while a background save is still writing. Counts lookups, one per write.
private final class GatedKeyStore: TypingHistoryKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var key: SymmetricKey?
    private var lookups = 0
    private var holding = false

    var keyLookups: Int { lock.withLock { lookups } }
    var isHoldingAWrite: Bool { lock.withLock { holding } }
    func release() { gate.signal() }

    func existingKey() throws -> SymmetricKey? {
        let isFirst = lock.withLock {
            lookups += 1
            holding = lookups == 1
            return holding
        }
        if isFirst {
            gate.wait()
            lock.withLock { holding = false }
        }
        return lock.withLock { key }
    }
    func createKey() throws -> SymmetricKey {
        lock.withLock {
            let created = SymmetricKey(size: .bits256)
            key = created
            return created
        }
    }
    func deleteKey() throws { lock.withLock { key = nil } }
}

@MainActor
final class TypingHistoryStoreTests: XCTestCase {

    private var directory: URL!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("typing-history-\(UUID().uuidString)")
        defaults = IsolatedUserDefaults.make()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makeVault(keyStore: InMemoryKeyStore = InMemoryKeyStore()) -> TypingHistoryVault {
        TypingHistoryVault(fileURL: directory.appendingPathComponent("TypingHistory.sealed"), keyStore: keyStore)
    }

    private func makeStore(vault: TypingHistoryVault? = nil) -> TypingHistoryStore {
        TestLifetime.retain(TypingHistoryStore(vault: vault ?? makeVault(), userDefaults: defaults, loadsArchive: false))
    }

    private func writeExport(_ rows: [[String: Any]]) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("user_inputs.json")
        try JSONSerialization.data(withJSONObject: rows).write(to: url)
        return url
    }

    private func signOffRows(count: Int) -> [[String: Any]] {
        (0..<count).map { index in
            ["appBundleIdentifier": "com.microsoft.Outlook",
             "textUpToCursor": "Topic \(index): the Contoso POC with Sentinel is going well.\nThanks!\nBest regards, Robin"]
        }
    }

    // MARK: - Vault

    func test_vaultRoundTripsAndTheFileHoldsNoPlaintext() throws {
        let vault = makeVault()
        let record = TypingHistoryRecord(
            id: UUID(), bundleIdentifier: "com.apple.mail", domain: nil, createdAt: Date(), updatedAt: Date(),
            text: "A very private sentence about the Contoso POC.", source: .recorded
        )

        try vault.save([record])

        XCTAssertEqual(try vault.load(), [record])
        let bytes = try Data(contentsOf: vault.fileURL)
        XCTAssertNil(bytes.range(of: Data("private sentence".utf8)))
    }

    func test_vaultWithoutItsKeyReportsCorruptionInsteadOfEmpty() throws {
        let keyStore = InMemoryKeyStore()
        let vault = makeVault(keyStore: keyStore)
        try vault.save([])
        try keyStore.deleteKey()

        XCTAssertThrowsError(try vault.load())
    }

    // MARK: - Preferences

    func test_preferencesDefaultOffAndPersist() {
        let store = makeStore()
        XCTAssertEqual(store.preferences, .defaults)

        store.setUsingHistory(true)
        store.setRecording(true)
        store.setExcluded("net.whatsapp.WhatsApp", excluded: true)

        let reloaded = makeStore()
        XCTAssertTrue(reloaded.preferences.isUsingHistory)
        XCTAssertTrue(reloaded.preferences.isRecording)
        XCTAssertEqual(reloaded.preferences.excludedBundleIdentifiers, ["net.whatsapp.WhatsApp"])
    }

    // MARK: - Import and use

    func test_importMakesHistoryUsableAndReimportAddsNothing() async throws {
        let store = makeStore()
        store.setUsingHistory(true)
        let url = try writeExport(signOffRows(count: 6))

        await store.importCotypistExport(from: url)
        XCTAssertEqual(store.recordCount, 6)
        await store.importCotypistExport(from: url)
        XCTAssertEqual(store.recordCount, 6)
        XCTAssertEqual(store.importState, .finished("Imported 0 entries (6 were already in your history)."))

        let request = CotabbyTestFixtures.suggestionRequest(precedingText: "Thanks!\nBest regards, ")
        await waitUntil { store.phraseContinuation(for: request, engine: .appleIntelligence) != nil }
        XCTAssertEqual(store.phraseContinuation(for: request, engine: .appleIntelligence), "Robin")

        let context = CotabbyTestFixtures.focusedInputContext(
            bundleIdentifier: "com.microsoft.Outlook",
            precedingText: "Topic update: the Contoso POC with Sentinel is going well, the connectors look fine and stable today "
        )
        XCTAssertFalse(store.historyExamples(for: context, engine: .llamaOpenSource).isEmpty)
    }

    func test_historyIsNeverOfferedToTheEndpointOrWhenTurnedOff() async throws {
        let store = makeStore()
        store.setUsingHistory(true)
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 6)))
        let request = CotabbyTestFixtures.suggestionRequest(precedingText: "Thanks!\nBest regards, ")
        await waitUntil { store.phraseContinuation(for: request, engine: .appleIntelligence) != nil }
        let context = CotabbyTestFixtures.focusedInputContext(
            bundleIdentifier: "com.microsoft.Outlook",
            precedingText: "Topic update: the Contoso POC with Sentinel is going well, the connectors look fine and stable today "
        )

        XCTAssertNil(store.phraseContinuation(for: request, engine: .openAICompatible))
        XCTAssertEqual(store.historyExamples(for: context, engine: .openAICompatible), [])

        store.setUsingHistory(false)
        XCTAssertNil(store.phraseContinuation(for: request, engine: .appleIntelligence))
        XCTAssertEqual(store.historyExamples(for: context, engine: .llamaOpenSource), [])
    }

    func test_importPersistsEncryptedAndReloads() async throws {
        let vault = makeVault()
        let store = makeStore(vault: vault)
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 3)))
        store.flush()

        let reloaded = makeStore(vault: vault)
        await reloaded.loadArchive()
        XCTAssertEqual(reloaded.recordCount, 3)
    }

    func test_unrecognizedFileReportsAnErrorAndAddsNothing() async throws {
        let store = makeStore()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("other.json")
        try Data("{\"x\":1}".utf8).write(to: url)

        await store.importCotypistExport(from: url)

        XCTAssertEqual(store.recordCount, 0)
        XCTAssertEqual(
            store.notice?.text,
            try XCTUnwrap(CotypistExportImporter.ImportError.unrecognizedFormat.errorDescription)
        )
    }

    // MARK: - Recording

    private func focus(_ text: String, element: String = "field", app: String = "com.apple.mail", isSecure: Bool = false) -> FocusSnapshot {
        let input = CotabbyTestFixtures.focusedInputSnapshot(
            bundleIdentifier: app, elementIdentifier: element, precedingText: text, isSecure: isSecure
        )
        return FocusSnapshot(applicationName: "Mail", bundleIdentifier: app, capability: .supported, context: input)
    }

    func test_recordingCapturesAFieldOnceFocusMovesOn() {
        let store = makeStore()
        store.setRecording(true)

        store.observe(focus("Hi Marcel, the Contoso POC")) { true }
        store.observe(focus("Hi Marcel, the Contoso POC is ready for review.")) { true }
        XCTAssertEqual(store.recordCount, 0, "The field being typed in is not committed yet")

        store.observe(focus("", element: "other")) { true }
        XCTAssertEqual(store.recordCount, 1)
    }

    /// Leaving a field asks for a debounced rebuild rather than an immediate one; after a burst of
    /// field switches the recorded writing still becomes searchable once the debounce passes.
    func test_aBurstOfRecordedFieldsBecomesSearchableAfterTheDebounce() async {
        let store = TestLifetime.retain(TypingHistoryStore(
            vault: makeVault(), userDefaults: defaults, loadsArchive: false, rebuildDebounce: .milliseconds(100)
        ))
        store.setUsingHistory(true)
        store.setRecording(true)
        for field in 0..<6 {
            store.observe(focus(
                "Topic \(field): the pilot with Sentinel is going well.\nThanks!\nBest regards, Alex", element: "field-\(field)"
            )) { true }
        }
        store.observe(focus("", element: "elsewhere")) { true }
        XCTAssertEqual(store.recordCount, 6)

        let request = CotabbyTestFixtures.suggestionRequest(precedingText: "Thanks!\nBest regards, ")
        XCTAssertNil(store.phraseContinuation(for: request, engine: .appleIntelligence), "Not rebuilt before the debounce")
        await waitUntil { store.phraseContinuation(for: request, engine: .appleIntelligence) != nil }
        XCTAssertEqual(store.phraseContinuation(for: request, engine: .appleIntelligence), "Alex")
    }

    /// Once a full build exists, leaving a field patches it instead of rebuilding everything: the
    /// new writing becomes searchable even though the full-build debounce never ends in this test.
    func test_afterTheFirstBuildNewWritingIsPatchedInWithoutAFullRebuild() async throws {
        let store = TestLifetime.retain(TypingHistoryStore(
            vault: makeVault(), userDefaults: defaults, loadsArchive: false, rebuildDebounce: .seconds(600)
        ))
        store.setUsingHistory(true)
        store.setRecording(true)
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 6)))
        let signOff = CotabbyTestFixtures.suggestionRequest(precedingText: "Thanks!\nBest regards, ")
        await waitUntil { store.phraseContinuation(for: signOff, engine: .appleIntelligence) != nil }

        for field in 0..<4 {
            store.observe(focus("Note \(field). Ping me before the Lisbon offsite starts.", element: "note-\(field)")) { true }
        }
        store.observe(focus("", element: "elsewhere")) { true }

        let request = CotabbyTestFixtures.suggestionRequest(precedingText: "Sure. Ping me before the ")
        await waitUntil { store.phraseContinuation(for: request, engine: .appleIntelligence) != nil }
        XCTAssertEqual(store.phraseContinuation(for: request, engine: .appleIntelligence), "Lisbon offsite starts.")
        XCTAssertEqual(store.phraseContinuation(for: signOff, engine: .appleIntelligence), "Robin", "The full build still answers")
    }

    /// Excluding an app while typing in a field it already recorded takes that writing out of
    /// search before `setExcluded` returns, not after a background patch or rebuild.
    func test_excludingAnAppRemovesItsResumedFieldFromSearchAtOnce() async throws {
        let store = TestLifetime.retain(TypingHistoryStore(
            vault: makeVault(), userDefaults: defaults, loadsArchive: false, rebuildDebounce: .seconds(600)
        ))
        store.setUsingHistory(true)
        store.setRecording(true)
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 6)))
        let signOff = CotabbyTestFixtures.suggestionRequest(precedingText: "Thanks!\nBest regards, ")
        await waitUntil { store.phraseContinuation(for: signOff, engine: .appleIntelligence) != nil }

        for field in 0..<3 {
            store.observe(focus("Note \(field). Ping me before the Lisbon offsite starts.", element: "note-\(field)")) { true }
        }
        store.observe(focus("", element: "elsewhere")) { true }
        let request = CotabbyTestFixtures.suggestionRequest(precedingText: "Sure. Ping me before the ")
        await waitUntil { store.phraseContinuation(for: request, engine: .appleIntelligence) != nil }

        // Back in the first note, then its app is excluded: two of three records are left.
        store.observe(focus("Note 0. Ping me before the Lisbon offsite starts.", element: "note-0")) { true }
        store.setExcluded("com.apple.mail", excluded: true)
        XCTAssertEqual(store.recordCount, 8)
        XCTAssertNil(store.phraseContinuation(for: request, engine: .appleIntelligence))
    }

    // MARK: - Removed writing leaves search

    /// A store whose first full build has landed with sign-offs in it, and three notes patched in
    /// over that build. The sign-offs are dated later than the notes, so a full history drops the
    /// notes first. `rebuildDebounce` is far longer than a test, so only a patch or a build the
    /// store starts at once can change what search answers.
    private func makeStoreOfferingThreeNotes(
        vault: TypingHistoryVault? = nil,
        saveDelayNanoseconds: UInt64 = 600_000_000_000,
        recordCapacity: Int = TypingHistoryStore.maximumRecords
    ) async throws -> TypingHistoryStore {
        let store = TestLifetime.retain(TypingHistoryStore(
            vault: vault ?? makeVault(), userDefaults: defaults, loadsArchive: false,
            saveDelayNanoseconds: saveDelayNanoseconds, rebuildDebounce: .seconds(600), recordCapacity: recordCapacity
        ))
        store.setUsingHistory(true)
        store.setRecording(true)
        await store.importCotypistExport(from: try writeExport(laterRows(signOffRows(count: 6))))
        await waitUntil { self.phrase(store, after: "Thanks!\nBest regards, ") != nil }
        for note in 0..<3 {
            store.observe(focus("Note \(note). Ping me before the Lisbon offsite starts.", element: "note-\(note)")) { true }
        }
        store.observe(focus("", element: "elsewhere")) { true }
        await waitUntil { self.phrase(store, after: "Sure. Ping me before the ") != nil }
        XCTAssertEqual(phrase(store, after: "Sure. Ping me before the "), "Lisbon offsite starts.")
        XCTAssertFalse(noteExamples(store).isEmpty)
        return store
    }

    private func laterRows(_ rows: [[String: Any]]) -> [[String: Any]] {
        rows.map { $0.merging(["createdAt": "2099-01-01 00:00:00"]) { _, later in later } }
    }

    private func phrase(_ store: TypingHistoryStore, after text: String) -> String? {
        store.phraseContinuation(for: CotabbyTestFixtures.suggestionRequest(precedingText: text), engine: .appleIntelligence)
    }

    /// The past notes search would put in a prompt about the same thing.
    private func noteExamples(_ store: TypingHistoryStore) -> [String] {
        store.historyExamples(for: CotabbyTestFixtures.focusedInputContext(
            bundleIdentifier: "com.apple.mail",
            precedingText: "Note to ping me before the Lisbon offsite starts in "
        ), engine: .llamaOpenSource).filter { $0.contains("Lisbon") }
    }

    /// An import into a full history can trim the very record being typed in. Excluding its app
    /// then finds nothing left to remove from the records, but search still holds the text.
    func test_excludingAnAppClearsItsFieldFromSearchEvenWhenAnImportAlreadyTrimmedIt() async throws {
        let store = try await makeStoreOfferingThreeNotes(recordCapacity: 10)
        store.observe(focus("Note 0. Ping me before the Lisbon offsite starts.", element: "note-0")) { true }

        // Nine records plus four newer ones is three too many: the three notes go.
        let errands = (0..<4).map { ["textUpToCursor": "Errand \($0). Remember to water the balcony plants tonight."] }
        await store.importCotypistExport(from: try writeExport(laterRows(errands)))
        XCTAssertEqual(store.recordCount, 10, "The cap holds")
        XCTAssertNotNil(phrase(store, after: "Sure. Ping me before the "), "The import's full build is still running")

        store.setExcluded("com.apple.mail", excluded: true)
        XCTAssertNil(phrase(store, after: "Sure. Ping me before the "))
        XCTAssertEqual(noteExamples(store), [])

        // The build that was in flight is discarded; the one that replaces it brings the import in.
        await waitUntil { self.phrase(store, after: "Sure. Remember to water ") != nil }
        XCTAssertNotNil(phrase(store, after: "Sure. Remember to water "))
        XCTAssertNil(phrase(store, after: "Sure. Ping me before the "))
        XCTAssertEqual(noteExamples(store), [])
    }

    /// Deleting a stored field's text down to nothing removes its record, and with it everything
    /// search knew from it, before the store returns. The rest of the history then comes back.
    func test_emptyingAStoredFieldTakesItOutOfSearchAtOnce() async throws {
        let store = try await makeStoreOfferingThreeNotes()

        for text in ["Note 0. Ping me before the Lisbon offsite starts.", "Note 0. Ping me before the", "Note 0. Ping me"] {
            store.observe(focus(text, element: "note-0")) { true }
        }
        store.observe(focus("", element: "elsewhere")) { true }

        XCTAssertEqual(store.recordCount, 8)
        XCTAssertNil(phrase(store, after: "Sure. Ping me before the "))
        XCTAssertEqual(noteExamples(store), [])
        await waitUntil { self.phrase(store, after: "Thanks!\nBest regards, ") != nil }
        XCTAssertEqual(phrase(store, after: "Thanks!\nBest regards, "), "Robin")
        XCTAssertNil(phrase(store, after: "Sure. Ping me before the "), "Two notes are left, three are needed")
        XCTAssertFalse(noteExamples(store).contains { $0.contains("Note 0") })
    }

    /// A background save commits the field being typed in, so nothing is left to commit when focus
    /// leaves it. The edit still has to replace the older version search answers from.
    func test_anEditSavedInTheBackgroundReachesSearchOnceTheFieldIsLeft() async throws {
        let vault = makeVault()
        let store = try await makeStoreOfferingThreeNotes(vault: vault, saveDelayNanoseconds: 50_000_000)

        store.observe(focus("Note 0. Ping me before the Lisbon offsite starts.", element: "note-0")) { true }
        store.observe(focus("Note 0. Ping me before the team offsite starts.", element: "note-0")) { true }
        await waitUntil { (try? vault.load())?.contains { $0.text.contains("team offsite") } == true }
        XCTAssertNotNil(phrase(store, after: "Sure. Ping me before the "), "Not left yet")

        store.observe(focus("", element: "elsewhere")) { true }
        await waitUntil { self.phrase(store, after: "Sure. Ping me before the ") == nil }
        XCTAssertNil(phrase(store, after: "Sure. Ping me before the "))
    }

    /// Delete All with a full build in flight over patched notes: nothing comes back when that build
    /// ends. The later import can only become searchable after it has.
    func test_deleteAllDiscardsTheBuildInFlight() async throws {
        let store = try await makeStoreOfferingThreeNotes()
        await store.importCotypistExport(from: try writeExport(
            (0..<4).map { ["textUpToCursor": "Errand \($0). Remember to water the balcony plants tonight."] }
        ))

        store.deleteAll()
        XCTAssertNil(phrase(store, after: "Sure. Ping me before the "))
        XCTAssertEqual(noteExamples(store), [])

        await store.importCotypistExport(from: try writeExport(signOffRows(count: 6)))
        await waitUntil { self.phrase(store, after: "Thanks!\nBest regards, ") != nil }
        XCTAssertEqual(phrase(store, after: "Thanks!\nBest regards, "), "Robin")
        XCTAssertNil(phrase(store, after: "Sure. Ping me before the "))
        XCTAssertNil(phrase(store, after: "Sure. Remember to water "))
        XCTAssertEqual(noteExamples(store), [])
    }

    func test_recordingSkipsSecureFieldsExcludedAppsAndDisallowedContexts() {
        let store = makeStore()
        store.setRecording(true)
        store.setExcluded("net.whatsapp.WhatsApp", excluded: true)

        store.observe(focus("correct horse battery staple password", isSecure: true)) { true }
        store.observe(focus("", element: "x")) { true }
        store.observe(focus("a long private chat message in WhatsApp", app: "net.whatsapp.WhatsApp")) { true }
        store.observe(focus("", element: "y")) { true }
        store.observe(focus("text typed while Cotabby is paused for now")) { false }
        store.observe(focus("", element: "z")) { true }

        XCTAssertEqual(store.recordCount, 0)
    }

    func test_recordingOffRecordsNothing() {
        let store = makeStore()

        store.observe(focus("Hi Marcel, the Contoso POC is ready for review.")) { true }
        store.observe(focus("", element: "other")) { true }

        XCTAssertEqual(store.recordCount, 0)
    }

    func test_aFieldThatBlinksUnsupportedResumesTheSameRecord() {
        let store = makeStore()
        store.setRecording(true)
        let unsupported = FocusSnapshot(applicationName: "Mail", bundleIdentifier: "com.apple.mail", capability: .unsupported("blip"), context: nil)

        store.observe(focus("Hi Marcel, the Contoso POC is ready")) { true }
        store.observe(unsupported) { true }
        store.observe(focus("Hi Marcel, the Contoso POC is ready for review.")) { true }
        store.observe(focus("", element: "other")) { true }

        XCTAssertEqual(store.recordCount, 1)
    }

    func test_deleteAllRemovesRecordsAndTheFile() async throws {
        let vault = makeVault()
        let store = makeStore(vault: vault)
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 3)))
        store.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.fileURL.path))

        store.deleteAll()

        XCTAssertEqual(store.recordCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.fileURL.path))
    }

    func test_deleteAllAlsoClearsTheDebugArtifacts() async throws {
        // Debug logs and captures can hold the same typing, so Delete All removes them too.
        var artifactDeletions = 0
        let store = TestLifetime.retain(TypingHistoryStore(
            vault: makeVault(), userDefaults: defaults, loadsArchive: false,
            deletesDebugArtifacts: { artifactDeletions += 1 }
        ))
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 3)))

        store.deleteAll()

        XCTAssertEqual(artifactDeletions, 1)
        XCTAssertEqual(store.recordCount, 0)
    }

    func test_aFailedDeleteAllStillClearsTheDebugArtifacts() async throws {
        let keyStore = InMemoryKeyStore()
        var artifactDeletions = 0
        let store = TestLifetime.retain(TypingHistoryStore(
            vault: makeVault(keyStore: keyStore), userDefaults: defaults, loadsArchive: false,
            deletesDebugArtifacts: { artifactDeletions += 1 }
        ))
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 3)))
        store.flush()
        keyStore.setDeletionFails(true)

        store.deleteAll()

        XCTAssertNotNil(store.deletionError)
        XCTAssertEqual(artifactDeletions, 1, "A Keychain failure is no reason to keep the debug copies")
    }

    // MARK: - Review fixes

    func test_aSaveCapturedBeforeDeleteAllIsNeverWritten() throws {
        let vault = makeVault()
        let writer = TypingHistoryWriter(vault: vault)
        let record = TypingHistoryRecord(
            id: UUID(), bundleIdentifier: "com.apple.mail", domain: nil, createdAt: Date(), updatedAt: Date(),
            text: "Deleted history must stay deleted.", source: .recorded
        )

        try writer.destroy(generation: 1)
        try writer.save([record], generation: 0, sequence: 1)

        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.fileURL.path))
    }

    func test_anOlderSnapshotCannotOverwriteANewerOne() throws {
        let vault = makeVault()
        let writer = TypingHistoryWriter(vault: vault)
        func record(_ text: String) -> TypingHistoryRecord {
            TypingHistoryRecord(id: UUID(), bundleIdentifier: "a", domain: nil, createdAt: Date(), updatedAt: Date(),
                                text: text, source: .recorded)
        }

        try writer.save([record("newer snapshot text")], generation: 0, sequence: 2)
        try writer.save([record("older snapshot text")], generation: 0, sequence: 1)

        XCTAssertEqual(try vault.load().map(\.text), ["newer snapshot text"])
    }

    private func focus(_ text: String, element: String, sequence: UInt64, app: String = "com.apple.mail",
                       isIntegratedTerminal: Bool = false, windowTitle: String? = nil) -> FocusSnapshot {
        let input = CotabbyTestFixtures.focusedInputSnapshot(
            bundleIdentifier: app, elementIdentifier: element, precedingText: text,
            isIntegratedTerminal: isIntegratedTerminal, focusChangeSequence: sequence, windowTitle: windowTitle
        )
        return FocusSnapshot(applicationName: "Mail", bundleIdentifier: app, capability: .supported, context: input)
    }

    func test_returningToAFieldContinuesItsRecord() {
        let store = makeStore()
        store.setRecording(true)

        store.observe(focus("Hi Marcel, the Contoso POC is ready", element: "body", sequence: 1)) { true }
        store.observe(focus("", element: "search", sequence: 2)) { true }
        store.observe(focus("Hi Marcel, the Contoso POC is ready for review.", element: "body", sequence: 3)) { true }
        store.observe(focus("", element: "search", sequence: 4)) { true }

        XCTAssertEqual(store.recordCount, 1)
    }

    func test_aReusedElementWithDifferentTextStartsANewRecord() {
        let store = makeStore()
        store.setRecording(true)

        store.observe(focus("Hi Marcel, the Contoso POC is ready for review.", element: "body", sequence: 1)) { true }
        store.observe(focus("", element: "other", sequence: 2)) { true }
        store.observe(focus("A completely different message about lunch plans today.", element: "body", sequence: 3)) { true }
        store.observe(focus("", element: "other", sequence: 4)) { true }

        XCTAssertEqual(store.recordCount, 2)
    }

    func test_terminalsAreNeverRecorded() {
        let store = makeStore()
        store.setRecording(true)

        store.observe(focus("export OPENAI_API_KEY and run the deploy script", element: "t", sequence: 1,
                            app: "com.googlecode.iterm2")) { true }
        store.observe(focus("git push origin main and then open the pull request", element: "vs", sequence: 2,
                            app: "com.microsoft.VSCode", isIntegratedTerminal: true)) { true }
        // Terminal screen fields get suggestions, but their field is the whole screen, output included.
        store.observe(focus("deploy finished, token printed above, now tag the release", element: "g", sequence: 3,
                            app: "com.mitchellh.ghostty")) { true }
        store.observe(focus("agent output scrolls by while the next command is typed", element: "h", sequence: 4,
                            app: "dev.bybee.herdrm")) { true }
        store.observe(focus("", element: "x", sequence: 5)) { true }

        XCTAssertEqual(store.recordCount, 0)
    }

    func test_passwordManagersAreNeverRecordedAndTheUsersListIsLeftAlone() {
        let store = makeStore()
        store.setRecording(true)

        store.observe(focus("recovery codes for the bank account, keep these safe", element: "n", sequence: 1,
                            app: "com.1password.1password")) { true }
        store.observe(focus("secure note with the alarm code and the wifi details", element: "k", sequence: 2,
                            app: "com.apple.Passwords")) { true }
        store.observe(focus("", element: "x", sequence: 3)) { true }

        XCTAssertEqual(store.recordCount, 0)
        XCTAssertEqual(store.preferences.excludedBundleIdentifiers, [], "The built-in rule is not written into the user's list")
    }

    // MARK: - Storage lifecycle

    func test_quittingWithoutHistoryCreatesNoArchiveOrKey() {
        let keyStore = InMemoryKeyStore()
        let vault = makeVault(keyStore: keyStore)
        let store = makeStore(vault: vault)
        store.setRecording(true)
        store.observe(focus("short")) { true }

        store.flush()

        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.fileURL.path))
        XCTAssertFalse(keyStore.hasKey)
    }

    func test_quittingAfterDeleteAllDoesNotRecreateTheArchive() async throws {
        let keyStore = InMemoryKeyStore()
        let vault = makeVault(keyStore: keyStore)
        let store = makeStore(vault: vault)
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 3)))
        store.flush()

        store.deleteAll()
        store.flush()

        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.fileURL.path))
        XCTAssertFalse(keyStore.hasKey)
    }

    func test_quittingWhileABackgroundSaveIsStillWritingWritesAgain() async {
        let keyStore = GatedKeyStore()
        let store = TypingHistoryStore(
            vault: TypingHistoryVault(fileURL: directory.appendingPathComponent("TypingHistory.sealed"), keyStore: keyStore),
            userDefaults: defaults, loadsArchive: false, saveDelayNanoseconds: 0
        )
        TestLifetime.retain(store)
        store.setRecording(true)
        store.observe(focus("Hi Marcel, the Contoso POC is ready", element: "body", sequence: 1)) { true }
        store.observe(focus("Hi Marcel, the Contoso POC is ready for review.", element: "body", sequence: 1)) { true }
        await waitUntil { keyStore.isHoldingAWrite }
        // The background write finishes only after the quit has started waiting for it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { keyStore.release() }

        store.flush()

        XCTAssertEqual(keyStore.keyLookups, 2, "The quit must not trust a write that hasn't finished")
    }

    /// The background save runs a fixed delay after the first unsaved change; later keystrokes ride
    /// along instead of pushing it back, so steady typing cannot keep history unsaved indefinitely.
    func test_steadyTypingDoesNotPostponeTheBackgroundSave() async throws {
        let vault = makeVault()
        let store = TestLifetime.retain(TypingHistoryStore(
            vault: vault, userDefaults: defaults, loadsArchive: false, saveDelayNanoseconds: 200_000_000
        ))
        store.setRecording(true)
        var text = "Hi Alex, the pilot with Sentinel is ready"
        store.observe(focus(text, element: "body")) { true }
        // A keystroke every 50 ms, never pausing anywhere near the save delay, until the archive
        // can be read back (bounded at 5 s). A save that every keystroke pushed back would never
        // land while this loop runs; how soon the detached write finishes is the runner's business.
        var savedRecords: [TypingHistoryRecord]?
        for _ in 0..<100 where savedRecords == nil {
            text += " and more"
            store.observe(focus(text, element: "body")) { true }
            try await Task.sleep(nanoseconds: 50_000_000)
            if FileManager.default.fileExists(atPath: vault.fileURL.path) {
                savedRecords = try? vault.load()
            }
        }

        XCTAssertEqual(savedRecords?.count, 1, "Saved while typing continued")
    }

    func test_aFailedDeleteAllKeepsShowingTheHistoryAndCanBeRetried() async throws {
        let keyStore = InMemoryKeyStore()
        let store = makeStore(vault: makeVault(keyStore: keyStore))
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 3)))
        store.flush()
        keyStore.setDeletionFails(true)

        store.deleteAll()

        XCTAssertEqual(store.recordCount, 3, "Nothing was deleted, so nothing should look deleted")
        XCTAssertNotNil(store.deletionError)

        keyStore.setDeletionFails(false)
        store.deleteAll()

        XCTAssertEqual(store.recordCount, 0)
        XCTAssertNil(store.deletionError)
        XCTAssertFalse(keyStore.hasKey)
    }

    func test_noticeShowsAFailedDeletionOverTheEarlierImportResult() async throws {
        let keyStore = InMemoryKeyStore()
        let store = makeStore(vault: makeVault(keyStore: keyStore))
        XCTAssertNil(store.notice)
        XCTAssertFalse(store.canDeleteAll, "Nothing is stored yet")

        await store.importCotypistExport(from: try writeExport(signOffRows(count: 3)))
        XCTAssertEqual(store.notice, TypingHistoryStore.Notice(text: "Imported 3 entries.", isError: false))
        XCTAssertTrue(store.canDeleteAll)
        XCTAssertTrue(store.canImport)

        store.flush()
        keyStore.setDeletionFails(true)
        store.deleteAll()

        let failure = try XCTUnwrap(store.notice)
        XCTAssertTrue(failure.isError)
        XCTAssertEqual(failure.text, store.deletionError)
        XCTAssertEqual(store.importState, .finished("Imported 3 entries."), "The import result is hidden, not lost")
        XCTAssertTrue(store.canDeleteAll, "A failed deletion must stay retryable")
    }

    func test_aSuccessfulDeleteAllClearsEveryNotice() async throws {
        let store = makeStore()
        await store.importCotypistExport(from: try writeExport(signOffRows(count: 3)))

        store.deleteAll()

        XCTAssertNil(store.notice)
        XCTAssertEqual(store.importState, .idle)
        XCTAssertFalse(store.canDeleteAll)
        XCTAssertTrue(store.canImport)
    }

    func test_excludingAnAppMidFieldAlsoDropsTheAlreadySavedPart() throws {
        let vault = makeVault()
        let store = makeStore(vault: vault)
        store.setRecording(true)
        store.observe(focus("a long private chat message in WhatsApp", app: "net.whatsapp.WhatsApp")) { true }
        store.flush()
        XCTAssertEqual(store.recordCount, 1, "Saving copies the field being typed in")

        store.setExcluded("net.whatsapp.WhatsApp", excluded: true)
        store.flush()

        XCTAssertEqual(store.recordCount, 0)
        XCTAssertEqual(try vault.load(), [])
    }

    // MARK: - Field identity

    private func storedTexts(_ store: TypingHistoryStore, vault: TypingHistoryVault) throws -> [String] {
        store.flush()
        return try vault.load().map(\.text).sorted()
    }

    func test_eachSentChatMessageIsKeptWhenTheComposerClears() throws {
        let vault = makeVault()
        let store = makeStore(vault: vault)
        store.setRecording(true)

        store.observe(focus("", element: "composer", sequence: 1)) { true }
        store.observe(focus("Hey, are we still on for lunch tomorrow?", element: "composer", sequence: 1)) { true }
        store.observe(focus("", element: "composer", sequence: 1)) { true }
        store.observe(focus("Great, I will book the usual place at noon.", element: "composer", sequence: 1)) { true }
        store.observe(focus("", element: "composer", sequence: 1)) { true }
        store.observe(focus("", element: "search", sequence: 2)) { true }

        XCTAssertEqual(try storedTexts(store, vault: vault), [
            "Great, I will book the usual place at noon.",
            "Hey, are we still on for lunch tomorrow?"
        ])
    }

    func test_anEmptyFieldReusingAnElementNeverOverwritesEarlierWriting() throws {
        let vault = makeVault()
        let store = makeStore(vault: vault)
        store.setRecording(true)

        store.observe(focus("Hi Marcel, the Contoso POC is ready for review.", element: "body", sequence: 1)) { true }
        store.observe(focus("", element: "other", sequence: 2)) { true }
        // A new compose window that got the old body's element identifier, empty at first.
        store.observe(focus("", element: "body", sequence: 3)) { true }
        store.observe(focus("Lunch at noon tomorrow works for me, see you.", element: "body", sequence: 3)) { true }
        store.observe(focus("", element: "other", sequence: 4)) { true }

        XCTAssertEqual(try storedTexts(store, vault: vault), [
            "Hi Marcel, the Contoso POC is ready for review.",
            "Lunch at noon tomorrow works for me, see you."
        ])
    }

    func test_aFieldThatBrieflyReadsEmptyKeepsOneRecord() throws {
        let vault = makeVault()
        let store = makeStore(vault: vault)
        store.setRecording(true)

        store.observe(focus("Hi Marcel, the Contoso POC is ready", element: "body", sequence: 1)) { true }
        store.observe(focus("", element: "body", sequence: 1)) { true }
        store.observe(focus("Hi Marcel, the Contoso POC is ready for review.", element: "body", sequence: 1)) { true }
        store.observe(focus("", element: "other", sequence: 2)) { true }

        XCTAssertEqual(try storedTexts(store, vault: vault), ["Hi Marcel, the Contoso POC is ready for review."])
    }

    func test_deletingAFieldsTextKeyByKeyStillDiscardsIt() {
        let store = makeStore()
        store.setRecording(true)
        let text = "Hi Marcel, the Contoso POC is ready for review."
        store.observe(focus(text, element: "body", sequence: 1)) { true }
        store.flush()
        XCTAssertEqual(store.recordCount, 1)

        for length in stride(from: text.count - 1, through: 0, by: -1) {
            store.observe(focus(String(text.prefix(length)), element: "body", sequence: 1)) { true }
        }
        store.observe(focus("", element: "other", sequence: 2)) { true }

        XCTAssertEqual(store.recordCount, 0)
    }

    func test_aLongDocumentsSlidingCaptureWindowStaysOneRecord() {
        let store = makeStore()
        store.setRecording(true)
        // Focus capture keeps a fixed window before the caret, so in a long document every
        // keystroke drops a character from the front of the window as it adds one at the caret.
        let document = (0..<1_000).map { "word\($0)" }.joined(separator: " ")
        var window = String(document.suffix(FocusedInputSnapshot.textWindowUTF16))
        store.observe(focus(window, element: "doc", sequence: 1)) { true }
        for character in " and a few more words typed at the end" {
            window = String((window + String(character)).suffix(FocusedInputSnapshot.textWindowUTF16))
            store.observe(focus(window, element: "doc", sequence: 1)) { true }
        }
        store.observe(focus("", element: "other", sequence: 2)) { true }

        XCTAssertEqual(store.recordCount, 1)
    }

    func test_anotherLongDocumentShownInTheSameViewKeepsBothRecords() {
        let store = makeStore()
        store.setRecording(true)
        let window = FocusedInputSnapshot.textWindowUTF16
        let first = String((0..<1_000).map { "alpha\($0)" }.joined(separator: " ").suffix(window))
        let second = String((0..<1_000).map { "beta\($0)" }.joined(separator: " ").suffix(window))

        store.observe(focus(first, element: "doc", sequence: 1, windowTitle: "First.txt")) { true }
        store.observe(focus(second, element: "doc", sequence: 1, windowTitle: "Second.txt")) { true }
        store.observe(focus("", element: "other", sequence: 2)) { true }

        XCTAssertEqual(store.recordCount, 2)
    }

    func test_aCaretJumpInALongDocumentKeepsOneRecord() {
        let store = makeStore()
        store.setRecording(true)
        let window = FocusedInputSnapshot.textWindowUTF16
        let document = (0..<2_000).map { "word\($0)" }.joined(separator: " ")
        let nearEnd = String(document.suffix(window))
        let nearMiddle = String(document.prefix(document.count / 2).suffix(window))

        store.observe(focus(nearEnd, element: "doc", sequence: 1, windowTitle: "Notes.txt")) { true }
        store.observe(focus(nearMiddle, element: "doc", sequence: 1, windowTitle: "Notes.txt")) { true }
        store.observe(focus("", element: "other", sequence: 2)) { true }

        XCTAssertEqual(store.recordCount, 1)
    }

    func test_sharesContentFollowsASlidingWindowButNotAnotherDocument() {
        let window = FocusedInputSnapshot.textWindowUTF16
        let current = String((0..<1_000).map { "word\($0)" }.joined(separator: " ").suffix(window))

        XCTAssertTrue(TypingHistoryStore.sharesContent(current, with: String((current + " and more").suffix(window))))
        XCTAssertFalse(TypingHistoryStore.sharesContent(
            current, with: String((0..<1_000).map { "other\($0)" }.joined(separator: " ").suffix(window))
        ))
    }

    func test_keepsMostOfTellsEditsFromReplacements() {
        let draft = "Hi Marcel, the Contoso POC is ready for review."

        XCTAssertTrue(TypingHistoryStore.keepsMostOf(draft, in: draft + " Thanks"), "Typing at the end")
        XCTAssertTrue(TypingHistoryStore.keepsMostOf(draft, in: "Hello Marcel, the Contoso POC is ready for review."),
                      "Fixing the first word")
        XCTAssertTrue(TypingHistoryStore.keepsMostOf(draft, in: String(draft.dropLast(5))), "Deleting a few characters")
        XCTAssertFalse(TypingHistoryStore.keepsMostOf(draft, in: ""), "A sent message cleared from the composer")
        XCTAssertFalse(TypingHistoryStore.keepsMostOf(draft, in: "Lunch at noon tomorrow works for me."), "Different text")
    }

    // MARK: - Example cache

    func test_cachedExamplesAreRecheckedAsTheFieldGrowsWithinABlock() async throws {
        let store = makeStore()
        store.setUsingHistory(true)
        await store.importCotypistExport(from: try writeExport([[
            "appBundleIdentifier": "com.example.TestApp",
            "textUpToCursor": "we will review the Contoso connector plan with the SOC team on Monday morning, then ship it."
        ]]))
        // 16 words: the query block for both lookups below.
        let opening = "Draft notes for Friday about unrelated budget items we will review the Contoso connector plan with "
        let earlier = CotabbyTestFixtures.focusedInputContext(precedingText: opening)
        // Five more words, still inside the same 8-word block, and now the field holds the past text.
        let later = CotabbyTestFixtures.focusedInputContext(precedingText: opening + "the SOC team on Monday")
        XCTAssertEqual(
            TypingHistoryQuery.stableText(from: earlier.precedingText),
            TypingHistoryQuery.stableText(from: later.precedingText)
        )

        await waitUntil { !store.historyExamples(for: earlier, engine: .llamaOpenSource).isEmpty }

        XCTAssertEqual(store.historyExamples(for: later, engine: .llamaOpenSource), [],
                       "The field now contains that writing; showing it would make the model echo the draft")
    }

    /// Examples already in the prompt survive a new query block while the new ranking still rates
    /// them among its top few, so the prompt (and its KV cache) does not change on every block. A
    /// fresh store answers the same later query with a different top example, which proves the
    /// first store kept its examples on purpose rather than by coincidence.
    func test_shownExamplesStayWhileTheyRemainHighlyRanked() async throws {
        let rows: [[String: Any]] = [
            ["appBundleIdentifier": "com.example.TestApp", "textUpToCursor": "The Contoso connector plan review moved to Monday with the steering group."],
            ["appBundleIdentifier": "com.example.TestApp", "textUpToCursor": "Connector plan notes are ready for the Contoso steering group on Monday."],
            ["appBundleIdentifier": "com.example.TestApp", "textUpToCursor": "Detections rollout for the SOC analysts starts after the dashboard migration."]
        ]
        // Exactly 8 words, then exactly 16: each is one whole query block. The second block's new
        // words all belong to the third passage, so a fresh ranking puts it first.
        let opening = "Notes for Monday about the Contoso connector plan "
        let later = opening + "SOC analysts detections rollout after the dashboard migration "

        let sticky = makeStore()
        sticky.setUsingHistory(true)
        await sticky.importCotypistExport(from: try writeExport(rows))
        let first = CotabbyTestFixtures.focusedInputContext(precedingText: opening)
        await waitUntil { !sticky.historyExamples(for: first, engine: .llamaOpenSource).isEmpty }
        let shown = sticky.historyExamples(for: first, engine: .llamaOpenSource)
        XCTAssertFalse(shown.contains { $0.contains("Detections rollout") })

        let laterContext = CotabbyTestFixtures.focusedInputContext(precedingText: later)
        XCTAssertEqual(sticky.historyExamples(for: laterContext, engine: .llamaOpenSource), shown)

        let fresh = makeStore()
        fresh.setUsingHistory(true)
        await fresh.importCotypistExport(from: try writeExport(rows))
        await waitUntil { !fresh.historyExamples(for: laterContext, engine: .llamaOpenSource).isEmpty }
        XCTAssertNotEqual(fresh.historyExamples(for: laterContext, engine: .llamaOpenSource), shown,
                          "Without shown examples the later query must rank differently, or this test proves nothing")
    }

    /// A dropped example is replaced in its own slot; survivors keep their positions, so the prompt
    /// diverges as late as possible.
    func test_stableExamplesReplaceOnlyDroppedSlots() {
        XCTAssertEqual(TypingHistoryStore.stableExamples(shown: ["a", "b"], ranked: ["b", "a", "c"], fresh: ["b", "c"]), ["a", "b"])
        XCTAssertEqual(TypingHistoryStore.stableExamples(shown: ["a", "b"], ranked: ["b", "c"], fresh: ["c", "b"]), ["c", "b"])
        XCTAssertEqual(TypingHistoryStore.stableExamples(shown: ["a", "b"], ranked: ["a", "c"], fresh: ["c", "a"]), ["a", "c"])
        XCTAssertEqual(TypingHistoryStore.stableExamples(shown: ["a"], ranked: ["a", "c"], fresh: ["c", "a"]), ["a", "c"])
        XCTAssertEqual(TypingHistoryStore.stableExamples(shown: ["a", "b"], ranked: [], fresh: []), [])
    }

    func test_anExampleHiddenByTheFieldsLatestWordsComesBackWhenTheWordingMovesOn() async throws {
        let store = makeStore()
        store.setUsingHistory(true)
        let earlier = "we will review the Contoso connector plan with the SOC team on Monday morning, then ship it."
        await store.importCotypistExport(from: try writeExport([[
            "appBundleIdentifier": "com.example.TestApp", "textUpToCursor": earlier
        ]]))
        let probe = CotabbyTestFixtures.focusedInputContext(
            elementIdentifier: "probe", precedingText: "Contoso connector plan review notes for the steering group "
        )
        await waitUntil { !store.historyExamples(for: probe, engine: .llamaOpenSource).isEmpty }
        // The field's latest words are inside the earlier passage, so it is withheld for now.
        let echoing = "Budget notes for Friday and several other items: please review the Contoso connector plan with "
            + "the SOC team on Monday"
        XCTAssertEqual(
            store.historyExamples(for: CotabbyTestFixtures.focusedInputContext(precedingText: echoing), engine: .llamaOpenSource), []
        )

        // Two more words, same 8-word block: the wording has moved on, so the passage is usable again.
        let movedOn = CotabbyTestFixtures.focusedInputContext(precedingText: echoing + " evening instead")
        XCTAssertEqual(
            TypingHistoryQuery.stableText(from: echoing), TypingHistoryQuery.stableText(from: movedOn.precedingText)
        )
        XCTAssertFalse(store.historyExamples(for: movedOn, engine: .llamaOpenSource).isEmpty)
    }

    func test_unchangedTextDoesNotEvaluateTheSettingsGate() {
        let store = makeStore()
        store.setRecording(true)
        var gateCalls = 0

        store.observe(focus("Hi Marcel, the Contoso POC is ready", element: "body", sequence: 1)) { gateCalls += 1; return true }
        store.observe(focus("Hi Marcel, the Contoso POC is ready", element: "body", sequence: 1)) { gateCalls += 1; return true }

        XCTAssertEqual(gateCalls, 1)
    }

}
