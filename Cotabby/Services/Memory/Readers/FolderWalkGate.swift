import CoreServices
import Foundation
import Logging

/// File overview:
/// Lets the folder-walking memory readers (`DocumentsHistoryReader`, `CloudDriveReader`) skip a
/// walk when nothing under their folders changed since their last one.
///
/// Why: every 15 minutes the memory sync asks each reader for new files, and these two find them by
/// walking every item under their folders. On a real Mac that was about 9 s of CPU per sync (3 s for
/// `~/Documents`, 5 s for iCloud Drive), and the sync nearly always stored nothing. Making the walk
/// leaner saved only about 10%, so the walk has to be avoided instead.
///
/// How: before walking, a reader asks `admit`. The gate identifies the folders now, looks up what the
/// last walk of them left (`FolderWalkRecord`), and lets `FolderWalkPolicy` decide, which asks the
/// FSEvents journal (`FolderChangeJournal`) only when everything else allows a skip. A walk that
/// runs reports back through `finish`, which records it.
///
/// Ownership and lifetime: one shared gate for the app's lifetime (`shared`), handed to the readers
/// by `MemoryHistorySync` (readers built elsewhere, such as in tests, walk every time). Records live
/// in memory only, so the first sync after launch always walks: the journal could answer across
/// launches, but a stored record would have to be invalidated by everything that can happen while
/// Cotabby is not running, which is not worth one walk per launch. Records are keyed by source and
/// folder paths: the documents reader is made anew for every sync, so its state cannot live on the
/// reader, and a changed folder setting or a new cloud account is a different key, which walks.
///
/// Concurrency: the readers are `nonisolated` and run on background tasks, so the records sit
/// behind a lock, like `RecentListing`. The journal query runs outside the lock.
nonisolated final class FolderWalkGate: @unchecked Sendable {
    static let shared = FolderWalkGate(journal: FolderChangeJournal())

    /// A walk the gate let through, handed back to `finish` once its page is built. Carries what was
    /// true when it started: the event ID read before walking and the folders as they were.
    struct Walk: Sendable {
        fileprivate let key: Key
        fileprivate let startEventID: UInt64
        fileprivate let roots: [FolderIdentity]?
    }

    enum Admission {
        /// Nothing changed: return what an unchanged walk would (no records, no new cursor), and
        /// remove nothing from memory.
        case skip
        case walk(Walk)
    }

    fileprivate struct Key: Hashable {
        let source: String
        let paths: [String]
    }

    private let journal: any FolderChangeJournaling
    private let identify: @Sendable (String) -> FolderIdentity?
    private let lock = NSLock()
    private var records: [Key: FolderWalkRecord] = [:]

    /// - Parameter identify: how a folder path becomes a `FolderIdentity`; a seam for tests.
    init(
        journal: any FolderChangeJournaling,
        identify: @escaping @Sendable (String) -> FolderIdentity? = FolderWalkGate.identity(of:)
    ) {
        self.journal = journal
        self.identify = identify
    }

    /// Whether `source` may skip walking `roots` before reading after `cursor`.
    func admit(source: String, roots: [URL], cursor: String?, hasPendingRetries: Bool) -> Admission {
        // Read first, before anything is looked at: a change from here on has a later ID, so the
        // next sync sees it whether this one walks or skips.
        let now = journal.currentEventID
        // FSEvents reports real paths, and the readers walk through a symlinked root.
        let paths = roots.map { $0.resolvingSymlinksInPath().path }
        let key = Key(source: source, paths: paths.sorted())
        let identities = Self.identities(of: paths, identify: identify)
        let record = withLock { records[key] }
        var journalMilliseconds: Int?
        let decision = FolderWalkPolicy.decide(
            record: record, cursor: cursor, roots: identities, hasPendingRetries: hasPendingRetries
        ) { since in
            let asked = Date()
            defer { journalMilliseconds = Int(Date().timeIntervalSince(asked) * 1_000) }
            return journal.hasChanges(under: paths, since: since)
        }
        var metadata: Logger.Metadata = ["source": .string(source)]
        if let journalMilliseconds { metadata["journal_ms"] = .stringConvertible(journalMilliseconds) }
        switch decision {
        case .skip:
            // Nothing changed up to `now`: the next sync only needs to ask about what came after,
            // which keeps the replay short. Only if no walk recorded something newer meanwhile.
            withLock {
                if records[key] == record { records[key]?.startEventID = now }
            }
            metadata["skipped_walk"] = .stringConvertible(true)
            CotabbyLogger.app.debug("Folder walk skipped", metadata: metadata)
            return .skip
        case let .walk(reason):
            // The old record describes a walk this one replaces; if this one fails or is cut short
            // before `finish`, the next sync must walk too.
            withLock { records[key] = nil }
            metadata["skipped_walk"] = .stringConvertible(false)
            metadata["reason"] = .string(reason.rawValue)
            CotabbyLogger.app.debug("Folder walk", metadata: metadata)
            return .walk(Walk(key: key, startEventID: now, roots: identities))
        }
    }

    /// Records a walk that produced `page` after reading after `cursor`.
    func finish(_ walk: Walk, listingComplete: Bool, page: MemoryReadPage, cursor: String?) {
        // A folder that could not be identified when the walk started cannot be compared later.
        guard let roots = walk.roots else { return }
        let record = FolderWalkRecord(
            startEventID: walk.startEventID, roots: roots, listingComplete: listingComplete,
            readThrough: !page.hasMore, nextCursor: page.nextCursor ?? cursor
        )
        withLock { records[walk.key] = record }
    }

    /// Every root identified, or nil when one could not be.
    private static func identities(
        of paths: [String], identify: (String) -> FolderIdentity?
    ) -> [FolderIdentity]? {
        var identities: [FolderIdentity] = []
        for path in paths {
            guard let identity = identify(path) else { return nil }
            identities.append(identity)
        }
        return identities
    }

    /// A folder's identity on disk: its device and inode (`stat`), whether its volume is local, and
    /// that volume's FSEvents journal. Nil when the folder cannot be `stat`ed (gone, or refused).
    static func identity(of path: String) -> FolderIdentity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let isLocal = (try? URL(fileURLWithPath: path, isDirectory: true)
            .resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? false
        // `FSEventsCopyUUIDForDevice` follows the Copy rule; Swift manages the returned CFUUID.
        // Nil for a volume without a persistent journal.
        let journalID = FSEventsCopyUUIDForDevice(info.st_dev).flatMap { CFUUIDCreateString(nil, $0) as String? }
        return FolderIdentity(
            path: path, device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino),
            journalID: journalID, isLocal: isLocal
        )
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
