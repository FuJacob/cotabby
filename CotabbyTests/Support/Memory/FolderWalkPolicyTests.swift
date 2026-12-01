import Foundation
import XCTest
@testable import Cotabby

/// Pins when a folder-walking memory reader may skip its walk. A wrong skip leaves a file out of
/// memory without any error, so every condition that must force a walk has its own case, and the
/// watcher (the one costly input) is asked only when nothing else already decided.
final class FolderWalkPolicyTests: XCTestCase {
    private let folder = FolderIdentity(path: "/Users/me/Documents", device: 16_777_230, inode: 1_234, isLocal: true)

    private func record(
        roots: [FolderIdentity]? = nil, listingComplete: Bool = true,
        readThrough: Bool = true, nextCursor: String? = "1790000000.0"
    ) -> FolderWalkRecord {
        FolderWalkRecord(roots: roots ?? [folder], listingComplete: listingComplete,
                         readThrough: readThrough, nextCursor: nextCursor)
    }

    /// Decides with the watcher answering `changed`, and reports whether it was asked.
    private func decide(
        _ record: FolderWalkRecord?, cursor: String? = "1790000000.0", roots: [FolderIdentity]?? = .none,
        pending: Bool = false, changed: Bool = false
    ) -> (decision: FolderWalkPolicy.Decision, asked: Bool) {
        var asked = false
        let decision = FolderWalkPolicy.decide(
            record: record, cursor: cursor, roots: roots ?? [folder], hasPendingRetries: pending
        ) {
            asked = true
            return changed
        }
        return (decision, asked)
    }

    func test_anUnchangedFolderAfterACompleteWalkIsSkipped() {
        let result = decide(record())
        XCTAssertEqual(result.decision, .skip)
        XCTAssertTrue(result.asked, "the watcher started with the last walk is asked")
    }

    func test_aChangeTheWatcherSawWalks() {
        XCTAssertEqual(decide(record(), changed: true).decision, .walk(.changed))
    }

    func test_noWalkSinceLaunchWalks() {
        let result = decide(nil)
        XCTAssertEqual(result.decision, .walk(.noRecord))
        XCTAssertFalse(result.asked, "the watcher is not asked")
    }

    /// A subfolder that could not be read can become readable (Full Disk Access granted) without
    /// any change the watcher reports.
    func test_anIncompleteListingWalks() {
        let result = decide(record(listingComplete: false))
        XCTAssertEqual(result.decision, .walk(.lastListingIncomplete))
        XCTAssertFalse(result.asked)
    }

    /// A page limit or the sync's time budget left files for later.
    func test_aWalkThatDidNotReadThroughWalks() {
        let result = decide(record(readThrough: false))
        XCTAssertEqual(result.decision, .walk(.lastWalkUnfinished))
        XCTAssertFalse(result.asked)
    }

    /// The last walk's page was not stored (a cancelled sync drops it), memory was reset, or the
    /// cursor is otherwise not the one that walk handed back.
    func test_aCursorOtherThanTheOneTheLastWalkHandedBackWalks() {
        XCTAssertEqual(decide(record(), cursor: "1780000000.0").decision, .walk(.cursorMoved))
        XCTAssertEqual(decide(record(), cursor: nil).decision, .walk(.cursorMoved))
        XCTAssertEqual(decide(record(nextCursor: nil), cursor: "1790000000.0").decision, .walk(.cursorMoved))
        XCTAssertEqual(decide(record(nextCursor: nil), cursor: nil).decision, .skip,
                       "a first sync that found nothing keeps the empty cursor")
    }

    func test_filesWaitingToBeRetriedWalk() {
        let result = decide(record(), pending: true)
        XCTAssertEqual(result.decision, .walk(.pendingRetries))
        XCTAssertFalse(result.asked)
    }

    /// The same path can be a different folder: deleted and made again, or another volume mounted
    /// there. A folder that cannot be identified, or none at all, cannot be compared.
    func test_differentOrUnidentifiedFoldersWalk() {
        let remade = FolderIdentity(path: folder.path, device: folder.device, inode: 9_999, isLocal: true)
        XCTAssertEqual(decide(record(), roots: .some([remade])).decision, .walk(.rootsChanged))
        let otherVolume = FolderIdentity(path: folder.path, device: 99, inode: folder.inode, isLocal: true)
        XCTAssertEqual(decide(record(), roots: .some([otherVolume])).decision, .walk(.rootsChanged))
        XCTAssertEqual(decide(record(), roots: .some(nil)).decision, .walk(.rootsChanged))
        XCTAssertEqual(decide(record(roots: []), roots: .some([])).decision, .walk(.rootsChanged))
        let second = FolderIdentity(path: "/Users/me/Notes", device: folder.device, inode: 5, isLocal: true)
        XCTAssertEqual(decide(record(), roots: .some([folder, second])).decision, .walk(.rootsChanged),
                       "a new account folder of a drive")
    }

    /// FSEvents never sees what another machine changes on a network volume.
    func test_aFolderOnANetworkVolumeWalks() {
        let network = FolderIdentity(path: "/Volumes/share/Notes", device: 50, inode: 2, isLocal: false)
        let result = decide(record(roots: [network]), roots: .some([network]))
        XCTAssertEqual(result.decision, .walk(.notLocal))
        XCTAssertFalse(result.asked)
    }
}
