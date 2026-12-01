import CoreServices
import Foundation

/// File overview:
/// Watches a memory reader's folders live through FSEvents and remembers whether anything the reader
/// could read changed since its last walk, so the next sync can skip walking them
/// (`FolderWalkGate`, `FolderWalkPolicy`).
///
/// Why live rather than asking the event history afterwards: replaying FSEvents history for each
/// root on each sync cost `fseventsd` about 0.5 s of CPU per root per 15 minutes on a real Mac, and
/// could not tell a `.DS_Store` from a note, so `~/Documents` almost never looked unchanged. A live
/// stream with file-level events costs nothing while the folders are quiet, and each event's path
/// goes through the reader's filter (`FolderEventFilter`).
///
/// Lifecycle: the gate makes one watcher per source and folder set, started just before a walk, so
/// a change made while the walk runs still counts; `markClean` clears the flag when a later walk
/// starts. The watcher lives across syncs until the gate replaces or drops it (other folders, a
/// source switched off, memory stopped), which calls `stop`.

/// A watcher as the gate uses it; a seam so gate and reader tests can script "changed".
nonisolated protocol FolderChangeWatching: AnyObject, Sendable {
    /// Whether a relevant change happened since the watcher started or was last marked clean.
    /// Delivers events the stream still holds back first.
    var isDirty: Bool { get }
    /// Starts counting afresh, after delivering what the stream still holds back: called as a walk
    /// starts, since the walk itself sees everything changed before it.
    func markClean()
    /// Stops watching for good. Safe to call more than once.
    func stop()
}

nonisolated final class FolderChangeWatcher: FolderChangeWatching, @unchecked Sendable {
    /// How long FSEvents may gather events before delivering them. `NoDefer` delivers the first
    /// event of a quiet period at once, and a sync flushes what is held back, so this only batches
    /// bursts (a folder copied in).
    static let latency: CFTimeInterval = 3

    /// The stream, owned by this watcher from `FSEventStreamCreate` until `stop` releases it.
    private let stream: FSEventStreamRef
    private let queue: DispatchQueue
    private let state: WatchState
    private let lock = NSLock()
    private var stopped = false

    /// Starts watching `roots` (real paths). Nil when the stream cannot be created or started; the
    /// gate then counts the folders as changed and walks.
    ///
    /// - Parameter isRelevant: whether an event (absolute path, flags) can change what the reader
    ///   reads. Runs on the stream's queue.
    init?(roots: [String], isRelevant: @escaping @Sendable (String, FSEventStreamEventFlags) -> Bool) {
        guard !roots.isEmpty else { return nil }
        let state = WatchState(isRelevant: isRelevant)
        // The stream's `info` pointer is the state box, not this watcher, so the stream never keeps
        // the watcher alive and the watcher's deinit cannot run on the stream's queue. FSEvents takes
        // its own reference to the box through `retain` and drops it through `release` when the
        // stream is released; `passUnretained` hands over the pointer without a reference of its own.
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(state).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<WatchState>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<WatchState>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        // A C function pointer: the closure captures nothing and reaches its state only through
        // `info`. Without `UseCFTypes`, `eventPaths` is a C array of C strings, valid only during
        // the callback, so each path is copied into a String there.
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, flags, _ in
            guard let info else { return }
            let state = Unmanaged<WatchState>.fromOpaque(info).takeUnretainedValue()
            let paths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            for index in 0..<count {
                state.note(path: paths[index], flags: flags[index])
            }
        }
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &context, roots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), Self.latency, FSEventStreamCreateFlags(flags)
        ) else { return nil }
        // A private serial queue: callbacks run there one at a time, and `stop` tears the stream
        // down on the same queue, which waits for a callback in progress.
        let queue = DispatchQueue(label: "com.cotabby.memory.folder-change-watcher", qos: .utility)
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            // Never started: invalidate (required once a queue is set) and release, no stop.
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
        self.queue = queue
        self.state = state
    }

    deinit {
        stop()
    }

    var isDirty: Bool {
        flush()
        return state.isDirty
    }

    func markClean() {
        flush()
        state.markClean()
    }

    /// Events delivered so far, relevant or not; lets a test know the stream has caught up.
    var deliveredEvents: Int { state.deliveredEvents }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        stopped = true
        // Stop, invalidate, release: the order FSEvents requires. On the stream's queue, so no
        // callback runs during or after it; releasing the stream drops its reference to the state.
        queue.sync {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    /// Delivers the events the latency is holding back, synchronously, through the callback. It
    /// does not cover a change the kernel has not yet handed to `fseventsd` (tens to hundreds of
    /// milliseconds): such an event arrives later and marks the next sync instead. Under the lock,
    /// so it never runs on a released stream.
    private func flush() {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        FSEventStreamFlushSync(stream)
    }
}

/// What the stream's callback writes and the watcher reads: whether a relevant event arrived since
/// the last `markClean`. Locked, since the stream's queue writes while a sync's thread reads.
private nonisolated final class WatchState: @unchecked Sendable {
    private let isRelevant: @Sendable (String, FSEventStreamEventFlags) -> Bool
    private let lock = NSLock()
    private var dirty = false
    private var delivered = 0

    init(isRelevant: @escaping @Sendable (String, FSEventStreamEventFlags) -> Bool) {
        self.isRelevant = isRelevant
    }

    var isDirty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return dirty
    }

    var deliveredEvents: Int {
        lock.lock()
        defer { lock.unlock() }
        return delivered
    }

    func markClean() {
        lock.lock()
        dirty = false
        lock.unlock()
    }

    /// One event. Once dirty, the rest are only counted: nothing they say can matter before the
    /// next walk, which marks the watcher clean again.
    func note(path: UnsafePointer<CChar>, flags: FSEventStreamEventFlags) {
        lock.lock()
        delivered += 1
        let alreadyDirty = dirty
        lock.unlock()
        guard !alreadyDirty, isRelevant(String(cString: path), flags) else { return }
        lock.lock()
        dirty = true
        lock.unlock()
    }
}
