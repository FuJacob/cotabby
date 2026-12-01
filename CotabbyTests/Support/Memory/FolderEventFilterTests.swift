import CoreServices
import Foundation
import XCTest
@testable import Cotabby

/// Pins which file-system events under a memory reader's folders count as a change. Counting too
/// little leaves a file out of memory; counting too much only costs a walk, so every rule that
/// ignores an event has a case, and so does each case the filter must count when in doubt.
final class FolderEventFilterTests: XCTestCase {
    private static func flags(_ values: Int...) -> FSEventStreamEventFlags {
        FSEventStreamEventFlags(values.reduce(0, |))
    }

    private let file = flags(kFSEventStreamEventFlagItemIsFile, kFSEventStreamEventFlagItemCreated,
                             kFSEventStreamEventFlagItemModified, kFSEventStreamEventFlagItemXattrMod)
    private let newFolder = flags(kFSEventStreamEventFlagItemIsDir, kFSEventStreamEventFlagItemCreated,
                                  kFSEventStreamEventFlagItemXattrMod)

    /// The documents reader's types.
    private func relevant(_ relativePath: String?, _ flags: FSEventStreamEventFlags) -> Bool {
        FolderEventFilter.isRelevant(relativePath: relativePath, flags: flags) {
            DocumentsHistoryReader.textSuffixes.contains(($0 as NSString).pathExtension.lowercased())
        }
    }

    func test_aFileTheReaderReadsCounts() {
        XCTAssertTrue(relevant("note.md", file))
        XCTAssertTrue(relevant("Clients/Acme/Notes.TXT", file), "types match whatever their case")
        XCTAssertTrue(relevant("old.md", Self.flags(kFSEventStreamEventFlagItemIsFile, kFSEventStreamEventFlagItemRemoved)),
                      "a removed note: memory forgets it")
        XCTAssertTrue(relevant("moved.md", Self.flags(kFSEventStreamEventFlagItemIsFile, kFSEventStreamEventFlagItemRenamed)))
        XCTAssertTrue(relevant("link.md", Self.flags(kFSEventStreamEventFlagItemIsSymlink, kFSEventStreamEventFlagItemCreated)))
    }

    func test_filesTheReaderNeverReadsAreIgnored() {
        XCTAssertFalse(relevant("x.png", file))
        XCTAssertFalse(relevant("Icons/pack/icon.icns", file))
        XCTAssertFalse(relevant("note.md.sb-475de693-sfGPNF", file), "an atomic save's temporary file")
        XCTAssertFalse(relevant("Makefile", file))
    }

    func test_hiddenItemsAreIgnored() {
        XCTAssertFalse(relevant(".DS_Store", file))
        XCTAssertFalse(relevant("Clients/.DS_Store", file))
        XCTAssertFalse(relevant(".git/notes.md", file), "inside a hidden folder, even a readable type")
        XCTAssertFalse(relevant("repo/.obsidian/workspace.md", file))
        XCTAssertFalse(relevant(".git", newFolder))
    }

    /// A folder moved in brings its files, and one removed takes them; one whose only change is its
    /// metadata changes nothing a walk finds.
    func test_foldersCountWhenTheyAppearMoveOrGo() {
        XCTAssertTrue(relevant("Clients", newFolder))
        XCTAssertTrue(relevant("Clients", Self.flags(kFSEventStreamEventFlagItemIsDir, kFSEventStreamEventFlagItemRenamed)))
        XCTAssertTrue(relevant("Clients", Self.flags(kFSEventStreamEventFlagItemIsDir, kFSEventStreamEventFlagItemRemoved)))
        XCTAssertFalse(relevant("Clients", Self.flags(kFSEventStreamEventFlagItemIsDir, kFSEventStreamEventFlagItemXattrMod)))
        XCTAssertFalse(relevant("Clients", Self.flags(kFSEventStreamEventFlagItemIsDir, kFSEventStreamEventFlagItemInodeMetaMod,
                                                      kFSEventStreamEventFlagItemChangeOwner, kFSEventStreamEventFlagItemFinderInfoMod)))
        XCTAssertFalse(relevant("", Self.flags(kFSEventStreamEventFlagItemIsDir, kFSEventStreamEventFlagItemXattrMod)),
                       "the root's own metadata")
        XCTAssertTrue(relevant("", Self.flags(kFSEventStreamEventFlagItemIsDir, kFSEventStreamEventFlagItemRemoved)))
    }

    /// When FSEvents says it lost track, or an event cannot be placed, it counts.
    func test_doubtCounts() {
        for lost in [kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagUserDropped,
                     kFSEventStreamEventFlagKernelDropped, kFSEventStreamEventFlagEventIdsWrapped,
                     kFSEventStreamEventFlagRootChanged, kFSEventStreamEventFlagUnmount] {
            XCTAssertTrue(relevant(".DS_Store", Self.flags(lost)), "lost track: \(lost)")
        }
        XCTAssertTrue(relevant(nil, file), "a path under no root")
        XCTAssertTrue(relevant("something", Self.flags(kFSEventStreamEventFlagNone)), "no item type")
    }

    func test_pathsAreMadeRelativeToTheirRoot() {
        let roots = ["/Users/me/Library/CloudStorage/GoogleDrive-a", "/Users/me/Library/CloudStorage/GoogleDrive-b"]
        XCTAssertEqual(FolderEventFilter.relativePath(of: "/Users/me/Library/CloudStorage/GoogleDrive-b/x/y.md", under: roots), "x/y.md")
        XCTAssertEqual(FolderEventFilter.relativePath(of: "/Users/me/Library/CloudStorage/GoogleDrive-a/", under: roots), "")
        XCTAssertNil(FolderEventFilter.relativePath(of: "/Users/me/Library/CloudStorage/GoogleDrive-ab/y.md", under: roots),
                     "a sibling whose name starts like a root is not under it")
        XCTAssertNil(FolderEventFilter.relativePath(of: "/private/var/x.md", under: ["/var"]))
        XCTAssertTrue(FolderEventFilter.isRelevant(path: "/Elsewhere/x.png", flags: file, roots: roots) { _ in false },
                      "an event outside the roots counts")
        XCTAssertFalse(FolderEventFilter.isRelevant(path: roots[0] + "/.DS_Store", flags: file, roots: roots) { _ in true })
    }
}
