import XCTest
@testable import Cotabby

/// Detection on the bundle shapes real apps ship, recorded as facts so no app has to be installed.
final class ElectronBundleDetectorTests: XCTestCase {
    private let electronFrameworks: Set<String> = [
        "Electron Framework.framework", "Mantle.framework", "ReactiveObjC.framework", "Squirrel.framework", "Example Helper.app"
    ]

    private func isElectron(
        principalClass: String? = nil, asarIntegrity: Bool = false, frameworks: Set<String> = []
    ) -> Bool {
        ElectronBundleDetector.isElectron(ElectronBundleFacts(
            principalClass: principalClass, hasAsarIntegrity: asarIntegrity, frameworkNames: frameworks
        ))
    }

    func test_anOrdinaryElectronAppIsRecognized() {
        XCTAssertTrue(isElectron(principalClass: "AtomApplication", asarIntegrity: true, frameworks: electronFrameworks))
    }

    /// Older or differently packaged builds carry only part of the evidence; each part is enough.
    func test_eachPieceOfEvidenceIsEnoughAlone() {
        XCTAssertTrue(isElectron(principalClass: "AtomApplication"))
        XCTAssertTrue(isElectron(principalClass: "NSApplication", asarIntegrity: true))
        XCTAssertTrue(isElectron(principalClass: "NSApplication", frameworks: electronFrameworks))
    }

    /// Discord's bundle holds no Electron framework, so only its Info.plist gives it away.
    func test_discordShapedBundleIsElectronWithoutTheFramework() {
        XCTAssertTrue(isElectron(
            principalClass: "AtomApplication", asarIntegrity: true,
            frameworks: ["Mantle.framework", "ReactiveObjC.framework", "Squirrel.framework"]
        ))
    }

    func test_chromeIsNotElectron() {
        XCTAssertFalse(isElectron(principalClass: "BrowserCrApplication", frameworks: ["Google Chrome Framework.framework"]))
    }

    /// The Codex desktop app carries Electron's asar hashes but runs as Chromium's own class.
    func test_codexIsNotElectronDespiteItsAsarHashes() {
        XCTAssertFalse(isElectron(
            principalClass: "BrowserCrApplication", asarIntegrity: true,
            frameworks: ["Codex Framework.framework", "Sparkle.framework"]
        ))
    }

    /// OBS and Spotify embed Chromium through CEF, which knows nothing of Electron's attribute.
    func test_embeddedFrameworkHostsAreNotElectron() {
        XCTAssertFalse(isElectron(frameworks: ["Chromium Embedded Framework.framework", "QtCore.framework"]))
        XCTAssertFalse(isElectron(
            principalClass: "ExampleClientApplication", frameworks: ["Chromium Embedded Framework.framework"]
        ))
    }

    func test_nativeAppsAreNotElectron() {
        XCTAssertFalse(isElectron(principalClass: "NSApplication", frameworks: ["Sparkle.framework"]))
        XCTAssertFalse(isElectron(principalClass: "NSApplication", frameworks: ["RenderkitMacOS.framework"]), "CapCut")
        XCTAssertFalse(isElectron())
    }

    // MARK: - Which bundles may be opened

    func test_ordinaryInstallLocationsMayBeInspected() {
        for path in ["/Applications/Example.app", "/Applications/Utilities/Example.app", "/Users/someone/Applications/Example.app",
                     "/private/var/folders/ab/cd/AppTranslocation/1234/d/Example.app"] {
            XCTAssertTrue(ElectronBundleDetector.mayInspect(bundlePath: path, homeDirectory: "/Users/someone"), path)
        }
    }

    /// Opening a file here makes macOS ask the user to let Cotabby into the folder or volume.
    func test_foldersBehindAPrivacyPromptAreNotInspected() {
        for path in ["/Users/someone/Downloads/Example.app", "/Users/someone/Desktop/Example.app",
                     "/Users/someone/Documents/Tools/Example.app", "/Volumes/Example/Example.app"] {
            XCTAssertFalse(ElectronBundleDetector.mayInspect(bundlePath: path, homeDirectory: "/Users/someone"), path)
        }
    }
}
