import Foundation

/// File overview:
/// The rule deciding whether a memory reader may skip walking its folders on a sync, because nothing
/// under them changed since its last walk.
///
/// The documents folder and the cloud drives are read by walking every item under them (about
/// 117,000 in a real `~/Documents`, 215,000 in a real iCloud Drive), which cost about 8 s of CPU on
/// every 15-minute sync and nearly always found nothing new. A live FSEvents stream started just
/// before each walk (`FolderChangeWatcher`) says whether anything a reader would read changed since.
/// This type holds only the decision, so every case in which skipping would miss a file is pinned by
/// a unit test without touching the disk; `FolderWalkGate` gathers its inputs and keeps the records.
///
/// A skip is safe only when the reader would find nothing a walk finds. That holds when:
/// - the last walk listed every folder (an unreadable subfolder can become readable without any
///   change the watcher reports, such as Full Disk Access being granted);
/// - it read through to the end (a page limit or the sync's time budget left files for later);
/// - the sync stored that walk's last page, which shows as the cursor the reader is now asked to
///   read after being the one that page handed back (a cancelled sync drops its page, a reset memory
///   clears the cursor, a changed folder setting starts afresh);
/// - nothing waits to be retried (a cloud file that could not be read last time);
/// - the folders are the same ones, on a local volume;
/// - and the watcher saw no relevant change since the last walk started.

/// One folder a reader walks, as the gate identifies it: the same path can be a different folder
/// (deleted and made again, a volume swapped), and only a local volume reports every change.
nonisolated struct FolderIdentity: Equatable, Sendable {
    /// The real path (`realpath`), as FSEvents reports paths.
    let path: String
    let device: UInt64
    let inode: UInt64
    /// False for a network volume: FSEvents never sees what other machines change there.
    let isLocal: Bool
}

/// What a reader's last walk left behind, kept per source and set of folders (`FolderWalkGate`).
nonisolated struct FolderWalkRecord: Equatable, Sendable {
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
        case notLocal = "not_local"
        case changed
    }

    /// Whether the reader may skip its walk.
    ///
    /// - Parameters:
    ///   - record: what the last walk of these folders left; nil when none ran since launch.
    ///   - cursor: the cursor the reader is asked to read after now.
    ///   - roots: the folders as they are now; nil when one of them could not be identified.
    ///   - hasPendingRetries: files the cursor holds to try again, which only a walk reads.
    ///   - isDirty: whether the watcher started with the last walk saw a relevant change (true
    ///     when there is none). Called last, and only when every other condition allows a skip,
    ///     since it is the one input that costs a round trip to `fseventsd`.
    static func decide(
        record: FolderWalkRecord?,
        cursor: String?,
        roots: [FolderIdentity]?,
        hasPendingRetries: Bool,
        isDirty: () -> Bool
    ) -> Decision {
        guard let record else { return .walk(.noRecord) }
        guard record.listingComplete else { return .walk(.lastListingIncomplete) }
        guard record.readThrough else { return .walk(.lastWalkUnfinished) }
        guard record.nextCursor == cursor else { return .walk(.cursorMoved) }
        guard !hasPendingRetries else { return .walk(.pendingRetries) }
        guard let roots, !roots.isEmpty, roots == record.roots else { return .walk(.rootsChanged) }
        guard roots.allSatisfy(\.isLocal) else { return .walk(.notLocal) }
        guard !isDirty() else { return .walk(.changed) }
        return .skip
    }
}
