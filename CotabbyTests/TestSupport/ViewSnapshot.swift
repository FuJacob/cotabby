import AppKit
import SwiftUI
import XCTest

/// Draws a SwiftUI view offscreen, exactly as AppKit would show it. `ImageRenderer` cannot be used:
/// it leaves out anything backed by AppKit, such as a `Menu`.
///
/// Tests only assert that something was drawn. The images are for people: set
/// `TEST_RUNNER_COTABBY_SNAPSHOT_DIR=/some/folder` when running `xcodebuild test` to have them written
/// there, for a pull request or to compare with the design.
@MainActor
enum ViewSnapshot {
    static func capture(_ view: some View, dark: Bool, name: String) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.fixedSize())
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        // One turn of the run loop lets SwiftUI settle state it sets while appearing.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let size = host.bounds.size
        // Two pixels per point whatever screen the tests run on, so the images are always sharp.
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)

        if let folder = ProcessInfo.processInfo.environment["COTABBY_SNAPSHOT_DIR"] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
        return bitmap
    }

    /// How many different colors a coarse grid of the image contains. A blank or failed render has one.
    static func distinctColorCount(_ bitmap: NSBitmapImageRep) -> Int {
        var colors = Set<String>()
        for column in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
            for row in stride(from: 0, to: bitmap.pixelsHigh, by: 3) {
                if let color = bitmap.colorAt(x: column, y: row) { colors.insert(color.description) }
            }
        }
        return colors.count
    }
}
