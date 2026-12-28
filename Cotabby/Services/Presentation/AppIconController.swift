import AppKit
import Combine

/// File overview:
/// Applies the user's app icon choice to the running process and owns the imported custom image.
///
/// `NSApplication.applicationIconImage` changes the icon the Dock, the app switcher, and alerts show
/// while Cotabby runs. It does not touch the bundle on disk, so the code signature, Sparkle updates,
/// and the Finder icon are unaffected. Cotabby
/// is an accessory app most of the time, so the effect is visible whenever Settings brings it into
/// the Dock.
///
/// This is its own service, rather than code in the settings pane, because it has side effects (it
/// writes a file and mutates `NSApp`) and must run at launch, before any Settings view exists.
/// `CotabbyAppEnvironment` creates the single instance; the settings pane observes it to preview
/// the custom image and to import or remove one. The choice itself lives in
/// `SuggestionSettingsModel` so it resets with every other setting.
@MainActor
final class AppIconController: ObservableObject {
    /// The imported image, or nil when none has been imported. Published so the settings pane can
    /// show it as the Custom option's thumbnail.
    @Published private(set) var customIcon: NSImage?

    private let suggestionSettings: SuggestionSettingsModel
    private let customIconURL: URL
    private let fileManager: FileManager
    private var cancellables = Set<AnyCancellable>()

    /// Imported pictures are redrawn into a square of this size: large enough for the biggest Dock
    /// icon on a Retina screen, small enough that the stored PNG stays a few hundred kilobytes.
    static let customIconPixelSize = 1024

    /// `loadsStoredIcon` is false only in the XCTest host, which must not read the user's own files:
    /// the controller then starts with no custom picture, like `TypingHistoryStore(loadsArchive:)`.
    init(
        suggestionSettings: SuggestionSettingsModel,
        customIconURL: URL = AppIconController.standardCustomIconURL(),
        fileManager: FileManager = .default,
        loadsStoredIcon: Bool = true
    ) {
        self.suggestionSettings = suggestionSettings
        self.customIconURL = customIconURL
        self.fileManager = fileManager
        customIcon = loadsStoredIcon ? NSImage(contentsOf: customIconURL) : nil
    }

    // Without this, a `@MainActor` class with stored properties tears down through
    // `swift_task_deinitOnExecutorMainActorBackDeploy`, whose StopLookupScope over-releases and aborts
    // ("pointer being freed was not allocated"); it crashed the app-hosted tests on macOS 15. Releasing
    // the stored references (settings model, URL, file manager, Combine cancellables, an NSImage) is
    // safe from any thread, so the teardown needs no main-actor hop. Same fix as `EmojiUsageStore`.
    nonisolated deinit {}

    /// Applies the stored choice now and follows later changes. Called once from
    /// `AppDelegate.applicationDidFinishLaunching`, so unit-test hosts never touch the Dock icon.
    func start() {
        // `@Published` emits the new value before the property changes, so use the emitted value.
        suggestionSettings.$appIconChoice
            .removeDuplicates()
            .sink { [weak self] choice in
                self?.apply(choice)
            }
            .store(in: &cancellables)
    }

    /// Copies `sourceURL` into Application Support as a square PNG and switches to it.
    /// Throws when the file is not an image AppKit can read.
    func importCustomIcon(from sourceURL: URL) throws {
        guard let source = NSImage(contentsOf: sourceURL),
              let png = Self.squarePNGData(from: source, pixelSize: Self.customIconPixelSize)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }

        try fileManager.createDirectory(
            at: customIconURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try png.write(to: customIconURL, options: .atomic)
        customIcon = NSImage(data: png)

        if suggestionSettings.appIconChoice == .custom {
            // The choice did not change, so the publisher will not fire; apply the new picture here.
            apply(.custom)
        } else {
            suggestionSettings.setAppIconChoice(.custom)
        }
    }

    /// Deletes the imported picture and falls back to the default Blue icon if it was in use.
    /// Throws, leaving the picture and the choice untouched, when the file exists but cannot be
    /// deleted: clearing the state anyway would make Remove look successful while the file stayed
    /// behind and came back as the Custom option on the next launch. A file that is already gone
    /// counts as removed.
    func removeCustomIcon() throws {
        do {
            try fileManager.removeItem(at: customIconURL)
        } catch CocoaError.fileNoSuchFile {
            // Already absent (say, deleted by hand): nothing left to remove.
        }
        customIcon = nil
        if suggestionSettings.appIconChoice == .custom {
            suggestionSettings.setAppIconChoice(.blue)
        }
    }

    /// The image the given choice resolves to. Also used by the settings pane for thumbnails, so the
    /// preview and the Dock always agree. Nil only for Custom before an image has been imported.
    func image(for choice: AppIconChoice) -> NSImage? {
        switch choice {
        case .custom:
            return customIcon
        case .blue, .red:
            return choice.assetName.flatMap { NSImage(named: $0) }
        }
    }

    private func apply(_ choice: AppIconChoice) {
        // A missing custom file (say, a deleted Application Support folder) falls back to Blue
        // rather than a blank icon. Assigning nil would restore the bundle's own icon instead.
        NSApp.applicationIconImage = image(for: choice) ?? image(for: .blue)
    }

    /// `Application Support/<app name>/CustomAppIcon.png`. Keyed by bundle name, like the typing
    /// history vault, so the release and Dev builds keep separate pictures.
    nonisolated static func standardCustomIconURL(bundle: Bundle = .main) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let appName = (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Cotabby"
        return support.appendingPathComponent(appName).appendingPathComponent("CustomAppIcon.png")
    }

    /// Redraws `image` aspect-fit and centred into a transparent square bitmap. Drawing through a
    /// fresh `NSBitmapImageRep` normalises every input (HEIC, multi-representation ICNS, odd DPI)
    /// into one predictable PNG, and keeps a non-square picture from being stretched in the Dock.
    static func squarePNGData(from image: NSImage, pixelSize: Int) -> Data? {
        guard image.size.width > 0, image.size.height > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: pixelSize,
                  pixelsHigh: pixelSize,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              )
        else {
            return nil
        }
        rep.size = NSSize(width: pixelSize, height: pixelSize)

        let side = CGFloat(pixelSize)
        let scale = min(side / image.size.width, side / image.size.height)
        let drawSize = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let drawRect = NSRect(
            x: (side - drawSize.width) / 2,
            y: (side - drawSize.height) / 2,
            width: drawSize.width,
            height: drawSize.height
        )

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: drawRect, from: .zero, operation: .copy, fraction: 1)
        context.flushGraphics()

        return rep.representation(using: .png, properties: [:])
    }
}
