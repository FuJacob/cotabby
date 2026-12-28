import CoreGraphics

/// File overview:
/// Pure geometry for the guided-permission helper. All rects are in AppKit screen coordinates, where
/// y grows upward.
///
/// Dragging needs the helper *over* the System Settings window, just under the list the icon is
/// dropped on. Adding with the + button needs the opposite: the button, the sheet it opens, and the
/// "Override System Protections" choice all sit inside that window, so a helper on top of it would
/// cover the very control it is pointing at.
nonisolated enum PermissionOverlayPlacement {
    private static let screenMargin: CGFloat = 8
    private static let windowGap: CGFloat = 10
    private static let minimumReachableLength: CGFloat = 40

    /// Over the content area of the Privacy pane rather than the sidebar.
    static func insideWindow(settingsFrame: CGRect, visibleFrame: CGRect, overlaySize: CGSize) -> CGPoint {
        let sidebarWidth: CGFloat = 170
        let contentMinX = settingsFrame.minX + sidebarWidth
        let contentWidth = max(settingsFrame.width - sidebarWidth, overlaySize.width)
        return clamped(
            CGPoint(
                x: contentMinX + ((contentWidth - overlaySize.width) / 2) - 8,
                y: settingsFrame.minY + 14
            ),
            visibleFrame: visibleFrame,
            overlaySize: overlaySize
        )
    }

    /// Clear of the window: below it when there is room, otherwise above it, otherwise beside it.
    ///
    /// When it fits on no side the helper goes to the top of the screen. Some overlap is then
    /// unavoidable, and the title bar is the part of the window the steps never use.
    static func outsideWindow(settingsFrame: CGRect, visibleFrame: CGRect, overlaySize: CGSize) -> CGPoint {
        let centered = CGPoint(
            x: settingsFrame.midX - overlaySize.width / 2,
            y: settingsFrame.midY - overlaySize.height / 2
        )
        let below = CGPoint(x: centered.x, y: settingsFrame.minY - windowGap - overlaySize.height)
        let above = CGPoint(x: centered.x, y: settingsFrame.maxY + windowGap)
        let right = CGPoint(x: settingsFrame.maxX + windowGap, y: centered.y)
        let left = CGPoint(x: settingsFrame.minX - windowGap - overlaySize.width, y: centered.y)

        // On a side without room, keeping the spot on screen pushes it back over the window.
        let spots = [below, above, right, left].map {
            clamped($0, visibleFrame: visibleFrame, overlaySize: overlaySize)
        }
        return spots.first { !CGRect(origin: $0, size: overlaySize).intersects(settingsFrame) }
            ?? clamped(above, visibleFrame: visibleFrame, overlaySize: overlaySize)
    }

    /// One display, as far as the helper is concerned.
    nonisolated struct Display: Equatable {
        /// All of it. The helper floats above the Dock and the menu bar, so it can be used there too.
        let frame: CGRect
        /// The part the Dock and the menu bar leave free, which is where the helper is placed.
        let visibleFrame: CGRect
    }

    /// Whether enough of the helper is on one display to see it and drag it.
    ///
    /// The user may park the helper partly off screen, so this asks for much less than all of it.
    static func isReachable(_ overlayFrame: CGRect, on displays: [Display]) -> Bool {
        displays.contains { display in
            let shown = display.frame.intersection(overlayFrame)
            return shown.width >= minimumReachableLength && shown.height >= minimumReachableLength
        }
    }

    /// Whether System Settings was moved or resized under a helper that was clear of it.
    ///
    /// A helper that already overlapped the old frame was put there by the user, who may have found no
    /// better place on a small screen, so that is not reported.
    static func windowMovedUnder(_ overlayFrame: CGRect, from oldFrame: CGRect, to newFrame: CGRect) -> Bool {
        !overlayFrame.intersects(oldFrame) && overlayFrame.intersects(newFrame)
    }

    private static func clamped(_ origin: CGPoint, visibleFrame: CGRect, overlaySize: CGSize) -> CGPoint {
        let minX = visibleFrame.minX + screenMargin
        let maxX = visibleFrame.maxX - overlaySize.width - screenMargin
        let minY = visibleFrame.minY + screenMargin
        let maxY = visibleFrame.maxY - overlaySize.height - screenMargin
        return CGPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }
}
