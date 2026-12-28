import XCTest
@testable import Cotabby

/// The disk half of Electron detection: what is read from a bundle, and how often.
@MainActor
final class ElectronBundleInspectorTests: XCTestCase {
    private let electronFacts = ElectronBundleFacts(
        principalClass: "AtomApplication", hasAsarIntegrity: true, frameworkNames: []
    )
    private let nativeFacts = ElectronBundleFacts(
        principalClass: "NSApplication", hasAsarIntegrity: false, frameworkNames: []
    )
    private let appURL = URL(fileURLWithPath: "/Applications/Example.app")

    // MARK: - How often a bundle is read

    func test_anAppThatCouldBeReadIsReadOnce() {
        for (facts, expected) in [(electronFacts, true), (nativeFacts, false)] {
            var reads = 0
            let inspector = ElectronBundleInspector { _ in
                reads += 1
                return facts
            }
            for poll in 0..<50 {
                XCTAssertEqual(
                    inspector.isElectron(bundleIdentifier: "com.example.app", bundleURL: appURL, at: Double(poll) * 60), expected
                )
            }
            XCTAssertEqual(reads, 1)
        }
    }

    /// An app caught in the middle of its own update is unreadable for a moment, not for good.
    func test_aFailedReadIsTriedAgainButNotOnEveryPoll() {
        var reads = 0
        var facts: ElectronBundleFacts?
        let inspector = ElectronBundleInspector { _ in
            reads += 1
            return facts
        }
        for poll in 0..<500 {
            XCTAssertFalse(inspector.isElectron(bundleIdentifier: "com.example.app", bundleURL: appURL, at: Double(poll) * 0.08))
        }
        XCTAssertEqual(reads, 1)

        facts = electronFacts
        XCTAssertTrue(inspector.isElectron(bundleIdentifier: "com.example.app", bundleURL: appURL, at: 60))
        XCTAssertEqual(reads, 2)
    }

    /// Run from its disk image first and installed afterwards, an app must not stay refused.
    func test_aRefusedLocationIsNeitherOpenedNorRemembered() {
        var opened: [URL] = []
        let inspector = ElectronBundleInspector { url in
            opened.append(url)
            return self.electronFacts
        }
        let downloaded = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads/Example.app")
        for url in [URL(fileURLWithPath: "/Volumes/Example/Example.app"), downloaded] {
            XCTAssertFalse(inspector.isElectron(bundleIdentifier: "com.example.app", bundleURL: url, at: 0))
        }
        XCTAssertEqual(opened, [], "Opening these would make macOS ask the user about the folder or volume")

        XCTAssertTrue(inspector.isElectron(bundleIdentifier: "com.example.app", bundleURL: appURL, at: 1))
        XCTAssertEqual(opened, [appURL])
    }

    func test_eachAppGetsItsOwnVerdict() {
        let inspector = ElectronBundleInspector { url in
            url.lastPathComponent == "Example.app" ? self.electronFacts : self.nativeFacts
        }
        XCTAssertTrue(inspector.isElectron(bundleIdentifier: "com.example.app", bundleURL: appURL, at: 0))
        XCTAssertFalse(inspector.isElectron(
            bundleIdentifier: "com.example.native", bundleURL: URL(fileURLWithPath: "/Applications/Native.app"), at: 0
        ))
    }

    // MARK: - What is read

    func test_factsComeFromInfoPlistAndTheFrameworksFolder() throws {
        let bundle = try makeBundle(
            info: ["NSPrincipalClass": "AtomApplication", "ElectronAsarIntegrity": ["Resources/app.asar": ["algorithm": "SHA256"]]],
            frameworks: ["Electron Framework.framework", "Squirrel.framework"]
        )
        XCTAssertEqual(ElectronBundleInspector.facts(at: bundle), ElectronBundleFacts(
            principalClass: "AtomApplication",
            hasAsarIntegrity: true,
            frameworkNames: ["Electron Framework.framework", "Squirrel.framework"]
        ))
    }

    /// Most small native apps ship no Frameworks folder; that is an answer, not a failure.
    func test_aMissingFrameworksFolderStillYieldsFacts() throws {
        let bundle = try makeBundle(info: ["NSPrincipalClass": "NSApplication"], frameworks: [])
        XCTAssertEqual(ElectronBundleInspector.facts(at: bundle), nativeFacts)
    }

    func test_anUnreadableBundleYieldsNoFacts() throws {
        XCTAssertNil(ElectronBundleInspector.facts(at: temporaryURL()), "No bundle at all")

        let damaged = try makeBundle(info: [:], frameworks: ["Electron Framework.framework"])
        try Data("not a property list".utf8).write(to: damaged.appendingPathComponent("Contents/Info.plist"))
        XCTAssertNil(ElectronBundleInspector.facts(at: damaged), "An Info.plist that does not parse")
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ElectronBundleInspectorTests-\(UUID().uuidString).app")
    }

    private func makeBundle(info: [String: Any], frameworks: [String]) throws -> URL {
        let bundle = temporaryURL()
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: bundle) }
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        for framework in frameworks {
            try FileManager.default.createDirectory(
                at: contents.appendingPathComponent("Frameworks/\(framework)", isDirectory: true), withIntermediateDirectories: true
            )
        }
        return bundle
    }
}
