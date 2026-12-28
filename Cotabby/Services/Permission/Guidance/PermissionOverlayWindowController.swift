import AppKit
import Foundation
import QuartzCore

/// File overview:
/// Owns the non-activating overlay that visually anchors Cotabby's permission helper to System
/// Settings: over the list when the app is dragged into it, beside the window when macOS wants the
/// user to click controls the helper would otherwise cover.
///
/// Keeping this as a dedicated window controller follows the same pattern Cotabby already uses for
/// floating AppKit UI in `Services/Presentation`. The rest of the app can ask for "present / update / hide"
/// behavior without learning anything about `NSPanel` configuration or animation timing.
final class PermissionOverlayWindowController: NSWindowController {
    /// Shared with the content view so the panel and its content cannot disagree on size.
    fileprivate static let windowSize = NSSize(width: 540, height: 112)

    private(set) var instructions: PermissionGuidanceInstructions
    private let overlayContent: PermissionOverlayContentView

    /// Who decided where the + button helper is.
    ///
    /// The user can drag that helper off something it covers, and its spot is then theirs: it no longer
    /// follows System Settings. It only becomes automatic again when it is out of reach, or when it
    /// ends up over System Settings although the user did not put it there. The drag helper cannot be
    /// moved, so it always stays at `unsettled`.
    ///
    /// Both spots hold the window's origin. Finding the window anywhere else means the user dragged it.
    private enum Spot {
        /// Not at rest: before it is first shown, during the fly-in, and after one was cut short.
        case unsettled
        case automatic(CGPoint)
        case chosenByUser(CGPoint, overSettings: Bool)
    }

    private var spot = Spot.unsettled
    private let displays: () -> [PermissionOverlayPlacement.Display]
    /// The displays at the last look, which tell a drag from macOS moving the window with them.
    private var knownDisplays: [PermissionOverlayPlacement.Display] = []
    /// The System Settings frame at the last look. A drag is judged by this one, because the user aimed
    /// at it, even if the window has moved since.
    private var knownSettingsFrame = CGRect.null
    private let isMouseButtonDown: () -> Bool

    /// The fly-in in progress and the display link driving it, or `nil` when the overlay is at
    /// rest. One optional for both, so a running link always has an animation to step and a
    /// finished animation never leaves a link behind.
    private var launch: (animation: PermissionOverlayLaunchAnimation, displayLink: CADisplayLink)?

    /// - Parameters:
    ///   - displays: reads the connected displays. Tests replace it to plug and unplug them.
    ///   - isMouseButtonDown: whether the user may be dragging right now. Tests replace it to do so.
    init(
        hostApp: PermissionHostApp,
        instructions: PermissionGuidanceInstructions,
        displays: @escaping () -> [PermissionOverlayPlacement.Display] = {
            NSScreen.screens.map { .init(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        },
        isMouseButtonDown: @escaping () -> Bool = { NSEvent.pressedMouseButtons != 0 },
        onDismiss: @escaping () -> Void
    ) {
        self.instructions = instructions
        self.displays = displays
        self.isMouseButtonDown = isMouseButtonDown
        overlayContent = PermissionOverlayContentView(
            hostApp: hostApp,
            instructions: instructions,
            onDismiss: onDismiss
        )
        let window = PermissionOverlayPanel(
            contentRect: NSRect(origin: .zero, size: PermissionOverlayWindowController.windowSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        configureWindow(window)
        window.contentView = overlayContent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func close() {
        endLaunch()
        window?.orderOut(nil)
        super.close()
    }

    func present(from sourceFrameInScreen: CGRect?, settingsFrame: CGRect, visibleFrame: CGRect) {
        endLaunch()
        guard let window else {
            return
        }

        spot = .unsettled
        knownDisplays = displays()
        knownSettingsFrame = settingsFrame
        let targetOrigin = automaticOrigin(for: settingsFrame, visibleFrame: visibleFrame)
        let targetFrame = NSRect(origin: targetOrigin, size: Self.windowSize)

        guard let sourceFrameInScreen, !sourceFrameInScreen.isEmpty else {
            window.alphaValue = 1
            window.setFrame(targetFrame, display: false)
            settle()
            window.orderFrontRegardless()
            return
        }

        window.alphaValue = PermissionOverlayLaunchAnimation.initialAlpha
        window.setFrame(sourceFrameInScreen, display: false)
        window.orderFrontRegardless()

        let displayLink = window.displayLink(target: self, selector: #selector(displayLinkDidFire(_:)))
        displayLink.add(to: .main, forMode: .common)
        launch = (
            animation: PermissionOverlayLaunchAnimation(
                startTime: CACurrentMediaTime(),
                fromFrame: sourceFrameInScreen,
                toFrame: targetFrame
            ),
            displayLink: displayLink
        )
        stepLaunchAnimation()
    }

    func updatePosition(with settingsFrame: CGRect, visibleFrame: CGRect) {
        guard let window else {
            return
        }

        noticeDrag()
        knownSettingsFrame = settingsFrame
        knownDisplays = displays()
        if case .chosenByUser(_, let overSettings) = spot, !mustLeaveChosenSpot() {
            // The origin is new when macOS moved the window along with the displays.
            spot = .chosenByUser(window.frame.origin, overSettings: overSettings)
            window.orderFrontRegardless()
            return
        }

        let origin = automaticOrigin(for: settingsFrame, visibleFrame: visibleFrame)
        // Mid-flight the animation owns the window's frame; retarget it and let it land there.
        if launch != nil {
            launch?.animation.toFrame.origin = origin
            return
        }

        window.setFrameOrigin(origin)
        settle()
        window.orderFrontRegardless()
    }

    /// Covers what the tracker does not see while System Settings stays put: the user dragging the
    /// + button helper, even nearly off screen, and displays being added, removed, or resized. Safe to
    /// call on every tick, because the window is only touched when one of those asks for it.
    func updatePositionIfNeeded(with settingsFrame: CGRect, visibleFrame: CGRect) {
        guard case .addWithButton = instructions else {
            return
        }
        noticeDrag()
        if displays() != knownDisplays || mustLeaveChosenSpot() {
            updatePosition(with: settingsFrame, visibleFrame: visibleFrame)
        }
    }

    /// Rewords the steps in place. Safe to call on every tick: nothing is touched unless they changed.
    ///
    /// Only the text changes, never the window's frame, order, or visibility. The helper therefore
    /// stays where the user dragged it, a fly-in carries on, and a hidden helper stays hidden. Whether
    /// the steps are a drag or a + button depends on the macOS release, so that cannot change here.
    func updateInstructions(_ newInstructions: PermissionGuidanceInstructions) {
        guard newInstructions != instructions else {
            return
        }
        instructions = newInstructions
        overlayContent.setText(from: newInstructions)
    }

    func hide() {
        // The displays may be different by the time it comes back, so a drag has to be noticed now.
        noticeDrag()
        endLaunch()
        window?.orderOut(nil)
    }

    private func configureWindow(_ window: NSWindow) {
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .statusBar
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.animationBehavior = .none
        // The drag helper must stay under the list it points at. The step-by-step one can end up over
        // System Settings on a small screen, so let the user move it out of the way (see `Spot`).
        if case .addWithButton = instructions {
            window.isMovableByWindowBackground = true
        }
    }

    private func stepLaunchAnimation() {
        guard let launch else {
            return
        }
        guard let window else {
            endLaunch()
            return
        }

        switch launch.animation.step(at: CACurrentMediaTime()) {
        case .inFlight(let alpha, let frame):
            window.alphaValue = alpha
            window.setFrame(frame, display: true)
        case .finished(let frame):
            endLaunch()
            window.alphaValue = 1
            window.setFrame(frame, display: true)
            settle()
        }
    }

    @objc
    private func displayLinkDidFire(_ displayLink: CADisplayLink) {
        stepLaunchAnimation()
    }

    private func endLaunch() {
        launch?.displayLink.invalidate()
        launch = nil
    }

    private func automaticOrigin(for settingsFrame: CGRect, visibleFrame: CGRect) -> NSPoint {
        switch instructions {
        case .dragIntoList:
            PermissionOverlayPlacement.insideWindow(
                settingsFrame: settingsFrame,
                visibleFrame: visibleFrame,
                overlaySize: Self.windowSize
            )
        case .addWithButton:
            PermissionOverlayPlacement.outsideWindow(
                settingsFrame: settingsFrame,
                visibleFrame: visibleFrame,
                overlaySize: Self.windowSize
            )
        }
    }

    /// Remembers where this class just put the + button helper. The origin is read back from the window
    /// because AppKit rounds the one it is given.
    private func settle() {
        if case .addWithButton = instructions, let window {
            spot = .automatic(window.frame.origin)
        }
    }

    /// The one rule for when a spot the user chose becomes automatic again (see `Spot`).
    ///
    /// It waits for the mouse button: until then the user may still be dragging the helper, or dragging
    /// System Settings across it, and only where things end up counts.
    private func mustLeaveChosenSpot() -> Bool {
        guard case .chosenByUser(_, let overSettings) = spot, let window, !isMouseButtonDown() else {
            return false
        }
        return !PermissionOverlayPlacement.isReachable(window.frame, on: knownDisplays)
            || (!overSettings && window.frame.intersects(knownSettingsFrame))
    }

    /// Hands the spot over to the user once the window is not where it was left, on every new drag.
    ///
    /// After a display change that proves nothing, because macOS moves windows itself then.
    private func noticeDrag() {
        switch spot {
        case .automatic(let origin), .chosenByUser(let origin, _):
            if let window, window.frame.origin != origin, displays() == knownDisplays {
                spot = .chosenByUser(
                    window.frame.origin,
                    overSettings: window.frame.intersects(knownSettingsFrame)
                )
            }
        case .unsettled:
            break
        }
    }
}

private final class PermissionOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PermissionOverlayContentView: NSView {
    private let onDismiss: () -> Void
    private let titleLabel = NSTextField(labelWithAttributedString: NSAttributedString())
    /// Only in the view tree for the + button steps; the drag helper has the app's icon there.
    private let detailLabel = NSTextField(wrappingLabelWithString: "")

    init(
        hostApp: PermissionHostApp,
        instructions: PermissionGuidanceInstructions,
        onDismiss: @escaping () -> Void
    ) {
        self.onDismiss = onDismiss
        super.init(frame: NSRect(origin: .zero, size: PermissionOverlayWindowController.windowSize))
        translatesAutoresizingMaskIntoConstraints = false
        setup(hostApp: hostApp, instructions: instructions)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setText(from instructions: PermissionGuidanceInstructions) {
        switch instructions {
        case .dragIntoList(let title):
            titleLabel.attributedStringValue = attributedTitle(title)
        case .addWithButton(let title, let detail):
            titleLabel.attributedStringValue = attributedTitle(title)
            detailLabel.stringValue = detail
        }
    }

    private func setup(hostApp: PermissionHostApp, instructions: PermissionGuidanceInstructions) {
        let materialView = NSVisualEffectView()
        materialView.translatesAutoresizingMaskIntoConstraints = false
        materialView.material = .popover
        materialView.blendingMode = .behindWindow
        materialView.state = .active
        materialView.wantsLayer = true
        materialView.layer?.cornerRadius = 18
        materialView.layer?.masksToBounds = true
        materialView.layer?.borderWidth = 0.5
        materialView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.18).cgColor
        addSubview(materialView)

        let tintView = NSView()
        tintView.translatesAutoresizingMaskIntoConstraints = false
        tintView.wantsLayer = true
        tintView.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.78).cgColor
        materialView.addSubview(tintView)

        let dismissChrome = NSView()
        dismissChrome.translatesAutoresizingMaskIntoConstraints = false
        dismissChrome.wantsLayer = true
        dismissChrome.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.95).cgColor
        dismissChrome.layer?.cornerRadius = 16
        materialView.addSubview(dismissChrome)

        let dismissButton = NSButton()
        dismissButton.translatesAutoresizingMaskIntoConstraints = false
        dismissButton.isBordered = false
        dismissButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
        dismissButton.contentTintColor = NSColor.labelColor.withAlphaComponent(0.72)
        dismissButton.target = self
        dismissButton.action = #selector(dismissPressed)
        if let cell = dismissButton.cell as? NSButtonCell {
            cell.imagePosition = .imageOnly
        }
        dismissChrome.addSubview(dismissButton)

        let symbolName: String
        let body: NSView
        let bodyHeight: CGFloat
        switch instructions {
        case .dragIntoList:
            symbolName = "arrow.up"
            body = PermissionDragSourceView(hostApp: hostApp)
            bodyHeight = 43
        case .addWithButton:
            // Not an arrow: this helper can sit on any side of the window, so it has no direction.
            symbolName = "plus.app"
            configureDetailLabel()
            body = detailLabel
            // Three lines need 45 points. A label drops a line that does not fit without any ellipsis.
            bodyHeight = 48
        }
        setText(from: instructions)

        let arrowView = NSImageView()
        arrowView.translatesAutoresizingMaskIntoConstraints = false
        arrowView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        arrowView.symbolConfiguration = .init(pointSize: 28, weight: .bold)
        arrowView.contentTintColor = NSColor(calibratedRed: 0.15, green: 0.54, blue: 0.98, alpha: 1)
        materialView.addSubview(arrowView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        materialView.addSubview(titleLabel)

        materialView.addSubview(body)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: PermissionOverlayWindowController.windowSize.width),
            heightAnchor.constraint(equalToConstant: PermissionOverlayWindowController.windowSize.height),

            materialView.leadingAnchor.constraint(equalTo: leadingAnchor),
            materialView.trailingAnchor.constraint(equalTo: trailingAnchor),
            materialView.topAnchor.constraint(equalTo: topAnchor),
            materialView.bottomAnchor.constraint(equalTo: bottomAnchor),

            tintView.leadingAnchor.constraint(equalTo: materialView.leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: materialView.trailingAnchor),
            tintView.topAnchor.constraint(equalTo: materialView.topAnchor),
            tintView.bottomAnchor.constraint(equalTo: materialView.bottomAnchor),

            dismissChrome.leadingAnchor.constraint(equalTo: materialView.leadingAnchor, constant: 18),
            dismissChrome.topAnchor.constraint(equalTo: materialView.topAnchor, constant: 52),
            dismissChrome.widthAnchor.constraint(equalToConstant: 32),
            dismissChrome.heightAnchor.constraint(equalToConstant: 32),

            dismissButton.centerXAnchor.constraint(equalTo: dismissChrome.centerXAnchor),
            dismissButton.centerYAnchor.constraint(equalTo: dismissChrome.centerYAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: 14),
            dismissButton.heightAnchor.constraint(equalToConstant: 14),

            arrowView.leadingAnchor.constraint(equalTo: materialView.leadingAnchor, constant: 35),
            arrowView.topAnchor.constraint(equalTo: materialView.topAnchor, constant: 10),
            arrowView.widthAnchor.constraint(equalToConstant: 28),
            arrowView.heightAnchor.constraint(equalToConstant: 28),

            titleLabel.leadingAnchor.constraint(equalTo: arrowView.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: arrowView.centerYAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: materialView.trailingAnchor, constant: -22),

            body.leadingAnchor.constraint(equalTo: materialView.leadingAnchor, constant: 64),
            body.trailingAnchor.constraint(equalTo: materialView.trailingAnchor, constant: -21),
            body.topAnchor.constraint(equalTo: materialView.topAnchor, constant: 47),
            body.heightAnchor.constraint(equalToConstant: bodyHeight)
        ])
    }

    private func configureDetailLabel() {
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        // A wrapping label is selectable by default, which would swallow the drag that moves the panel.
        detailLabel.isSelectable = false
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = NSColor.labelColor.withAlphaComponent(0.7)
        detailLabel.maximumNumberOfLines = 3
    }

    private func attributedTitle(_ title: String) -> NSAttributedString {
        NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                .foregroundColor: NSColor.labelColor.withAlphaComponent(0.82)
            ]
        )
    }

    @objc
    private func dismissPressed() {
        onDismiss()
    }
}
