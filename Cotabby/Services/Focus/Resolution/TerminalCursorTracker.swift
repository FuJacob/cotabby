import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Logging
import ScreenCaptureKit

/// File overview:
/// Keeps the latest pixel-measured cursor of a terminal whose Accessibility element reports none
/// (Ghostty, see `TerminalAppDetector.reportsNoCursor`). The resolver asks on every focus poll;
/// this answers from its cache at once and, when `TerminalCursorCapturePacing` allows it, captures
/// the text area once in the background (ScreenCaptureKit, under the Screen Recording permission
/// screen context already uses), finds the cursor with `TerminalCursorDetector`, and asks focus
/// tracking to resolve again with the new fix.
///
/// Why a service of its own: the resolver is a synchronous, value-typed reduction of one AX poll,
/// while a measurement is async (a window enumeration plus up to four screenshots), must outlive
/// the poll that asked for it, and must be rate limited across polls. Keeping capture, caching and
/// pacing here leaves the resolver one cheap, non-blocking question to ask.
///
/// Owned by `CotabbyAppEnvironment` for the app's lifetime and handed to `FocusSnapshotResolver`
/// through `FocusTrackingModel`/`FocusTracker` as a `TerminalCursorProviding`. `@MainActor` state;
/// the capture is async and the pixel scan runs on a detached task, so the main actor never blocks.
///
/// Cost: one measurement when a text area is focused, then more only while the user types there
/// (`TerminalCursorCapturePacing` owns those rules and their measured reason). Ghostty's cursor
/// blinks, so a capture can miss it; the previous fix is then kept, and later attempts back off.
/// Pixels never leave this type: only the cursor's cell and the grid measured from it are kept.
@MainActor
final class TerminalCursorTracker: TerminalCursorProviding {
    /// Called on the main actor after a capture produced a new fix.
    var onFixUpdated: (() -> Void)?

    /// Captures tried per measurement before giving up on a blinked-off cursor, and the gap between
    /// them: four over 450 ms always land inside one visible phase of a one-second blink.
    static let captureAttempts = 4
    static let retryDelayNanoseconds: UInt64 = 150_000_000

    private let loadConfiguration: () -> GhosttyConfiguration
    /// Monotonic seconds (system uptime), injected for tests.
    private let now: () -> TimeInterval
    /// Seconds since the user last pressed a key anywhere in the session. The tracker is only asked
    /// while a cursorless terminal is focused, so in practice that is a key typed into it.
    private let secondsSinceKeyDown: () -> TimeInterval
    /// Whether an app holds secure event input. Ghostty turns it on while a local program waits for a
    /// password (`macos-auto-secure-input`, on by default). A local query, no Accessibility call.
    private let isSecureInputOn: () -> Bool
    private var fix: TerminalCursorFix?
    /// The text area `fix` and `pacing` belong to.
    private var textArea: TerminalTextArea?
    private var pacing = TerminalCursorCapturePacing()
    private var captureInFlight = false
    /// Captures and measures one text area. Injected so tests can answer without a screen.
    private let measure: Measure

    typealias Measure = @MainActor (TerminalTextArea, GhosttyConfiguration) async
        -> Result<TerminalCursorFix, MeasurementFailure>

    init(
        loadConfiguration: @escaping () -> GhosttyConfiguration = { GhosttyConfiguration.load() },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        // `CGEventSource` reports the session's input idle time without any extra permission.
        secondsSinceKeyDown: @escaping () -> TimeInterval = {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        },
        isSecureInputOn: @escaping () -> Bool = { IsSecureEventInputEnabled() },
        measure: @escaping Measure = { await TerminalCursorTracker.measure($0, configuration: $1) }
    ) {
        self.loadConfiguration = loadConfiguration
        self.now = now
        self.secondsSinceKeyDown = secondsSinceKeyDown
        self.isSecureInputOn = isSecureInputOn
        self.measure = measure
    }

    func cursorFix(for textArea: TerminalTextArea, textLength: Int) -> TerminalCursorFix? {
        // At a password prompt neither look at the screen nor offer a caret to complete at.
        guard !isSecureInputOn() else {
            fix = nil
            return nil
        }
        if self.textArea != textArea {
            fix = nil
            self.textArea = textArea
            pacing = TerminalCursorCapturePacing()
        }
        let time = now()
        let keyAge = secondsSinceKeyDown()
        if !pacing.trustsFix(textLength: textLength, secondsSinceKeyDown: keyAge) {
            fix = nil
        }
        if !captureInFlight, pacing.shouldCapture(at: time, textLength: textLength, secondsSinceKeyDown: keyAge) {
            pacing.noteCaptureStarted(at: time, textLength: textLength)
            startCapture(of: textArea)
        }
        return fix
    }

    private func startCapture(of textArea: TerminalTextArea) {
        captureInFlight = true
        let configuration = loadConfiguration()
        // `Task { }` inherits this type's main-actor isolation, so the state writes below need no
        // hop; only the awaited capture and the detached pixel scan inside `measure` leave it.
        Task { [weak self, measure] in
            let outcome = await measure(textArea, configuration)
            let measured: TerminalCursorFix?
            switch outcome {
            case let .success(fix):
                measured = fix
                CotabbyLogger.focus.debug(
                    "Terminal cursor measured",
                    metadata: [
                        "stage": .string("terminal-cursor"),
                        "column": .stringConvertible(fix.column),
                        "rows_above_last_ink": .stringConvertible(fix.rowsAboveLastInk)
                    ]
                )
            case let .failure(failure):
                measured = nil
                CotabbyLogger.focus.debug(
                    "Terminal cursor not measured",
                    metadata: ["stage": .string("terminal-cursor"), "reason": .string(failure.reason)]
                )
            }
            guard let self else { return }
            self.captureInFlight = false
            // A capture for a text area that is no longer focused must not overwrite the new one.
            guard self.textArea == textArea else { return }
            guard let measured else {
                // Missed (a blink, or the cursor was hidden by a running program): the pacing waits
                // longer before each further attempt instead of retrying on the next poll.
                self.pacing.noteCaptureFailed()
                return
            }
            self.pacing.noteCaptureSucceeded(at: self.now())
            self.fix = measured
            self.onFixUpdated?()
        }
    }

    /// Why a measurement produced no fix, for the debug log.
    struct MeasurementFailure: Error {
        let reason: String
    }

    /// Captures the text area and measures the cursor; fails when the window is not capturable or
    /// the cursor is not visible in this frame (blink, scrolled away, ambiguous).
    private static func measure(
        _ textArea: TerminalTextArea,
        configuration: GhosttyConfiguration
    ) async -> Result<TerminalCursorFix, MeasurementFailure> {
        guard CGPreflightScreenCaptureAccess() else { return .failure(.init(reason: "no-screen-recording")) }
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
        // Native pixels: the hollow cursor's edges are one device pixel wide and would blend away
        // at a lower scale.
        streamConfiguration.width = max(1, Int((textArea.frame.width * scale).rounded(.up)))
        streamConfiguration.height = max(1, Int((textArea.frame.height * scale).rounded(.up)))
        streamConfiguration.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let color = configuration.cursorColor
        // Ghostty's cursor blinks (about half of each second off, measured: two of three captures
        // missed it), so a capture without a cursor is retried a few times within one blink cycle.
        var found: (image: CGImage, measurement: TerminalCursorDetector.Measurement)?
        for attempt in 0..<Self.captureAttempts {
            if attempt > 0 { try? await Task.sleep(nanoseconds: Self.retryDelayNanoseconds) }
            guard let image = try? await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: streamConfiguration
            ) else { return .failure(.init(reason: "capture-failed")) }
            // The scan touches every pixel of a full-resolution pane (about 90 ms measured), so it
            // runs detached from the main actor.
            let measurement = await Task.detached(priority: .userInitiated) { () -> TerminalCursorDetector.Measurement? in
                guard let buffer = TerminalPixelBuffer(image: image) else { return nil }
                return TerminalCursorDetector.measure(buffer, cursorColor: color)
            }.value
            if let measurement {
                found = (image, measurement)
                break
            }
        }
        guard let (image, measurement) = found else { return .failure(.init(reason: "cursor-not-found")) }

        let pixelScale = CGFloat(image.width) / textArea.frame.width
        let cellWidth = CGFloat(measurement.columnPitch) / pixelScale
        let cursorX = CGFloat(measurement.cursorX) / pixelScale
        let column = Int(((cursorX - configuration.paddingX) / cellWidth).rounded())
        return .success(TerminalCursorFix(
            elementFrame: textArea.frame,
            caretRect: CGRect(
                x: textArea.frame.minX + cursorX,
                y: textArea.frame.minY + CGFloat(measurement.cursorTop) / pixelScale,
                width: 0,
                height: CGFloat(measurement.rowPitch) / pixelScale
            ),
            rowsAboveLastInk: measurement.rowsFromCursorToLastInk,
            column: max(0, column),
            measuredAt: Date()
        ))
    }
}
