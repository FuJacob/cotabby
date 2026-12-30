import CoreGraphics

/// File overview:
/// Where the menu goes: hanging from its icon, kept on the icon's own screen. Pure geometry in AppKit's
/// bottom-left coordinates, so multiple-monitor layouts can be tested without any monitors.
nonisolated enum MenuPanelPlacement {
    static let gapBelowIcon: CGFloat = 5
    static let screenMargin: CGFloat = 8

    /// - Parameters:
    ///   - icon: the status item's frame on screen.
    ///   - visibleFrame: that screen without its menu bar and Dock.
    static func frame(size: CGSize, icon: CGRect, visibleFrame: CGRect) -> CGRect {
        // Left edges line up, as macOS menus do, until the screen's edge pushes the menu back.
        let maximumX = visibleFrame.maxX - screenMargin - size.width
        let left = max(visibleFrame.minX + screenMargin, min(icon.minX, maximumX))
        // In full screen the menu bar only slides in, so the visible frame can reach above the icon.
        let top = min(icon.minY, visibleFrame.maxY) - gapBelowIcon
        return CGRect(x: left.rounded(), y: (top - size.height).rounded(), width: size.width, height: size.height)
    }
}
