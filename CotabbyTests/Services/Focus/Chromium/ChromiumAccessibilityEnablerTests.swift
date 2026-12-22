import AppKit
import ApplicationServices
import XCTest
@testable import Cotabby

/// Replays runs of focus polls and counts the wake-up writes they send. The policy tests pin each
/// rule; these pin what a user's Mac sees, above all that no app is ever written to on every poll.
@MainActor
final class ChromiumAccessibilityEnablerTests: XCTestCase {
    private let pollInterval: TimeInterval = 0.08
    private let chat = FakeApplication(pid: 501, bundleIdentifier: "com.example.chat", bundleURL: electronURL)
    private let native = FakeApplication(pid: 502, bundleIdentifier: "com.example.native", bundleURL: nativeURL)
    private let vsCode = FakeApplication(pid: 503, bundleIdentifier: "com.microsoft.VSCode", bundleURL: electronURL)
    private static let electronURL = URL(fileURLWithPath: "/Applications/Electron Example.app")
    private static let nativeURL = URL(fileURLWithPath: "/Applications/Native Example.app")

    private var now: TimeInterval = 1_000
    private var writes: [(pid: pid_t, at: TimeInterval)] = []
    private var answer: AXError = .success
    private var isCotabbyOff = false
    /// How long reading an app's bundle holds the poll up.
    private var bundleReadDuration: TimeInterval = 0
    private var defaults: UserDefaults!
    private var suiteName = ""

    override func setUp() async throws {
        suiteName = "ChromiumAccessibilityEnablerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - An app found by detection

    func test_aSleepingAppGetsTwoWritesPerActivationHoweverLongItStaysInFront() {
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 600)

        XCTAssertEqual(writes.map(\.pid), [chat.processIdentifier, chat.processIdentifier])
        XCTAssertGreaterThanOrEqual(writes[1].at - writes[0].at, 3, "Electron restarts its 2s wait on an earlier write")
    }

    /// Electron waits two seconds after a write, so the time a slow disk takes must not count.
    func test_theFollowUpWaitsFromTheWriteAndNotFromTheBundleRead() {
        bundleReadDuration = 5
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 60)

        XCTAssertEqual(writes.count, 2)
        XCTAssertGreaterThanOrEqual(writes[1].at - writes[0].at, 3)
    }

    func test_eachActivationStartsAgain() {
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 1)
        poll(enabler, native, seconds: 60)
        XCTAssertEqual(writes.count, 1, "The follow-up is dropped when the app leaves the front")

        poll(enabler, chat, seconds: 60)
        XCTAssertEqual(writes.count, 3)
    }

    /// A pause that covers the moment the second write falls due must not use it up.
    func test_aPauseDuringTheWaitOnlyPostponesTheSecondWrite() {
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 1)
        isCotabbyOff = true
        poll(enabler, chat, seconds: 60)
        XCTAssertEqual(writes.count, 1)

        isCotabbyOff = false
        poll(enabler, chat, seconds: 60)
        XCTAssertEqual(writes.count, 2)
    }

    /// macOS reuses process identifiers, and an app that quit must not answer for its successor.
    func test_aReusedProcessIdentifierStartsFromNothing() {
        answer = .attributeUnsupported
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 1)
        poll(enabler, native, seconds: 1)

        let successor = FakeApplication(pid: chat.processIdentifier, bundleIdentifier: "com.example.notes", bundleURL: Self.electronURL)
        answer = .success
        poll(enabler, successor, seconds: 1)
        XCTAssertEqual(writes.count, 2)
    }

    /// A busy app times out on every write. Retrying each poll would block the main thread each time.
    func test_anAppThatKeepsFailingIsHeldToTheSameTwoWrites() {
        answer = .cannotComplete
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 600)

        XCTAssertEqual(writes.count, 2)
    }

    func test_anAppThatRejectsTheAttributeIsNeverAskedAgain() {
        answer = .attributeUnsupported
        let enabler = makeEnabler()
        for _ in 0..<5 {
            poll(enabler, chat, seconds: 60)
            poll(enabler, native, seconds: 1)
        }

        XCTAssertEqual(writes.count, 1)
    }

    func test_aLaunchingAppIsWokenOnceItHasLaunched() {
        chat.hasLaunched = false
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 20)
        XCTAssertTrue(writes.isEmpty)

        chat.hasLaunched = true
        poll(enabler, chat, seconds: 1)
        XCTAssertEqual(writes.count, 1)
    }

    // MARK: - Apps left asleep

    func test_aNativeAppIsNeverWritten() {
        let enabler = makeEnabler()
        poll(enabler, native, seconds: 600)

        XCTAssertTrue(writes.isEmpty)
    }

    func test_anAppIsWokenOnlyOnceCotabbyIsOnForIt() {
        isCotabbyOff = true
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 60)
        XCTAssertTrue(writes.isEmpty)

        isCotabbyOff = false
        poll(enabler, chat, seconds: 1)
        XCTAssertEqual(writes.count, 1, "Turning Cotabby on must not wait for an app switch")
    }

    /// Coming back to an app that was woken before is an activation like any other, paused or not.
    func test_anAppReturnedToDuringAPauseIsWokenWhenThePauseEnds() {
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 60)
        poll(enabler, native, seconds: 1)
        isCotabbyOff = true
        poll(enabler, chat, seconds: 60)
        XCTAssertEqual(writes.count, 2, "Nothing is sent during the pause")

        isCotabbyOff = false
        poll(enabler, chat, seconds: 600)
        XCTAssertEqual(writes.count, 4, "Both writes of the activation go out, and no more")
    }

    func test_theKillSwitchLeavesOnlyTheNamedList() {
        defaults.set(true, forKey: ChromiumAccessibilityEnabler.electronDetectionDisabledDefaultsKey)
        let enabler = makeEnabler()
        poll(enabler, chat, seconds: 60)
        XCTAssertTrue(writes.isEmpty)

        poll(enabler, vsCode, seconds: 1)
        XCTAssertEqual(writes.map(\.pid), [vsCode.processIdentifier])
    }

    // MARK: - Listed apps

    /// VS Code hears that an assistive client is there only from a write that arrives with its tree
    /// already on, so the named editors get the follow-up too.
    func test_aListedEditorAlsoGetsTheFollowUp() {
        let enabler = makeEnabler()
        poll(enabler, vsCode, seconds: 600)

        XCTAssertEqual(writes.count, 2)
    }

    func test_aListedEditorGetsOneWritePerActivationWhileCotabbyIsOff() {
        isCotabbyOff = true
        let enabler = makeEnabler()
        for _ in 0..<3 {
            poll(enabler, vsCode, seconds: 60)
            poll(enabler, native, seconds: 1)
        }

        XCTAssertEqual(writes.count, 3)
    }

    func test_aListedBrowserKeepsItsSingleWritePerProcess() {
        let chrome = FakeApplication(pid: 504, bundleIdentifier: "com.google.Chrome", bundleURL: Self.electronURL)
        let enabler = makeEnabler()
        for _ in 0..<3 {
            poll(enabler, chrome, seconds: 60)
            poll(enabler, native, seconds: 1)
        }

        XCTAssertEqual(writes.count, 1)
    }

    // MARK: - Rig

    private func makeEnabler() -> ChromiumAccessibilityEnabler {
        ChromiumAccessibilityEnabler(
            isCotabbyOff: { _ in self.isCotabbyOff },
            bundleInspector: ElectronBundleInspector { url in
                self.now += self.bundleReadDuration
                return ElectronBundleFacts(
                    principalClass: url == Self.electronURL ? "AtomApplication" : "NSApplication",
                    hasAsarIntegrity: false,
                    frameworkNames: []
                )
            },
            userDefaults: defaults,
            writeManualAccessibility: { pid in
                self.writes.append((pid, self.now))
                return self.answer
            },
            uptime: { self.now }
        )
    }

    private func poll(_ enabler: ChromiumAccessibilityEnabler, _ application: NSRunningApplication, seconds: TimeInterval) {
        for _ in 0..<Int(seconds / pollInterval) {
            enabler.primeIfNeeded(application: application)
            now += pollInterval
        }
    }
}

/// A frontmost application that exists only on paper: the enabler reads these properties and
/// nothing else, so no real process is ever addressed.
private final class FakeApplication: NSRunningApplication, @unchecked Sendable {
    var hasLaunched = true
    private let pid: pid_t
    private let identifier: String
    private let url: URL

    init(pid: pid_t, bundleIdentifier: String, bundleURL: URL) {
        self.pid = pid
        identifier = bundleIdentifier
        url = bundleURL
        super.init()
    }

    override var processIdentifier: pid_t { pid }
    override var bundleIdentifier: String? { identifier }
    override var bundleURL: URL? { url }
    override var localizedName: String? { "Example" }
    override var isFinishedLaunching: Bool { hasLaunched }
}
