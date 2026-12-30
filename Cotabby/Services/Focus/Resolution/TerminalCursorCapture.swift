import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Why a capture gave no cursor, for the debug log and for deciding whether another one could.
nonisolated struct TerminalCursorFailure: Error, Equatable, Sendable {
    let reason: String
    /// Whether the same capture a moment later would fail the same way.
    var isLasting = false
}

/// File overview:
/// Takes one picture of a terminal's text area and finds the cursor in it: the side effect behind
/// `TerminalCursorTracker`, kept apart from it so the tracker's state is testable without a screen.
///
/// Runs under the Screen Recording permission that screen context already uses, and does nothing
/// without it. The picture lives for the length of one call and holds the user's terminal, so it is
/// neither stored nor logged; what leaves here is the cursor's cell and its place on screen.
///
/// The window list and `NSScreen` are read on the main actor. The config files and the scan, which
/// touches every pixel of a full-resolution pane (about 90 ms measured), are on a detached task.
enum TerminalCursorCapture {
    /// Tallest terminal row looked for, in points: well above a 24 pt font's, and lower than all but
    /// the shortest dividers.
    private static let maximumCellHeight: CGFloat = 40

    /// `isWanted` is asked right before the picture is taken, because finding the window takes a while.
    static func measure(
        _ textArea: TerminalTextArea, isWanted: @MainActor () -> Bool
    ) async -> Result<TerminalCursorSighting, TerminalCursorFailure> {
        guard CGPreflightScreenCaptureAccess() else {
            return .failure(.init(reason: "no-screen-recording", isLasting: true))
        }
        let configuration = await Task.detached(priority: .userInitiated) { GhosttyConfiguration.load() }.value
        guard let cursorColor = configuration.cursorColor else {
            return .failure(.init(reason: "cursor-color-unknown", isLasting: true))
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        else { return .failure(.init(reason: "no-shareable-content")) }
        // The front-most of the terminal's windows under the text area's centre, chosen the way the
        // screen-context capture chooses (`CaptureWindowSelector`): ScreenCaptureKit lists windows in
        // no documented order, and a background window of the same terminal can overlap the point.
        let textAreaCenter = CGPoint(x: textArea.frame.midX, y: textArea.frame.midY)
        let appWindows = content.windows.filter {
            $0.owningApplication?.processID == textArea.processIdentifier && $0.isOnScreen
        }
        let windowID = CaptureWindowSelector.select(
            appWindows.map { .init(id: $0.windowID, frame: $0.frame, isActive: $0.isActive) },
            caret: textAreaCenter,
            frontToBack: WindowScreenshotService.frontToBackWindowIDs(for: textArea.processIdentifier)
        )
        guard let window = appWindows.first(where: { $0.windowID == windowID }),
              window.frame.contains(textAreaCenter)
        else { return .failure(.init(reason: "no-window")) }

        // ScreenCaptureKit and Accessibility share global top-left display points; the crop is
        // window-relative. AppKit screen frames have a bottom-left origin on the primary display, so
        // the midpoint is flipped against the primary display's height to find the screen it is on.
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let midpoint = NSPoint(x: textArea.frame.midX, y: primaryHeight - textArea.frame.midY)
        let scale = NSScreen.screens.first(where: { $0.frame.contains(midpoint) })?.backingScaleFactor ?? 2
        let streamConfiguration = SCStreamConfiguration()
        streamConfiguration.sourceRect = CGRect(
            x: textArea.frame.minX - window.frame.minX,
            y: textArea.frame.minY - window.frame.minY,
            width: textArea.frame.width,
            height: textArea.frame.height
        )
        // Native pixels: the cursor's edges are one device pixel wide and would blend away at a lower
        // scale, and the grid is only a whole number of pixels at this one.
        streamConfiguration.width = max(1, Int((textArea.frame.width * scale).rounded(.up)))
        streamConfiguration.height = max(1, Int((textArea.frame.height * scale).rounded(.up)))
        streamConfiguration.showsCursor = false
        // The configured cursor colour is an sRGB value, and on a wide-gamut display a saturated one is
        // painted as different numbers than the config file holds.
        streamConfiguration.colorSpaceName = CGColorSpace.sRGB
        guard isWanted() else { return .failure(.init(reason: "no-longer-wanted", isLasting: true)) }
        guard let image = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: streamConfiguration
        ) else { return .failure(.init(reason: "capture-failed")) }

        let maximumHeight = Int(maximumCellHeight * scale)
        let measurement = await Task.detached(priority: .userInitiated) { () -> TerminalCursorDetector.Measurement? in
            TerminalPixelBuffer(image: image).flatMap {
                TerminalCursorDetector.measure($0, cursorColor: cursorColor, maximumCellHeight: maximumHeight)
            }
        }.value
        guard let measurement else { return .failure(.init(reason: "cursor-not-found")) }
        // Ghostty rounds its padding down to whole pixels.
        let paddingLeft = Int(configuration.paddingLeft * scale)
        guard let cell = measurement.cell(
            paddingLeft: paddingLeft, paddingRight: Int(configuration.paddingRight * scale)
        ) else { return .failure(.init(reason: "not-on-a-cell-edge")) }
        return .success(TerminalCursorSighting(
            cell: cell,
            caretRect: CGRect(
                x: textArea.frame.minX + CGFloat(paddingLeft + cell.column * measurement.columnPitch) / scale,
                y: textArea.frame.minY + CGFloat(measurement.cursorTop) / scale,
                width: 0,
                height: CGFloat(measurement.rowPitch) / scale
            ),
            cellWidth: CGFloat(measurement.columnPitch) / scale
        ))
    }
}
