import Foundation
import XCTest
@testable import Cotabby

/// Pins how the folder-walking readers use the walk gate: a sync whose folder did not change returns
/// exactly what a walk that found nothing would (no records, no new cursor) and removes nothing,
/// while any reason to doubt it walks. A scripted journal stands in for FSEvents there; the last
/// test checks the real journal against a temporary folder.
final class FolderWalkGateTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("walk-gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func note(_ name: String, in folder: URL, _ text: String = "A note long enough to become a record.") throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func test_anUnchangedDocumentsFolderIsNotWalkedAgain() throws {
        let folder = directory.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try note("a.md", in: folder)
        let journal = ScriptedJournal(currentEventID: 10)
        let gate = FolderWalkGate(journal: journal)

        let first = DocumentsHistoryReader(folder: folder.path, walkGate: gate)
        let page = try first.read(after: nil, since: nil, limit: 100)
        XCTAssertEqual(page.records.count, 1)
        XCTAssertEqual(first.liveConversationIDs(), ["a.md"])
        XCTAssertTrue(journal.questions.isEmpty, "the first sync after launch walks without asking")

        // The documents reader is made anew for every sync; the gate remembers across them.
        journal.currentEventID = 20
        let second = DocumentsHistoryReader(folder: folder.path, walkGate: gate)
        try note("b.md", in: folder)  // Only the journal's answer counts: it says nothing changed.
        let skipped = try second.read(after: page.nextCursor, since: nil, limit: 100)
        XCTAssertTrue(skipped.records.isEmpty)
        XCTAssertNil(skipped.nextCursor, "the cursor stays where it was")
        XCTAssertFalse(skipped.hasMore)
        XCTAssertNil(second.liveConversationIDs(), "a skipped walk removes nothing from memory")
        XCTAssertEqual(journal.questions.map(\.since), [10], "asked since the event read before the walk")
        XCTAssertEqual(journal.questions.first?.paths, [folder.resolvingSymlinksInPath().path])

        // The skip moved the event ID on, so the next question covers only what came after.
        journal.currentEventID = 30
        journal.changed = true
        let third = DocumentsHistoryReader(folder: folder.path, walkGate: gate)
        let walked = try third.read(after: page.nextCursor, since: nil, limit: 100)
        XCTAssertEqual(journal.questions.map(\.since), [10, 20])
        XCTAssertEqual(walked.records.map(\.conversationID), ["b.md"], "a change walks and finds the new note")
        XCTAssertEqual(third.liveConversationIDs(), ["a.md", "b.md"])
    }

    /// A sync that dropped its last page (cancelled) or a memory reset leaves the cursor short of
    /// the one the walk handed back, and a page limit leaves files for the next page.
    func test_aDroppedPageOrAnUnfinishedWalkWalksAgain() throws {
        let folder = directory.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try note("a.md", in: folder)
        let journal = ScriptedJournal(currentEventID: 10)
        let reader = DocumentsHistoryReader(folder: folder.path, walkGate: FolderWalkGate(journal: journal))

        _ = try reader.read(after: nil, since: nil, limit: 100)
        XCTAssertEqual(try reader.read(after: nil, since: nil, limit: 100).records.count, 1,
                       "the page was not stored, so it is read again")
        XCTAssertTrue(journal.questions.isEmpty)

        try note("b.md", in: folder)
        let paged = try reader.read(after: nil, since: nil, limit: 1)
        XCTAssertTrue(paged.hasMore)
        let rest = try reader.read(after: paged.nextCursor, since: nil, limit: 1)
        XCTAssertFalse(rest.records.isEmpty, "the next page of the same sync walks")
        XCTAssertTrue(journal.questions.isEmpty)
    }

    /// A cloud file that could not be read is retried on the next sync even though nothing changed,
    /// and once nothing is pending an unchanged drive is skipped.
    func test_aCloudDriveWithFilesToRetryIsWalked() throws {
        let root = directory.appendingPathComponent("GoogleDrive-me@example.com", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let offline = root.appendingPathComponent("Offline.md")
        try note("Offline.md", in: root, "Notes from the offline file about the pilot.")
        try note("Online.md", in: root, "Another readable file about pricing tiers.")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: offline.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: offline.path) }
        let journal = ScriptedJournal(currentEventID: 10)
        let reader = CloudDriveReader(drive: .init(id: "google_drive", title: "Google Drive", roots: { [root] }),
                                      walkGate: FolderWalkGate(journal: journal))

        let first = try reader.read(after: nil, since: nil, limit: 400)
        XCTAssertEqual(first.records.map(\.conversationTitle), ["Online"])
        XCTAssertFalse(CloudDriveReader.Cursor(first.nextCursor).retry.isEmpty)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: offline.path)
        let retried = try reader.read(after: first.nextCursor, since: nil, limit: 400)
        XCTAssertEqual(retried.records.map(\.conversationTitle), ["Offline"], "walked though the journal says unchanged")
        XCTAssertTrue(journal.questions.isEmpty)

        let skipped = try reader.read(after: retried.nextCursor, since: nil, limit: 400)
        XCTAssertTrue(skipped.records.isEmpty)
        XCTAssertNil(skipped.nextCursor)
        XCTAssertNil(reader.liveConversationIDs())
        XCTAssertEqual(journal.questions.count, 1)
    }

    /// The real journal: nothing under a quiet folder since an event, then a new file shows up.
    /// FSEvents can take a moment to record a change, so both answers are polled with a bound
    /// instead of read once.
    func test_theJournalSeesAFileMadeAfterAnEvent() throws {
        let folder = directory.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = [folder.resolvingSymlinksInPath().path]
        let journal = FolderChangeJournal(timeout: 5)
        XCTAssertTrue(journal.hasChanges(under: [], since: journal.currentEventID), "no folders is no answer")

        // The folder's own creation can reach the journal after an ID read just after it, so a new
        // ID is taken until a quiet one is found. Each try also writes a file next to the folder:
        // a replay ends only once the journal has moved past the ID it starts from, which on a
        // quiet disk can take many seconds.
        var since: UInt64 = 0
        var quiet = false
        for attempt in 0..<20 where !quiet {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.25) }
            since = journal.currentEventID
            try note("beside-\(attempt).md", in: directory)
            quiet = !journal.hasChanges(under: paths, since: since)
        }
        XCTAssertTrue(quiet, "a folder nobody touches has no changes since a recent event")

        try note("new.md", in: folder)
        var seen = false
        for attempt in 0..<40 where !seen {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.25) }
            seen = journal.hasChanges(under: paths, since: since)
        }
        XCTAssertTrue(seen, "a file made after the event is a change")
    }
}

/// A journal whose answers the test sets, recording what it was asked.
private final class ScriptedJournal: FolderChangeJournaling, @unchecked Sendable {
    private let lock = NSLock()
    private var current: UInt64
    private var answer = false
    private var asked: [(paths: [String], since: UInt64)] = []

    init(currentEventID: UInt64) {
        current = currentEventID
    }

    var currentEventID: UInt64 {
        get { locked { current } }
        set { locked { current = newValue } }
    }

    var changed: Bool {
        get { locked { answer } }
        set { locked { answer = newValue } }
    }

    var questions: [(paths: [String], since: UInt64)] { locked { asked } }

    func hasChanges(under paths: [String], since eventID: UInt64) -> Bool {
        locked {
            asked.append((paths, eventID))
            return answer
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
