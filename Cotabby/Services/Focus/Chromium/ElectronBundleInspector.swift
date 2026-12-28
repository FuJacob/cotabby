import Foundation
import Logging

/// File overview:
/// Reads the bundle facts `ElectronBundleDetector` judges, and remembers the verdict.
///
/// This is the disk half of Electron detection, kept apart from the rules so those stay pure. It is
/// called from the focus poll on the main actor, which is why it is small and cached: one Info.plist
/// and one directory listing, both of a bundle the system loaded moments ago.
///
/// Only an answer is remembered for good, meaning until Cotabby quits: an app that was read is taken
/// to stay what it was. Not getting an answer is not a verdict. An app run from a disk image is
/// refused by its location, and one caught in the middle of its own update cannot be read, and both
/// are ordinary apps a minute later.
///
/// Owned by `ChromiumAccessibilityEnabler`, its only caller, and lives as long as it does.
@MainActor
final class ElectronBundleInspector {
    /// How long a bundle that could not be read is left alone before it is tried again.
    static let failedReadRetryInterval: TimeInterval = 60

    /// Everything below is keyed by bundle identifier.
    private var verdicts: [String: Bool] = [:]
    /// Uptime of the last read that failed.
    private var failedReads: [String: TimeInterval] = [:]
    /// Apps whose refusal has been logged, so a poll loop writes that line once.
    private var loggedRefusals: Set<String> = []
    private let homeDirectory = NSHomeDirectory()
    private let readFacts: (URL) -> ElectronBundleFacts?

    /// `readFacts` is injected so tests can count reads without a bundle on disk.
    init(readFacts: @escaping (URL) -> ElectronBundleFacts? = ElectronBundleInspector.facts(at:)) {
        self.readFacts = readFacts
    }

    // Xcode 26.0-26.3 emits an isolated deinit for a stored-property @MainActor class whose
    // teardown double-frees when a test-scoped instance deallocates ("pointer being freed was not
    // allocated"). Nothing here needs main-actor cleanup, so a nonisolated deinit is equivalent.
    nonisolated deinit {}

    /// Whether the app is known to be Electron. False also covers "could not be told yet".
    func isElectron(bundleIdentifier: String, bundleURL: URL?, at uptime: TimeInterval) -> Bool {
        if let known = verdicts[bundleIdentifier] {
            return known
        }
        guard let bundleURL else { return false }
        guard ElectronBundleDetector.mayInspect(bundlePath: bundleURL.path, homeDirectory: homeDirectory) else {
            if loggedRefusals.insert(bundleIdentifier).inserted {
                CotabbyLogger.focus.debug("ELECTRON-DETECT left \(bundleIdentifier) alone: it runs from a guarded folder or volume")
            }
            return false
        }
        if let failedAt = failedReads[bundleIdentifier], uptime - failedAt < Self.failedReadRetryInterval {
            return false
        }
        guard let facts = readFacts(bundleURL) else {
            failedReads[bundleIdentifier] = uptime
            return false
        }
        let verdict = ElectronBundleDetector.isElectron(facts)
        verdicts[bundleIdentifier] = verdict
        if verdict {
            CotabbyLogger.focus.debug("ELECTRON-DETECT \(bundleIdentifier) is built on Electron")
        }
        return verdict
    }

    /// Reads Info.plist directly instead of through `Bundle`, which would keep every inspected app's
    /// bundle object alive for the rest of the process.
    nonisolated static func facts(at bundleURL: URL) -> ElectronBundleFacts? {
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        guard let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) else {
            return nil
        }
        // An app without a Frameworks folder is an ordinary small app, not an unreadable one.
        let frameworks = try? FileManager.default.contentsOfDirectory(
            atPath: contents.appendingPathComponent("Frameworks", isDirectory: true).path
        )
        return ElectronBundleFacts(
            principalClass: info["NSPrincipalClass"] as? String,
            hasAsarIntegrity: info["ElectronAsarIntegrity"] != nil,
            frameworkNames: Set(frameworks ?? [])
        )
    }
}
