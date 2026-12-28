import CoreGraphics

/// Describes one physical display in both coordinate systems Cotabby has to bridge.
///
/// Accessibility and CoreGraphics APIs report rectangles in a top-left-origin display space.
/// AppKit windows use a bottom-left-origin screen space. Keeping both frames together lets the
/// conversion flip Y inside the display that actually owns the rectangle instead of using a
/// fragile union of every connected monitor.
struct DisplayGeometry: Equatable {
    let appKitFrame: CGRect
    let coreGraphicsBounds: CGRect
    let backingScaleFactor: CGFloat
}

/// Pure display-coordinate conversion shared by AX geometry and tests.
///
/// This type intentionally knows nothing about `NSScreen`; callers pass snapshots of display
/// geometry in. That keeps the math testable for external-monitor arrangements that are awkward
/// to reproduce in CI, such as a secondary display above the primary display.
enum DisplayCoordinateConverter {
    static func appKitRect(
        fromCoreGraphicsRect rect: CGRect,
        displays: [DisplayGeometry]
    ) -> CGRect? {
        guard let display = bestDisplay(for: rect, displays: displays) else {
            return nil
        }

        return appKitRect(fromCoreGraphicsRect: rect, on: display)
    }

    /// Flips a rect between AppKit's global space and CoreGraphics' global space; the flip is its
    /// own inverse.
    ///
    /// Both spaces anchor their origin to the primary display (its bottom-left corner in AppKit,
    /// its top-left in CoreGraphics), so the flip is about the primary display's height alone.
    /// Flipping about the union of every screen instead is only right while no display reaches
    /// above the primary's top: with a portrait monitor whose top sat 52pt above it (2026-11-22),
    /// every pixel capture read 52pt below the text it asked for and found no ink.
    static func flippedBetweenAppKitAndCoreGraphics(_ rect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func appKitRectsFromPixelRect(
        _ rect: CGRect,
        displays: [DisplayGeometry]
    ) -> [CGRect] {
        displays.compactMap { display in
            guard display.backingScaleFactor > 0 else { return nil }

            let pixelBounds = CGRect(
                x: display.coreGraphicsBounds.minX * display.backingScaleFactor,
                y: display.coreGraphicsBounds.minY * display.backingScaleFactor,
                width: display.coreGraphicsBounds.width * display.backingScaleFactor,
                height: display.coreGraphicsBounds.height * display.backingScaleFactor
            )

            let midpoint = CGPoint(x: rect.midX, y: rect.midY)
            guard pixelBounds.intersects(rect) || pixelBounds.contains(midpoint) else {
                return nil
            }

            let pointRect = CGRect(
                x: display.coreGraphicsBounds.minX
                    + (rect.minX - pixelBounds.minX) / display.backingScaleFactor,
                y: display.coreGraphicsBounds.minY
                    + (rect.minY - pixelBounds.minY) / display.backingScaleFactor,
                width: rect.width / display.backingScaleFactor,
                height: rect.height / display.backingScaleFactor
            )

            return appKitRect(fromCoreGraphicsRect: pointRect, on: display)
        }
    }

    /// Whether every display has `scale` pixels per point; false when none is known.
    ///
    /// All of them rather than the one a caret is on, because Chromium rounds a window's text boxes at
    /// one scale, the window's, and a window across two displays shows text on both. Only when no two
    /// scales are attached is a caret's own scale beyond doubt without asking the host for its window.
    static func every(_ displays: [DisplayGeometry], hasScale scale: CGFloat) -> Bool {
        !displays.isEmpty && displays.allSatisfy { $0.backingScaleFactor == scale }
    }

    private static func appKitRect(
        fromCoreGraphicsRect rect: CGRect,
        on display: DisplayGeometry
    ) -> CGRect {
        let localX = rect.minX - display.coreGraphicsBounds.minX
        let localY = rect.minY - display.coreGraphicsBounds.minY

        return CGRect(
            x: display.appKitFrame.minX + localX,
            y: display.appKitFrame.maxY - localY - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    /// The display whose CoreGraphics bounds hold the rect's centre, else the one it overlaps most.
    private static func bestDisplay(for rect: CGRect, displays: [DisplayGeometry]) -> DisplayGeometry? {
        let midpoint = CGPoint(x: rect.midX, y: rect.midY)

        if let containingDisplay = displays.first(where: { $0.coreGraphicsBounds.contains(midpoint) }) {
            return containingDisplay
        }

        return displays
            .filter { $0.coreGraphicsBounds.intersects(rect) }
            .max { lhs, rhs in
                intersectionArea(lhs.coreGraphicsBounds, rect) < intersectionArea(rhs.coreGraphicsBounds, rect)
            }
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        return intersection.width * intersection.height
    }
}
