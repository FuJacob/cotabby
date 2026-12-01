import Foundation

/// File overview:
/// The rule deciding whether a memory reader may skip walking its folders on a sync, because nothing
/// under them changed since its last walk.
///
/// The documents folder and the cloud drives are read by walking every item under them (about
/// 117,000 in a real `~/Documents`, 215,000 in a real iCloud Drive), which cost about 8 s of CPU on
/// every 15-minute sync and nearly always found nothing new. macOS keeps a journal of file-system
/// changes (FSEvents, asked through `FolderChangeJournal`), which can say "nothing changed under
/// these folders since event X" in milliseconds. This type holds only the decision, so every case
/// in which skipping would miss a file is pinned by a unit test without touching the disk;
/// `FolderWalkGate` gathers its inputs and keeps the records.
///
/// A skip is safe only when the reader would find nothing a walk finds. That holds when:
/// - the last walk listed every folder (an unreadable subfolder can become readable without any
///   change the journal records, such as Full Disk Access being granted);
/// - it read through to the end (a page limit or the sync's time budget left files for later);
/// - the sync stored that walk's last page, which shows as the cursor the reader is now asked to
///   read after being the one that page handed back (a cancelled sync drops its page, a reset memory
///   clears the cursor, a changed folder setting starts afresh);
/// - nothing waits to be retried (a cloud file that could not be read last time);
/// - the folders are the same ones, on a local volume whose journal is still the same journal;
/// - and the journal has no event under them since the last walk started.

/// One folder a reader walks, as the gate identifies it: the same path can be a different folder
/// (deleted and made again, a volume swapped), and only a local volume with an FSEvents journal can
/// answer "what changed".
nonisolated struct FolderIdentity: Equatable, Sendable {
    /// The path with symlinks resolved, as FSEvents reports paths.
    let path: String
    let device: UInt64
    let inode: UInt64
    /// The volume's FSEvents journal (`FSEventsCopyUUIDForDevice`); nil when the volume keeps none
    /// (read-only, some external disks). A different UUID means the journal was purged or replaced
    /// and event IDs from before mean nothing.
    let journalID: String?
    /// False for a network volume: the journal never sees what other machines change there.
    let isLocal: Bool

    /// Whether the journal can be trusted to have seen every change to this folder.
    var isJournaled: Bool { isLocal && journalID != nil }
}

/// What a reader's last walk left behind, kept per source and set of folders (`FolderWalkGate`).
nonisolated struct FolderWalkRecord: Equatable, Sendable {
    /// The journal's event ID read just before the walk started, so a change made while it ran is
    /// still "since" this ID next time. Moved forward each time a skip finds nothing newer.
    var startEventID: UInt64
    /// The folders as they were when the walk started.
    let roots: [FolderIdentity]
    /// Whether the walk listed every folder under the roots.
    let listingComplete: Bool
    /// Whether the walk's page was the last one (nothing left after it).
    let readThrough: Bool
    /// The cursor the reader will be asked to read after once that page is stored: the page's next
    /// cursor, or the cursor it was read after when the page handed back none.
    let nextCursor: String?
}

nonisolated enum FolderWalkPolicy {
    enum Decision: Equatable {
        case skip
        case walk(Reason)
    }

    /// Why a walk runs, logged so a live log shows why a sync did not skip.
    enum Reason: String, Equatable {
        case noRecord = "no_record"
        case lastListingIncomplete = "last_listing_incomplete"
        case lastWalkUnfinished = "last_walk_unfinished"
        case cursorMoved = "cursor_moved"
        case pendingRetries = "pending_retries"
        case rootsChanged = "roots_changed"
        case notJournaled = "not_journaled"
        case changed
    }

    /// Whether the reader may skip its walk.
    ///
    /// - Parameters:
    ///   - record: what the last walk of these folders left; nil when none ran since launch.
    ///   - cursor: the cursor the reader is asked to read after now.
    ///   - roots: the folders as they are now; nil when one of them could not be identified.
    ///   - hasPendingRetries: files the cursor holds to try again, which only a walk reads.
    ///   - changedSince: asks the journal whether anything changed under the roots since an event
    ///     ID. Called last, and only when every other condition allows a skip, since it is the one
    ///     input that costs a round trip to `fseventsd`.
    static func decide(
        record: FolderWalkRecord?,
        cursor: String?,
        roots: [FolderIdentity]?,
        hasPendingRetries: Bool,
        changedSince: (UInt64) -> Bool
    ) -> Decision {
        guard let record else { return .walk(.noRecord) }
        guard record.listingComplete else { return .walk(.lastListingIncomplete) }
        guard record.readThrough else { return .walk(.lastWalkUnfinished) }
        guard record.nextCursor == cursor else { return .walk(.cursorMoved) }
        guard !hasPendingRetries else { return .walk(.pendingRetries) }
        guard let roots, !roots.isEmpty, roots == record.roots else { return .walk(.rootsChanged) }
        guard roots.allSatisfy(\.isJournaled) else { return .walk(.notJournaled) }
        guard !changedSince(record.startEventID) else { return .walk(.changed) }
        return .skip
    }
}
