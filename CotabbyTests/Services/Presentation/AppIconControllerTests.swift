import AppKit
import XCTest
@testable import Cotabby

/// Covers the parts of `AppIconController` that do not need a running Dock: normalising an imported
/// picture, and keeping the stored choice and the file on disk consistent.
@MainActor
final class AppIconControllerTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppIconControllerTests-\(UUID().uuidString)")
        defaults = IsolatedUserDefaults.make()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
        defaults = nil
        super.tearDown()
    }

    private func makeImage(width: CGFloat, height: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
    }

    func test_squarePNGData_fitsAnyAspectRatioIntoASquare() throws {
        let data = try XCTUnwrap(AppIconController.squarePNGData(from: makeImage(width: 300, height: 100), pixelSize: 64))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(rep.pixelsWide, 64)
        XCTAssertEqual(rep.pixelsHigh, 64)
        // A wide picture is letterboxed, not stretched: the top row stays transparent.
        XCTAssertEqual(rep.colorAt(x: 32, y: 0)?.alphaComponent ?? 1, 0, accuracy: 0.01)
        XCTAssertEqual(rep.colorAt(x: 32, y: 32)?.alphaComponent ?? 0, 1, accuracy: 0.01)
    }

    /// The XCTest host builds the controller with `loadsStoredIcon: false`, so an imported picture
    /// on disk is never read there.
    func test_controllerThatDoesNotLoadStoredIconIgnoresAnExistingFile() throws {
        let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
        let iconURL = directory.appendingPathComponent("CustomAppIcon.png")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(AppIconController.squarePNGData(from: makeImage(width: 40, height: 40), pixelSize: 40))
            .write(to: iconURL)

        XCTAssertNotNil(AppIconController(suggestionSettings: settings, customIconURL: iconURL).customIcon)
        XCTAssertNil(AppIconController(suggestionSettings: settings, customIconURL: iconURL, loadsStoredIcon: false)
            .customIcon)
    }

    func test_importSelectsCustomAndRemoveFallsBackToDefault() throws {
        let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
        let iconURL = directory.appendingPathComponent("CustomAppIcon.png")
        let controller = AppIconController(suggestionSettings: settings, customIconURL: iconURL)
        XCTAssertNil(controller.customIcon)

        let sourceURL = directory.appendingPathComponent("source.png")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(AppIconController.squarePNGData(from: makeImage(width: 40, height: 40), pixelSize: 40))
            .write(to: sourceURL)

        try controller.importCustomIcon(from: sourceURL)
        XCTAssertEqual(settings.appIconChoice, .custom)
        XCTAssertNotNil(controller.customIcon)
        XCTAssertTrue(FileManager.default.fileExists(atPath: iconURL.path))

        try controller.removeCustomIcon()
        XCTAssertEqual(settings.appIconChoice, .blue)
        XCTAssertNil(controller.customIcon)
        XCTAssertFalse(FileManager.default.fileExists(atPath: iconURL.path))
    }

    func test_removeKeepsThePictureWhenTheFileCannotBeDeleted() throws {
        let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
        let iconURL = directory.appendingPathComponent("CustomAppIcon.png")
        let controller = AppIconController(suggestionSettings: settings, customIconURL: iconURL)
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppIconControllerTests-source-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: sourceURL) }
        try XCTUnwrap(AppIconController.squarePNGData(from: makeImage(width: 40, height: 40), pixelSize: 40))
            .write(to: sourceURL)
        try controller.importCustomIcon(from: sourceURL)

        // A read-only folder refuses to delete the file inside it.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }

        XCTAssertThrowsError(try controller.removeCustomIcon())
        XCTAssertEqual(settings.appIconChoice, .custom)
        XCTAssertNotNil(controller.customIcon)
        XCTAssertTrue(FileManager.default.fileExists(atPath: iconURL.path))
    }

    func test_removeTreatsAnAlreadyMissingFileAsRemoved() throws {
        let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
        let iconURL = directory.appendingPathComponent("CustomAppIcon.png")
        let controller = AppIconController(suggestionSettings: settings, customIconURL: iconURL)
        let sourceURL = directory.appendingPathComponent("source.png")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(AppIconController.squarePNGData(from: makeImage(width: 40, height: 40), pixelSize: 40))
            .write(to: sourceURL)
        try controller.importCustomIcon(from: sourceURL)
        try FileManager.default.removeItem(at: iconURL)

        XCTAssertNoThrow(try controller.removeCustomIcon())
        XCTAssertEqual(settings.appIconChoice, .blue)
        XCTAssertNil(controller.customIcon)
    }

    func test_importRejectsAFileThatIsNotAnImage() throws {
        let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
        let controller = AppIconController(
            suggestionSettings: settings,
            customIconURL: directory.appendingPathComponent("CustomAppIcon.png")
        )
        let textURL = directory.appendingPathComponent("notes.txt")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: textURL)

        XCTAssertThrowsError(try controller.importCustomIcon(from: textURL))
        XCTAssertEqual(settings.appIconChoice, .blue)
    }

    func test_everyBundledChoiceAndGlyphHasAnAsset() {
        for choice in AppIconChoice.allCases {
            guard let name = choice.assetName else { continue }
            XCTAssertNotNil(NSImage(named: name), "missing app icon asset \(name)")
        }
        for glyph in MenuBarGlyph.allCases {
            XCTAssertNotNil(NSImage(named: glyph.assetName), "missing menu bar asset \(glyph.assetName)")
        }
    }
}
