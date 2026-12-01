import CoreServices
import Foundation
import Logging

/// File overview:
/// Lets the folder-walking memory readers (`DocumentsHistoryReader`, `CloudDriveReader`) skip a
/// walk when nothing they could read changed under their folders since their last one.
///
/// Why: every 15 minutes the memory sync asks each reader for new files, and these two find them by
/// walking every item under their folders. On a real Mac that was about 9 s of CPU per sync (3 s for
/// `~/Documents`, 5 s for iCloud Drive), and the sync nearly always stored nothing. Making the walk
/// leaner saved only about 10%, so the walk has to be avoided instead.
///
/// How: before walking, a reader asks `admit`. The gate identifies the folders now, looks up what the
/// last walk of them left (`FolderWalkRecord`), and lets `FolderWalkPolicy` decide, which asks the
/// folders' live watcher (`FolderChangeWatcher`) only when everything else allows a skip. When a
/// walk is due, the gate starts the watcher, or marks the running one clean, just before returning,
/// so whatever changes from then on (during the walk too) is seen next time. The walk reports back
/// through `finish`, which records it.
///
/// Ownership and lifetime: one shared gate for the app's lifetime (`shared`), handed to the readers
/// by `MemoryHistorySync` (readers built elsewhere, such as in tests, walk every time). The gate
/// owns the watchers, one per source and folder set; each lives across syncs until its folders
/// change identity or stop being local, its source reads other folders, `retainOnly` drops its
/// source, or `dropAll` runs (memory stopped). Dropping one stops its stream. Records live in memory
/// only, so the first sync after launch always walks: a stored record would have to be invalidated
/// by everything that can happen while Cotabby is not running, which is not worth one walk per
/// launch. Keys hold the source and the real folder paths: the documents reader is made anew for
/// every sync, so its state cannot live on the reader.
///
/// Concurrency: the readers are `nonisolated` and run on background tasks, so the records and
/// watchers sit behind a lock, like `RecentListing`. Asking a watcher and stopping one happen
/// outside the lock, since both wait on the watcher's stream queue.
nonisolated final class FolderWalkGate: @unchecked Sendable {
    static let shared = FolderWalkGate()

    /// Makes a watcher for real root paths and an event filter (absolute path, flags); nil when its
    /// stream cannot start. A seam for tests.
    typealias WatcherFactory = @Sendable (
        _ roots: [String], _ isRelevant: @escaping @Sendable (String, FSEventStreamEventFlags) -> Bool
    ) -> (any FolderChangeWatching)?

    /// A walk the gate let through, handed back to `finish` once its page is built.
    struct Walk: Sendable {
        fileprivate let key: Key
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

    /// A running watcher and the folders it was started on.
    private struct Watch {
        let roots: [FolderIdentity]
        let watcher: any FolderChangeWatching
    }

    private let makeWatcher: WatcherFactory
    private let identify: @Sendable (String) -> FolderIdentity?
    private let lock = NSLock()
    private var records: [Key: FolderWalkRecord] = [:]
    private var watches: [Key: Watch] = [:]

    /// - Parameters:
    ///   - makeWatcher: how a watcher is made; the real FSEvents one by default.
    ///   - identify: how a real folder path becomes a `FolderIdentity`; a seam for tests.
    init(
        makeWatcher: @escaping WatcherFactory = { roots, isRelevant in FolderChangeWatcher(roots: roots, isRelevant: isRelevant) },
        identify: @escaping @Sendable (String) -> FolderIdentity? = FolderWalkGate.identity(of:)
    ) {
        self.makeWatcher = makeWatcher
        self.identify = identify
    }

    /// Whether `source` may skip walking `roots` before reading after `cursor`. When it may not, the
    /// folders' watcher is running and clean when this returns, so the walk must follow at once.
    ///
    /// - Parameter isReadableFile: whether the reader reads a file at a path relative to its root
    ///   (by its type); events for other files do not count as changes.
    func admit(
        source: String, roots: [URL], cursor: String?, hasPendingRetries: Bool,
        isReadableFile: @escaping @Sendable (String) -> Bool
    ) -> Admission {
        // FSEvents reports real paths (`/private/var`, not `/var`), and a reader may walk through a
        // symlinked root.
        let paths = roots.map { Self.realPath($0.path) }
        let key = Key(source: source, paths: paths.sorted())
        let identities = Self.identities(of: paths, identify: identify)
        // A source now reading other folders (a changed setting, a new cloud account): what was
        // kept for its old folders goes.
        let leftBehind = withLock { () -> [Watch] in
            records = records.filter { $0.key.source != source || $0.key == key }
            let stale = watches.keys.filter { $0.source == source && $0 != key }
            return stale.compactMap { watches.removeValue(forKey: $0) }
        }
        leftBehind.forEach { $0.watcher.stop() }
        let record = withLock { records[key] }
        let watch = withLock { watches[key] }

        let checked = Date()
        var askedWatcher = false
        let decision = FolderWalkPolicy.decide(
            record: record, cursor: cursor, roots: identities, hasPendingRetries: hasPendingRetries
        ) {
            askedWatcher = true
            // No watcher (it could not start), or one started on other folders: changed.
            guard let watch, watch.roots == identities else { return true }
            return watch.watcher.isDirty
        }
        var metadata: Logger.Metadata = ["source": .string(source)]
        if askedWatcher { metadata["check_ms"] = .stringConvertible(Int(Date().timeIntervalSince(checked) * 1_000)) }
        switch decision {
        case .skip:
            metadata["skipped_walk"] = .stringConvertible(true)
            CotabbyLogger.app.debug("Folder walk skipped", metadata: metadata)
            return .skip
        case let .walk(reason):
            // The old record describes a walk this one replaces; if this one fails or is cut short
            // before `finish`, the next sync must walk too.
            withLock { records[key] = nil }
            prepareWatcher(for: key, roots: identities, paths: paths, existing: watch, isReadableFile: isReadableFile)
            metadata["skipped_walk"] = .stringConvertible(false)
            metadata["reason"] = .string(reason.rawValue)
            CotabbyLogger.app.debug("Folder walk", metadata: metadata)
            return .walk(Walk(key: key, roots: identities))
        }
    }

    /// Records a walk that produced `page` after reading after `cursor`.
    func finish(_ walk: Walk, listingComplete: Bool, page: MemoryReadPage, cursor: String?) {
        // A folder that could not be identified when the walk started cannot be compared later.
        guard let roots = walk.roots else { return }
        let record = FolderWalkRecord(
            roots: roots, listingComplete: listingComplete, readThrough: !page.hasMore,
            nextCursor: page.nextCursor ?? cursor
        )
        withLock { records[walk.key] = record }
    }

    /// Forgets the records and stops the watchers of every source not in `sources` (switched off).
    func retainOnly(sources: Set<String>) {
        let dropped = withLock { () -> [Watch] in
            records = records.filter { sources.contains($0.key.source) }
            let keys = watches.keys.filter { !sources.contains($0.source) }
            return keys.compactMap { watches.removeValue(forKey: $0) }
        }
        dropped.forEach { $0.watcher.stop() }
    }

    /// Forgets every record and stops every watcher (memory stopped).
    func dropAll() {
        retainOnly(sources: [])
    }

    /// Makes sure a clean watcher runs on the folders a walk is about to read: the running one,
    /// marked clean, when it was started on the same folders; else a new one. Folders that cannot
    /// be identified or are not all local get none, since the policy walks them every time anyway.
    private func prepareWatcher(
        for key: Key, roots: [FolderIdentity]?, paths: [String], existing: Watch?,
        isReadableFile: @escaping @Sendable (String) -> Bool
    ) {
        if let existing, let roots, existing.roots == roots {
            existing.watcher.markClean()
            return
        }
        var replacement: Watch?
        if let roots, !roots.isEmpty, roots.allSatisfy(\.isLocal) {
            let watcher = makeWatcher(paths) { path, flags in
                FolderEventFilter.isRelevant(path: path, flags: flags, roots: paths, isReadableFile: isReadableFile)
            }
            replacement = watcher.map { Watch(roots: roots, watcher: $0) }
        }
        let replaced = withLock { () -> Watch? in
            let old = watches[key]
            watches[key] = replacement
            return old
        }
        replaced?.watcher.stop()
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

    /// The real path of `path` (`realpath(3)`: symlinks resolved, `/var` as `/private/var`, the way
    /// FSEvents reports paths), or `path` itself when it does not exist. `URL.resolvingSymlinksInPath`
    /// is not used: it turns `/private/var` back into `/var`.
    static func realPath(_ path: String) -> String {
        // `realpath` mallocs the result when given no buffer; it is copied, then freed.
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A folder's identity on disk: its device and inode (`stat`) and whether its volume is local.
    /// Nil when the folder cannot be `stat`ed (gone, or refused).
    static func identity(of path: String) -> FolderIdentity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let isLocal = (try? URL(fileURLWithPath: path, isDirectory: true)
            .resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? false
        return FolderIdentity(
            path: path, device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino), isLocal: isLocal
        )
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
