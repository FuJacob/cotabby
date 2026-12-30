import AppKit
import Foundation
import SwiftUI

/// File overview:
/// Owns the tiny non-activating panel that marks supported inputs with Cotabby's icon near
/// the field edge. Unlike the ghost-text overlay, this controller is focus-driven: every focus
/// snapshot either places the icon beside the field being typed in or takes it down.
///
/// Keeping this as a separate controller preserves the architectural split between:
/// supported-field affordances and suggestion-specific UI.
@MainActor
final class ActivationIndicatorController {
    private let screenInset: CGFloat = 2

    private lazy var contentView = NSHostingView(rootView: FieldEdgeIconIndicatorView())

    /// Nil until the icon is first shown, so `hide()` can tell there is nothing to take down.
    ///
    /// This is about launch, not memory. `AppDelegate.init` subscribes to the focus snapshot, which
    /// replays its value at once and calls `hide()`, and SwiftUI can create the delegate while it is
    /// still building the app's scenes. On macOS 14 and early macOS 15, creating an `NSHostingView` at
    /// that moment appears to clear the graph SwiftUI is building into, and the app aborts before
    /// anything shows (#767). So nothing `AppDelegate.init` reaches may build SwiftUI content.
    private(set) var panel: NonActivatingPanel?

    // Xcode 26.0-26.3 emits an isolated deinit for a stored-property @MainActor class whose
    // teardown double-frees when a test-scoped instance deallocates ("pointer being freed was not
    // allocated"). The app keeps its one instance for the whole process, and the tests create and
    // release theirs on the main thread, so a nonisolated deinit is equivalent.
    nonisolated deinit {}

    /// Shows or hides the field-edge Cotabby icon indicator.
    func show(
        enabled: Bool,
        caretRect: CGRect,
        inputFrameRect: CGRect?
    ) {
        // A caret with no line (see `CGRect.describesCaretLine`) cannot say which line to sit beside.
        guard enabled, caretRect.describesCaretLine else {
            hide()
            return
        }

        contentView.layoutSubtreeIfNeeded()
        let contentSize = contentView.fittingSize
        let origin = fieldEdgeIconOrigin(
            caretRect: caretRect,
            inputFrameRect: inputFrameRect,
            contentSize: contentSize
        )

        let frame = CGRect(origin: origin, size: contentSize).integral
        let panel = panelForShowing()
        if panel.isVisible, panel.frame == frame {
            return
        }

        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    /// Hides the indicator when Cotabby is not actively supporting the current field. Never builds the
    /// panel just to hide it (see `panel`).
    func hide() {
        panel?.orderOut(nil)
    }

    /// Builds the panel the first time the icon is shown, then reuses it for the app's lifetime.
    private func panelForShowing() -> NonActivatingPanel {
        if let panel { return panel }
        // Below the ghost text and the pickers, which use `aboveStatusBarLevel`.
        let newPanel = NonActivatingPanel.makeDisplayOnly(level: .statusBar)
        newPanel.contentView = contentView
        panel = newPanel
        return newPanel
    }

    /// Places Cotabby's icon just outside the text area's left edge. When the field is flush against
    /// the screen edge we fall back to the right side so the icon stays fully visible.
    private func fieldEdgeIconOrigin(
        caretRect: CGRect,
        inputFrameRect: CGRect?,
        contentSize: CGSize
    ) -> CGPoint {
        let anchorRect = if let inputFrameRect, !inputFrameRect.isEmpty {
            inputFrameRect
        } else {
            caretRect
        }

        // Horizontal placement follows the field's edge, but vertical placement follows the *caret*.
        // Centering vertically on the field only reads as "beside this input" when the field is
        // about one line tall. In a document-shaped text area it is badly wrong: Word publishes the
        // whole page as one `AXTextArea` (846pt tall), so the icon landed halfway down an empty page,
        // hundreds of points below the line being typed. The caret is always on the active line, and
        // for single-line fields it sits at the field's own centre anyway, so short inputs are
        // unaffected. The icon touches the field's outside edge, with no gap.
        let preferredLeftX = anchorRect.minX - contentSize.width
        let fallbackRightX = anchorRect.maxX
        let centeredY = caretRect.midY - (contentSize.height / 2)

        guard let screen = NSScreen.overlayScreen(for: anchorRect) else {
            return CGPoint(x: preferredLeftX, y: centeredY)
        }

        let visibleFrame = screen.visibleFrame
        let preferredX = preferredLeftX >= visibleFrame.minX + screenInset
            ? preferredLeftX
            : fallbackRightX

        let clampedX = min(
            max(preferredX, visibleFrame.minX + screenInset),
            visibleFrame.maxX - contentSize.width - screenInset
        )
        let clampedY = min(
            max(centeredY, visibleFrame.minY + screenInset),
            visibleFrame.maxY - contentSize.height - screenInset
        )

        return CGPoint(x: clampedX, y: clampedY)
    }
}
