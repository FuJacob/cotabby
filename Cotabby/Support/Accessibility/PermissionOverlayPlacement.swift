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

    /// Everything the spot of a helper outside the window depends on.
    struct Surroundings: Equatable {
        let settingsFrame: CGRect
        /// The usable part of the screen System Settings is on.
        let visibleFrame: CGRect
        /// The usable part of every display.
        let displays: [CGRect]
    }

    /// Where a helper that is already showing outside the window goes when its surroundings may have
    /// changed.
    ///
    /// The user can drag this helper off something it covers, so its spot is theirs to keep. With
    /// nothing changed it stays exactly where it is, even partly over a screen edge. When the window
    /// moved, a dragged helper moves along with it and so stays clear of the same controls. It only
    /// goes back to the automatic spot when following would not leave it wholly on a display, for
    /// example after the window went to another display or a display was unplugged.
    static func outsideWindow(
        from old: Surroundings,
        to new: Surroundings,
        currentOrigin: CGPoint,
        overlaySize: CGSize
    ) -> CGPoint {
        guard new != old else {
            return currentOrigin
        }

        // Not being where the old surroundings put it means the user dragged it. AppKit may round a
        // window's origin, so a difference of up to a point does not count.
        let oldSpot = outsideWindow(
            settingsFrame: old.settingsFrame, visibleFrame: old.visibleFrame, overlaySize: overlaySize
        )
        let wasDragged = abs(currentOrigin.x - oldSpot.x) > 1 || abs(currentOrigin.y - oldSpot.y) > 1
        let followed = CGRect(origin: currentOrigin, size: overlaySize).offsetBy(
            dx: new.settingsFrame.minX - old.settingsFrame.minX,
            dy: new.settingsFrame.minY - old.settingsFrame.minY
        )
        if wasDragged, new.displays.contains(where: { $0.contains(followed) }) {
            return followed.origin
        }
        return outsideWindow(
            settingsFrame: new.settingsFrame, visibleFrame: new.visibleFrame, overlaySize: overlaySize
        )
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
