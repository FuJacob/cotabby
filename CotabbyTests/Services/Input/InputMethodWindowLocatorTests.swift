import CoreGraphics
import XCTest
@testable import Cotabby

/// Covers which windows of a window-server list count as an input method's, and where they are.
/// The list is built by hand: no input method has to be installed, and nothing reads the screen.
final class InputMethodWindowLocatorTests: XCTestCase {
    private static let pinyinPath =
        "/System/Library/Input Methods/SCIM.app/Contents/PlugIns/SCIM_Extension.appex/Contents/MacOS/SCIM_Extension"

    private func window(ownedBy pid: pid_t, at bounds: CGRect, alpha: Double = 1) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: NSNumber(value: pid),
            kCGWindowBounds as String: bounds.dictionaryRepresentation as NSDictionary,
            kCGWindowAlpha as String: NSNumber(value: alpha)
        ]
    }

    private func frames(in windows: [[String: Any]]) -> [CGRect] {
        InputMethodWindowLocator.frames(in: windows, primaryDisplayHeight: 900) { pid in
            [1: Self.pinyinPath, 2: "/Applications/Microsoft Word.app/Contents/MacOS/Microsoft Word"][pid]
        }
    }

    /// Bounds arrive top-left based and leave bottom-left based, about the primary display's height
    /// even for a window on another display (here one above and left of the primary).
    func test_frames_convertsAnInputMethodsWindowsToAppKitCoordinates() {
        let list = window(ownedBy: 1, at: CGRect(x: 700, y: 400, width: 300, height: 60))
        let onAnotherDisplay = window(ownedBy: 1, at: CGRect(x: -500, y: -200, width: 300, height: 60))

        XCTAssertEqual(frames(in: [list, onAnotherDisplay]), [
            CGRect(x: 700, y: 440, width: 300, height: 60),
            CGRect(x: -500, y: 1040, width: 300, height: 60)
        ])
    }

    func test_frames_ignoresOtherAppsAndWindowsNobodyCanSee() {
        let bounds = CGRect(x: 700, y: 400, width: 300, height: 60)

        XCTAssertEqual(frames(in: [
            window(ownedBy: 2, at: bounds),
            window(ownedBy: 3, at: bounds),
            window(ownedBy: 1, at: bounds, alpha: 0),
            window(ownedBy: 1, at: .zero),
            [:]
        ]), [], "the host, a process that has exited, a transparent list, an empty one, and a malformed entry")
    }

    /// Input methods load only from an `Input Methods` folder; the input menu is not one of them.
    func test_isInputMethod_isToldByTheFolderItRunsFrom() {
        for path in [
            Self.pinyinPath,
            "/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel",
            "/Users/someone/Library/Input Methods/Example.app/Contents/MacOS/Example"
        ] {
            XCTAssertTrue(InputMethodWindowLocator.isInputMethod(executablePath: path), path)
        }
        for path in [
            "/System/Library/CoreServices/TextInputMenuAgent.app/Contents/MacOS/TextInputMenuAgent",
            "/Applications/Pinyin Notes.app/Contents/MacOS/Pinyin Notes"
        ] {
            XCTAssertFalse(InputMethodWindowLocator.isInputMethod(executablePath: path), path)
        }
    }
}
