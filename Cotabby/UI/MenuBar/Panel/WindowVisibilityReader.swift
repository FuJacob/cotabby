import AppKit
import Combine
import SwiftUI

/// Reports whether the window around a view is on screen. SwiftUI's `onAppear` does not: a menu's window
/// is hidden and shown again without its views ever leaving the hierarchy.
struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = { isVisible = $0 }
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onChange = { isVisible = $0 }
    }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?
        private var lastReported = false
        private var occlusionChanges: AnyCancellable?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            occlusionChanges = window.map { window in
                NotificationCenter.default
                    .publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
                    .sink { [weak self] _ in self?.visibilityChanged() }
            }
            visibilityChanged()
        }

        private func visibilityChanged() {
            let isVisible = window?.occlusionState.contains(.visible) == true
            guard isVisible != lastReported else { return }
            lastReported = isVisible
            // Deferred because this can run while SwiftUI is updating, when state must not change.
            DispatchQueue.main.async { [weak self] in self?.onChange?(isVisible) }
        }
    }
}
