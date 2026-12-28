import CoreGraphics
import Darwin
import Foundation

/// File overview:
/// Finds the windows input methods have on screen, which is where their candidate lists are.
///
/// Why this exists as its own boundary: `OverlayController` keeps the suggestion card clear of a
/// candidate list (`MirrorOverlayLayout.panelFrame(clearOf:)`), but no API tells one app where
/// another app's input method drew its list. The window server's list does, and reading it is a
/// side effect that does not belong in the layout rule or the panel controller. Only bounds, owner
/// and opacity are read, never a window's title or contents, so no Screen Recording access is needed.
///
/// Stateless. Each call asks the window server afresh, which takes a millisecond or two on the main
/// thread, so callers ask once per presentation rather than on a timer.
enum InputMethodWindowLocator {
    /// The frames, in AppKit screen coordinates, of every visible window an input method owns.
    static func visibleWindowFrames() -> [CGRect] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return frames(
            in: windows,
            primaryDisplayHeight: CGDisplayBounds(CGMainDisplayID()).height,
            executablePath: executablePath(of:)
        )
    }

    /// The pure half of `visibleWindowFrames`: which entries of a window list belong to an input
    /// method, and where they are. The window server reports top-left coordinates about the primary
    /// display whichever display a window is on, so one flip is right for all of them.
    static func frames(
        in windows: [[String: Any]],
        primaryDisplayHeight: CGFloat,
        executablePath: (pid_t) -> String?
    ) -> [CGRect] {
        windows.compactMap { info in
            guard let owner = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), !rect.isEmpty,
                  // An input method may keep its list's window ordered in but transparent.
                  (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let path = executablePath(owner), isInputMethod(executablePath: path) else { return nil }
            return DisplayCoordinateConverter.flippedBetweenAppKitAndCoreGraphics(
                rect, primaryDisplayHeight: primaryDisplayHeight
            )
        }
    }

    /// Whether a process is an input method, told by where it runs from: macOS loads input methods
    /// only from the `Input Methods` folder of the system, local or user Library. Matching names or
    /// bundle identifiers instead would need a list of vendors, and also catches system helpers that
    /// draw no candidates, such as the input menu in the menu bar.
    static func isInputMethod(executablePath: String) -> Bool {
        executablePath.contains("/Library/Input Methods/")
    }

    /// The executable a process runs, or nil when it has already exited.
    private static func executablePath(of processIdentifier: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE, a C macro Swift does not import.
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(processIdentifier, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(bytes: buffer.prefix(Int(length)), encoding: .utf8)
    }
}
