import Foundation
import XCTest
@testable import Cotabby

/// Pins when a folder-walking memory reader may skip its walk. A wrong skip leaves a file out of
/// memory without any error, so every condition that must force a walk has its own case, and the
/// journal (the one costly input) is asked only when nothing else already decided.
final class FolderWalkPolicyTests: XCTestCase {
    private let folder = FolderIdentity(path: "/Users/me/Documents", device: 16_777_230, inode: 1_234,
                                        journalID: "BBDE1145-3DDE-4A3C-8D1D-0B5CB00F8539", isLocal: true)

    private func record(
        startEventID: UInt64 = 100, roots: [FolderIdentity]? = nil, listingComplete: Bool = true,
        readThrough: Bool = true, nextCursor: String? = "1790000000.0"
    ) -> FolderWalkRecord {
        FolderWalkRecord(startEventID: startEventID, roots: roots ?? [folder], listingComplete: listingComplete,
                         readThrough: readThrough, nextCursor: nextCursor)
    }

    /// Decides with the journal answering `changed`, and reports which event ID it was asked about
    /// (nil when it was not asked).
    private func decide(
        _ record: FolderWalkRecord?, cursor: String? = "1790000000.0", roots: [FolderIdentity]?? = .none,
        pending: Bool = false, changed: Bool = false
    ) -> (decision: FolderWalkPolicy.Decision, askedSince: UInt64?) {
        var askedSince: UInt64?
        let decision = FolderWalkPolicy.decide(
            record: record, cursor: cursor, roots: roots ?? [folder], hasPendingRetries: pending
        ) { since in
            askedSince = since
            return changed
        }
        return (decision, askedSince)
    }

    func test_anUnchangedFolderAfterACompleteWalkIsSkipped() {
        let result = decide(record())
        XCTAssertEqual(result.decision, .skip)
        XCTAssertEqual(result.askedSince, 100, "asked about everything since the last walk started")
    }

    func test_aChangeInTheJournalWalks() {
        XCTAssertEqual(decide(record(), changed: true).decision, .walk(.changed))
    }

    func test_noWalkSinceLaunchWalks() {
        let result = decide(nil)
        XCTAssertEqual(result.decision, .walk(.noRecord))
        XCTAssertNil(result.askedSince, "the journal is not asked")
    }

    /// A subfolder that could not be read can become readable (Full Disk Access granted) without
    /// any change the journal records.
    func test_anIncompleteListingWalks() {
        let result = decide(record(listingComplete: false))
        XCTAssertEqual(result.decision, .walk(.lastListingIncomplete))
        XCTAssertNil(result.askedSince)
    }

    /// A page limit or the sync's time budget left files for later.
    func test_aWalkThatDidNotReadThroughWalks() {
        let result = decide(record(readThrough: false))
        XCTAssertEqual(result.decision, .walk(.lastWalkUnfinished))
        XCTAssertNil(result.askedSince)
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
        XCTAssertNil(result.askedSince)
    }

    /// The same path can be a different folder: deleted and made again, or another volume mounted
    /// there. A folder that cannot be identified, or none at all, cannot be compared.
    func test_differentOrUnidentifiedFoldersWalk() {
        let remade = FolderIdentity(path: folder.path, device: folder.device, inode: 9_999,
                                    journalID: folder.journalID, isLocal: true)
        XCTAssertEqual(decide(record(), roots: .some([remade])).decision, .walk(.rootsChanged))
        let otherJournal = FolderIdentity(path: folder.path, device: folder.device, inode: folder.inode,
                                          journalID: "00000000-0000-0000-0000-000000000000", isLocal: true)
        XCTAssertEqual(decide(record(), roots: .some([otherJournal])).decision, .walk(.rootsChanged),
                       "a purged or replaced journal makes old event IDs meaningless")
        XCTAssertEqual(decide(record(), roots: .some(nil)).decision, .walk(.rootsChanged))
        XCTAssertEqual(decide(record(roots: []), roots: .some([])).decision, .walk(.rootsChanged))
        let second = FolderIdentity(path: "/Users/me/Notes", device: folder.device, inode: 5,
                                    journalID: folder.journalID, isLocal: true)
        XCTAssertEqual(decide(record(), roots: .some([folder, second])).decision, .walk(.rootsChanged),
                       "a new account folder of a drive")
    }

    /// The journal never sees what another machine changes on a network volume, and a volume
    /// without a journal cannot answer at all.
    func test_aFolderTheJournalCannotCoverWalks() {
        let network = FolderIdentity(path: "/Volumes/share/Notes", device: 50, inode: 2,
                                     journalID: folder.journalID, isLocal: false)
        let unjournaled = FolderIdentity(path: "/Volumes/stick/Notes", device: 51, inode: 2,
                                         journalID: nil, isLocal: true)
        for root in [network, unjournaled] {
            let result = decide(record(roots: [root]), roots: .some([root]))
            XCTAssertEqual(result.decision, .walk(.notJournaled))
            XCTAssertNil(result.askedSince)
        }
    }
}
