import CoreServices
import Foundation

/// File overview:
/// Asks macOS's file-system event journal (FSEvents) whether anything changed under a set of
/// folders since a given event, so a memory reader can skip walking folders that did not change
/// (`FolderWalkPolicy`, `FolderWalkGate`).
///
/// `fseventsd` records every change on a local volume with an ever-growing event ID and keeps that
/// history on disk. A stream created with `sinceWhen: X` first replays the recorded events after X
/// under the watched paths, then sends one event flagged `HistoryDone`. This type opens such a
/// stream, waits for the replay, and closes it again: it never watches live. Directory-level events
/// are enough (only "something changed" matters, not what), so the stream is created without
/// `FileEvents` and the replay stays small.
///
/// Every doubt answers "changed", since that only costs the walk this exists to avoid, while a wrong
/// "unchanged" would leave a file out of memory: an event of any kind (including the ones that say
/// the journal lost track: `MustScanSubDirs`, `UserDropped`, `KernelDropped`, `EventIdsWrapped`,
/// `RootChanged`), a stream that cannot be created or started, and a replay that does not finish
/// within `timeout` (replaying a long stretch of a busy disk's history can take longer than the walk).
///
/// A replay ends only once the journal has moved past the ID it starts from. Asked about the very
/// newest ID on a quiet disk, it waited up to 15 s on a real Mac for some other change to happen.
/// The gate asks about IDs read at least one sync earlier, so this does not arise there, and if it
/// does the timeout turns it into a walk.

/// The journal as the gate uses it; a seam so reader tests can say "changed" or "unchanged" without
/// waiting on `fseventsd`.
nonisolated protocol FolderChangeJournaling: Sendable {
    /// The newest event ID on the system. An event that has happened but is not yet in the journal
    /// gets a later ID, so it still counts as "since" this one.
    var currentEventID: UInt64 { get }
    /// Whether anything changed under `paths` (symlinks resolved) after `eventID`.
    func hasChanges(under paths: [String], since eventID: UInt64) -> Bool
}

nonisolated struct FolderChangeJournal: FolderChangeJournaling {
    /// The longest the replay may take before the answer is "changed". Replays of a short window
    /// took 15 to 140 ms on a real Mac (a replay from event 0 did not finish in 10 s, which is why
    /// the gate moves its event ID forward on every skip); the walk this saves takes 3 to 5 s.
    var timeout: TimeInterval = 3

    var currentEventID: UInt64 { FSEventsGetCurrentEventId() }

    func hasChanges(under paths: [String], since eventID: UInt64) -> Bool {
        guard !paths.isEmpty else { return true }
        let replay = HistoryReplay()
        // The stream's `info` pointer is the replay box. FSEvents takes its own reference through
        // the `retain` callback and drops it through `release` when the stream is released, so the
        // box outlives every callback no matter when this function returns. `passUnretained` hands
        // over a pointer without a reference of its own; `replay` holds this function's reference.
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(replay).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<HistoryReplay>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<HistoryReplay>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        // A C function pointer: the closure captures nothing and reaches its state only through
        // `info`. Without `UseCFTypes`, `eventPaths` is a C array of C strings, which is never read.
        let callback: FSEventStreamCallback = { _, info, count, _, flags, _ in
            guard let info else { return }
            let replay = Unmanaged<HistoryReplay>.fromOpaque(info).takeUnretainedValue()
            for index in 0..<count {
                replay.note(flags[index])
            }
        }
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &context, paths as CFArray, eventID, 0,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)
        ) else { return true }
        // A private serial queue: callbacks run there one at a time, and tearing the stream down on
        // the same queue waits for a callback in progress, after which `Invalidate` guarantees no
        // more. Stop (only once started), invalidate, then release is the order FSEvents requires.
        let queue = DispatchQueue(label: "com.cotabby.memory.folder-change-journal")
        FSEventStreamSetDispatchQueue(stream, queue)
        let started = FSEventStreamStart(stream)
        defer {
            queue.sync {
                if started { FSEventStreamStop(stream) }
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
        }
        guard started, replay.wait(timeout: timeout) else { return true }
        return replay.sawChange
    }
}

/// The state one history replay builds on the stream's queue and the caller reads: whether any
/// event arrived, and whether the answer is known (an event, or the end of the replay). Locked,
/// since the queue writes while the caller's thread reads.
private nonisolated final class HistoryReplay: @unchecked Sendable {
    private let lock = NSLock()
    private let answered = DispatchSemaphore(value: 0)
    private var changed = false
    private var isAnswered = false

    var sawChange: Bool {
        lock.lock()
        defer { lock.unlock() }
        return changed
    }

    /// One event of the replay. Any event other than the end of the replay is a change (the
    /// stream only delivers events under its paths), and answers at once: there is no need to wait
    /// for the rest of the history.
    func note(_ flags: FSEventStreamEventFlags) {
        lock.lock()
        if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) == 0 { changed = true }
        let signal = !isAnswered
        isAnswered = true
        lock.unlock()
        if signal { answered.signal() }
    }

    /// Waits for the answer; false when it did not come in time.
    func wait(timeout: TimeInterval) -> Bool {
        answered.wait(timeout: .now() + timeout) == .success
    }
}
