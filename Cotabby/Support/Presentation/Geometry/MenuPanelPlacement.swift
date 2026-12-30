import CoreGraphics

/// File overview:
/// Where the menu goes: hanging from its icon, kept on the icon's own screen. Pure geometry in AppKit's
/// bottom-left coordinates, so multiple-monitor layouts can be tested without any monitors.
nonisolated enum MenuPanelPlacement {
    static let gapBelowIcon: CGFloat = 5
    static let screenMargin: CGFloat = 8

    /// Which screen the menu belongs on, and where the icon is there once its menu bar has settled.
    ///
    /// A menu bar that hides itself parks its icons just above its own display, which can be the bottom of
    /// another one, and slides them in. So being somewhere on a screen says little, and the reported frame may
    /// be on its way: only the menu bar strip identifies the screen, and the icon is moved fully into it.
    /// - Parameters:
    ///   - click: where the pointer was, or nil when the icon was pressed without it (VoiceOver).
    /// - Returns: nil when the icon is on no screen.
    static func iconPlace(
        icon: CGRect, click: CGPoint?, screens: [CGRect], menuBarHeight: CGFloat
    ) -> (icon: CGRect, screenIndex: Int)? {
        func menuBar(of screen: CGRect) -> CGRect {
            CGRect(x: screen.minX, y: screen.maxY - menuBarHeight, width: screen.width, height: menuBarHeight)
        }
        func settled(left: CGFloat, on index: Int) -> (icon: CGRect, screenIndex: Int) {
            let bottom = min(icon.minY, screens[index].maxY - icon.height)
            return (CGRect(x: left, y: bottom, width: icon.width, height: icon.height), index)
        }
        // The pointer may have slipped below the menu bar since the click, but its screen is still the clicked
        // one. The top edge counts as inside: a pointer pushed against it rests there.
        if let click, let index = screens.firstIndex(where: {
            $0.minX <= click.x && click.x < $0.maxX && $0.minY < click.y && click.y <= $0.maxY
        }) {
            if menuBar(of: screens[index]).intersects(icon) { return settled(left: icon.minX, on: index) }
            // Another display's copy of the icon, whose frame the app is never told. It is under the pointer.
            let copy = CGRect(
                x: click.x - icon.width / 2, y: screens[index].maxY - icon.height, width: icon.width, height: icon.height
            )
            return (copy, index)
        }
        if let index = screens.firstIndex(where: { menuBar(of: $0).intersects(icon) }) {
            return settled(left: icon.minX, on: index)
        }
        return screens.firstIndex { $0.intersects(icon) }.map { (icon, $0) }
    }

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
