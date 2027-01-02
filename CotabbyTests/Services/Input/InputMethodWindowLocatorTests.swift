import CoreGraphics
import XCTest
@testable import Cotabby

/// Covers which windows of a window-server list count as an input method's, and where they are.
/// The list is built by hand: no input method has to be installed, and nothing reads the screen.
final class InputMethodWindowLocatorTests: XCTestCase {
    private static let pinyinPath =
        "/System/Library/Input Methods/SCIM.app/Contents/PlugIns/SCIM_Extension.appex/Contents/MacOS/SCIM_Extension"

    private func window(ownedBy pid: pid_t, at bounds: CGRect, alpha: Double = 1, layer: Int = 1) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: NSNumber(value: pid),
            kCGWindowBounds as String: bounds.dictionaryRepresentation as NSDictionary,
            kCGWindowAlpha as String: NSNumber(value: alpha),
            kCGWindowLayer as String: NSNumber(value: layer)
        ]
    }

    private func display(_ bounds: CGRect, primaryHeight: CGFloat) -> DisplayGeometry {
        DisplayGeometry(
            appKitFrame: DisplayCoordinateConverter.flippedBetweenAppKitAndCoreGraphics(
                bounds, primaryDisplayHeight: primaryHeight
            ),
            coreGraphicsBounds: bounds, backingScaleFactor: 2
        )
    }

    /// The first of `displayBounds` is the primary display.
    private func frames(
        in windows: [[String: Any]], displayBounds: [CGRect] = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
    ) -> [CGRect] {
        let primaryHeight = displayBounds[0].height
        return InputMethodWindowLocator.frames(
            in: windows, primaryDisplayHeight: primaryHeight,
            displays: displayBounds.map { display($0, primaryHeight: primaryHeight) }
        ) { pid in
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

    /// An input method's settings window sits on the normal layer, perhaps hidden behind the host, and
    /// a see-through helper covers a screen. Neither may move the card, nor hide the real list.
    func test_frames_ignoresAnInputMethodsSettingsAndScreenSizedHelpers() {
        let list = window(ownedBy: 1, at: CGRect(x: 700, y: 400, width: 300, height: 60))
        let settings = window(ownedBy: 1, at: CGRect(x: 600, y: 350, width: 500, height: 300), layer: 0)
        let helper = window(ownedBy: 1, at: CGRect(x: 0, y: 0, width: 1440, height: 900), layer: 25)

        XCTAssertEqual(frames(in: [settings, helper, list]), [CGRect(x: 700, y: 440, width: 300, height: 60)])
    }

    /// Half a screen means the screen the window is on, whichever display is the primary one. The
    /// conversion to AppKit coordinates is still about the primary display.
    func test_frames_judgesAWindowsSizeByTheDisplayItIsOn() {
        let small = CGSize(width: 1280, height: 720)
        let large = CGSize(width: 2560, height: 1440)

        let tallList = window(ownedBy: 1, at: CGRect(x: 1500, y: 600, width: 300, height: 380))
        XCTAssertEqual(
            frames(in: [tallList], displayBounds: [
                CGRect(origin: .zero, size: small), CGRect(origin: CGPoint(x: 1280, y: 0), size: large)
            ]),
            [CGRect(x: 1500, y: -260, width: 300, height: 380)]
        )

        let helperOnSmallDisplay = window(ownedBy: 1, at: CGRect(origin: CGPoint(x: 2560, y: 0), size: small), layer: 25)
        XCTAssertEqual(
            frames(in: [helperOnSmallDisplay], displayBounds: [
                CGRect(origin: .zero, size: large), CGRect(origin: CGPoint(x: 2560, y: 0), size: small)
            ]),
            []
        )
    }

    /// A vertical list can be over half a small screen tall, and there is still room for the card beside it.
    func test_frames_keepsATallNarrowListOnASmallDisplay() {
        let list = window(ownedBy: 1, at: CGRect(x: 2700, y: 100, width: 300, height: 380))
        XCTAssertEqual(
            frames(in: [list], displayBounds: [
                CGRect(x: 0, y: 0, width: 2560, height: 1440), CGRect(x: 2560, y: 0, width: 1280, height: 720)
            ]),
            [CGRect(x: 2700, y: 960, width: 300, height: 380)]
        )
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
