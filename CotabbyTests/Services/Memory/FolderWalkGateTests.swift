import CoreServices
import Foundation
import XCTest
@testable import Cotabby

/// Pins how the folder-walking readers use the walk gate: a sync whose folder did not change returns
/// exactly what a walk that found nothing would (no records, no new cursor) and removes nothing,
/// while any reason to doubt it walks, with the folders' watcher started or marked clean first.
/// Scripted watchers stand in for FSEvents there; the last test runs the real watcher on a
/// temporary folder.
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

    private func makeFolder(_ name: String) throws -> URL {
        let folder = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func test_anUnchangedDocumentsFolderIsNotWalkedAgain() throws {
        let folder = try makeFolder("Notes")
        try note("a.md", in: folder)
        let watchers = ScriptedWatchers()
        let gate = FolderWalkGate(makeWatcher: { watchers.make($0, $1) })

        let first = DocumentsHistoryReader(folder: folder.path, walkGate: gate)
        let page = try first.read(after: nil, since: nil, limit: 100)
        XCTAssertEqual(page.records.count, 1)
        XCTAssertEqual(first.liveConversationIDs(), ["a.md"])
        XCTAssertEqual(watchers.made.count, 1, "the watcher starts before the first walk")
        XCTAssertEqual(watchers.made.first?.roots, [FolderWalkGate.realPath(folder.path)])
        XCTAssertEqual(watchers.made.first?.dirtyChecks, 0, "the first sync after launch walks without asking")

        // The documents reader is made anew for every sync; the gate remembers across them.
        let second = DocumentsHistoryReader(folder: folder.path, walkGate: gate)
        try note("b.md", in: folder)  // Only the watcher's answer counts: it says nothing changed.
        let skipped = try second.read(after: page.nextCursor, since: nil, limit: 100)
        XCTAssertTrue(skipped.records.isEmpty)
        XCTAssertNil(skipped.nextCursor, "the cursor stays where it was")
        XCTAssertFalse(skipped.hasMore)
        XCTAssertNil(second.liveConversationIDs(), "a skipped walk removes nothing from memory")
        XCTAssertEqual(watchers.made.first?.dirtyChecks, 1)

        watchers.made.first?.dirty = true
        let third = DocumentsHistoryReader(folder: folder.path, walkGate: gate)
        let walked = try third.read(after: page.nextCursor, since: nil, limit: 100)
        XCTAssertEqual(walked.records.map(\.conversationID), ["b.md"], "a change walks and finds the new note")
        XCTAssertEqual(third.liveConversationIDs(), ["a.md", "b.md"])
        XCTAssertEqual(watchers.made.count, 1, "the running watcher is kept")
        XCTAssertEqual(watchers.made.first?.dirty, false, "and marked clean as the walk starts")
        XCTAssertEqual(watchers.made.first?.cleanings, 1)
    }

    /// A sync that dropped its last page (cancelled) or a memory reset leaves the cursor short of
    /// the one the walk handed back, and a page limit leaves files for the next page.
    func test_aDroppedPageOrAnUnfinishedWalkWalksAgain() throws {
        let folder = try makeFolder("Notes")
        try note("a.md", in: folder)
        let watchers = ScriptedWatchers()
        let reader = DocumentsHistoryReader(folder: folder.path, walkGate: FolderWalkGate(makeWatcher: { watchers.make($0, $1) }))

        _ = try reader.read(after: nil, since: nil, limit: 100)
        XCTAssertEqual(try reader.read(after: nil, since: nil, limit: 100).records.count, 1,
                       "the page was not stored, so it is read again")

        try note("b.md", in: folder)
        let paged = try reader.read(after: nil, since: nil, limit: 1)
        XCTAssertTrue(paged.hasMore)
        let rest = try reader.read(after: paged.nextCursor, since: nil, limit: 1)
        XCTAssertFalse(rest.records.isEmpty, "the next page of the same sync walks")
        XCTAssertEqual(watchers.made.first?.dirtyChecks, 0, "the watcher is never asked")
    }

    /// A cloud file that could not be read is retried on the next sync even though nothing changed,
    /// and once nothing is pending an unchanged drive is skipped.
    func test_aCloudDriveWithFilesToRetryIsWalked() throws {
        let root = try makeFolder("GoogleDrive-me@example.com")
        let offline = root.appendingPathComponent("Offline.md")
        try note("Offline.md", in: root, "Notes from the offline file about the pilot.")
        try note("Online.md", in: root, "Another readable file about pricing tiers.")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: offline.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: offline.path) }
        let watchers = ScriptedWatchers()
        let reader = CloudDriveReader(drive: .init(id: "google_drive", title: "Google Drive", roots: { [root] }),
                                      walkGate: FolderWalkGate(makeWatcher: { watchers.make($0, $1) }))

        let first = try reader.read(after: nil, since: nil, limit: 400)
        XCTAssertEqual(first.records.map(\.conversationTitle), ["Online"])
        XCTAssertFalse(CloudDriveReader.Cursor(first.nextCursor).retry.isEmpty)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: offline.path)
        let retried = try reader.read(after: first.nextCursor, since: nil, limit: 400)
        XCTAssertEqual(retried.records.map(\.conversationTitle), ["Offline"], "walked though nothing changed")
        XCTAssertEqual(watchers.made.first?.dirtyChecks, 0)

        let skipped = try reader.read(after: retried.nextCursor, since: nil, limit: 400)
        XCTAssertTrue(skipped.records.isEmpty)
        XCTAssertNil(skipped.nextCursor)
        XCTAssertNil(reader.liveConversationIDs())
        XCTAssertEqual(watchers.made.first?.dirtyChecks, 1)
    }

    /// A watcher that cannot start counts as "changed": every sync walks, and tries again to start one.
    func test_withoutAWatcherEverySyncWalks() throws {
        let folder = try makeFolder("Notes")
        try note("a.md", in: folder)
        let watchers = ScriptedWatchers(failing: true)
        let gate = FolderWalkGate(makeWatcher: { watchers.make($0, $1) })
        let page = try DocumentsHistoryReader(folder: folder.path, walkGate: gate).read(after: nil, since: nil, limit: 100)
        let again = DocumentsHistoryReader(folder: folder.path, walkGate: gate)
        _ = try again.read(after: page.nextCursor, since: nil, limit: 100)
        XCTAssertEqual(again.liveConversationIDs(), ["a.md"], "it walked: the notes still there are listed")
        XCTAssertEqual(watchers.attempts, 2)
    }

    /// A source reading another folder stops watching the old one; a source switched off, or memory
    /// stopping, stops its watcher too.
    func test_watchersStopWhenTheirFoldersOrSourcesGo() throws {
        let old = try makeFolder("Old")
        let new = try makeFolder("New")
        let watchers = ScriptedWatchers()
        let gate = FolderWalkGate(makeWatcher: { watchers.make($0, $1) })
        _ = try DocumentsHistoryReader(folder: old.path, walkGate: gate).read(after: nil, since: nil, limit: 100)
        _ = try DocumentsHistoryReader(folder: new.path, walkGate: gate).read(after: nil, since: nil, limit: 100)
        XCTAssertEqual(watchers.made.map(\.stopped), [true, false], "the old folder is no longer watched")

        let drive = CloudDriveReader(drive: .init(id: "google_drive", title: "Google Drive", roots: { [old] }), walkGate: gate)
        _ = try drive.read(after: nil, since: nil, limit: 400)
        gate.retainOnly(sources: [DocumentsHistoryReader.id])
        XCTAssertEqual(watchers.made.map(\.stopped), [true, false, true], "a source switched off")
        gate.dropAll()
        XCTAssertEqual(watchers.made.map(\.stopped), [true, true, true])
    }

    /// The real watcher on a temporary folder: a `.DS_Store` and an image leave it clean; a note
    /// or a new folder makes it dirty. Events reach FSEvents a moment after the write, so each
    /// answer is polled with a bound; the clean case waits until the stream has delivered the
    /// ignored events, so "clean" is not just "not yet delivered".
    func test_theWatcherCountsOnlyWhatTheReaderWouldRead() throws {
        let folder = try makeFolder("Watched")
        let roots = [FolderWalkGate.realPath(folder.path)]
        let watcher = try XCTUnwrap(FolderChangeWatcher(roots: roots) { path, flags in
            FolderEventFilter.isRelevant(path: path, flags: flags, roots: roots) {
                DocumentsHistoryReader.textSuffixes.contains(($0 as NSString).pathExtension.lowercased())
            }
        })
        defer { watcher.stop() }

        // The folder's own creation can reach the stream after it started.
        XCTAssertTrue(settle(watcher), "a folder nobody touches stays clean")

        let before = watcher.deliveredEvents
        try "x".write(to: folder.appendingPathComponent(".DS_Store"), atomically: false, encoding: .utf8)
        try "x".write(to: folder.appendingPathComponent("x.png"), atomically: false, encoding: .utf8)
        XCTAssertTrue(poll { watcher.isDirty || watcher.deliveredEvents >= before + 2 }, "the events arrive")
        XCTAssertFalse(watcher.isDirty, "a .DS_Store and an image change nothing the reader reads")

        try "A note long enough to read.".write(to: folder.appendingPathComponent("note.md"), atomically: false, encoding: .utf8)
        XCTAssertTrue(poll { watcher.isDirty }, "a new note is a change")

        XCTAssertTrue(settle(watcher), "the note's late events have arrived")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        XCTAssertTrue(poll { watcher.isDirty }, "a new folder is a change")

        watcher.stop()
        watcher.markClean()
        XCTAssertFalse(watcher.isDirty, "a stopped watcher can still be asked")
    }

    /// Marks the watcher clean until it stays clean for a moment: events of earlier writes can
    /// arrive late.
    private func settle(_ watcher: FolderChangeWatcher) -> Bool {
        for attempt in 0..<20 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.25) }
            watcher.markClean()
            Thread.sleep(forTimeInterval: 0.5)
            if !watcher.isDirty { return true }
        }
        return false
    }

    private func poll(_ condition: () -> Bool) -> Bool {
        for attempt in 0..<40 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.25) }
            if condition() { return true }
        }
        return false
    }
}

/// Makes scripted watchers and keeps them for the test to drive and inspect.
private final class ScriptedWatchers: @unchecked Sendable {
    private let lock = NSLock()
    private let failing: Bool
    private var watchers: [ScriptedWatcher] = []
    private var tries = 0

    init(failing: Bool = false) {
        self.failing = failing
    }

    var made: [ScriptedWatcher] { locked { watchers } }
    var attempts: Int { locked { tries } }

    func make(
        _ roots: [String], _ isRelevant: @escaping @Sendable (String, FSEventStreamEventFlags) -> Bool
    ) -> (any FolderChangeWatching)? {
        locked {
            tries += 1
            guard !failing else { return nil }
            let watcher = ScriptedWatcher(roots: roots)
            watchers.append(watcher)
            return watcher
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// A watcher whose answer the test sets, counting how it is used.
private final class ScriptedWatcher: FolderChangeWatching, @unchecked Sendable {
    let roots: [String]
    private let lock = NSLock()
    private var isDirtyValue = false
    private var checks = 0
    private var cleaned = 0
    private var isStopped = false

    init(roots: [String]) {
        self.roots = roots
    }

    var dirty: Bool {
        get { locked { isDirtyValue } }
        set { locked { isDirtyValue = newValue } }
    }

    var dirtyChecks: Int { locked { checks } }
    var cleanings: Int { locked { cleaned } }
    var stopped: Bool { locked { isStopped } }

    var isDirty: Bool {
        locked {
            checks += 1
            return isDirtyValue
        }
    }

    func markClean() {
        locked {
            cleaned += 1
            isDirtyValue = false
        }
    }

    func stop() {
        locked { isStopped = true }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
