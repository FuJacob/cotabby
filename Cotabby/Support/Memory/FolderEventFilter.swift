import CoreServices
import Foundation

/// File overview:
/// Decides which file-system events under a memory reader's folders could change what the reader
/// reads, so only those mark the folders as changed (`FolderChangeWatcher`, `FolderWalkGate`).
///
/// Why a filter: with every event counted, `~/Documents` almost never stayed unchanged for 15
/// minutes. On a real Mac the one event in a typical window was Finder writing a `.DS_Store`. The
/// readers skip hidden items and read only some file types, so changes to those cannot change what
/// a walk finds. Everything else counts, and so does anything the filter cannot place: a missed
/// change leaves a file out of memory, while a needless walk only costs the walk.
///
/// Rules, in order:
/// 1. Events that say FSEvents lost track (`MustScanSubDirs`, dropped events, wrapped IDs, the
///    root moved, a volume mounted or unmounted) count.
/// 2. A path outside every root counts (it cannot be placed).
/// 3. A path with a component under the root starting with "." is ignored: the readers skip hidden
///    files and folders. A hidden item renamed to a visible name still counts, through the event for
///    its new path.
/// 4. A folder counts when it is created, removed or renamed (a folder moved in brings its files),
///    and is ignored when only its metadata or extended attributes changed.
/// 5. A file (or link) counts when the reader would read its type, including when it is removed,
///    since memory then forgets it.
/// 6. An event that names no item type counts.
nonisolated enum FolderEventFilter {
    private static let lostTrack = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
            | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
    )
    private static let folder = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
    private static let folderListingChanged = FSEventStreamEventFlags(
        kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed
    )
    private static let fileLike = FSEventStreamEventFlags(
        kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemIsSymlink | kFSEventStreamEventFlagItemIsHardlink
    )

    /// Whether an event at `path` (absolute, as FSEvents reports it) under `roots` (real paths)
    /// could change what the reader reads. `isReadableFile` says whether the reader reads a file at a
    /// path relative to its root (its type).
    static func isRelevant(
        path: String, flags: FSEventStreamEventFlags, roots: [String], isReadableFile: (String) -> Bool
    ) -> Bool {
        isRelevant(relativePath: relativePath(of: path, under: roots), flags: flags, isReadableFile: isReadableFile)
    }

    /// The rules above, for a path relative to its root ("" for the root itself; nil when the path
    /// is under no root).
    static func isRelevant(
        relativePath: String?, flags: FSEventStreamEventFlags, isReadableFile: (String) -> Bool
    ) -> Bool {
        if flags & lostTrack != 0 { return true }
        guard let relativePath else { return true }
        if relativePath.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return false }
        if flags & folder != 0 { return flags & folderListingChanged != 0 }
        if flags & fileLike != 0 { return isReadableFile(relativePath) }
        return true
    }

    /// `path` relative to the root it is under, without leading or trailing slashes; "" for a root
    /// itself, nil when it is under none.
    static func relativePath(of path: String, under roots: [String]) -> String? {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        for root in roots {
            let base = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
            if trimmed == base { return "" }
            let prefix = base == "/" ? "/" : base + "/"
            if trimmed.hasPrefix(prefix) { return String(trimmed.dropFirst(prefix.count)) }
        }
        return nil
    }
}
