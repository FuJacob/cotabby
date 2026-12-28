import AppKit
import ApplicationServices
import Foundation
import Logging

/// Wakes the dormant web-accessibility tree of Chromium-family browsers and Electron apps so their
/// web text becomes readable.
///
/// Two ways in. The browsers and editors `BrowserAppDetector` names are always primed. Any other app
/// is primed when `ElectronBundleInspector` finds Electron in its bundle and
/// `ChromiumPrimingPolicy.mayWakeUnlistedApp` allows it. Being woken that way grants nothing else:
/// the cursor hit test, the deeper element walk and the Tab exceptions still ask the named list, and
/// `AXEnhancedUserInterface` is never written, since it makes window managers misplace windows.
///
/// Chromium and Electron build their web accessibility tree lazily: it stays asleep until an
/// assistive-technology client signals interest by setting `AXManualAccessibility` on the
/// application. Without this, a Chrome renderer reports itself AX-unaware and the system-wide
/// focus query keeps returning the omnibox (or nil) no matter where the user clicks in the page.
///
/// Priming is set on the **browser process** element, never on renderer subprocesses (which have
/// no OS-level AX element); the browser owns the composed tree and fans the request out to
/// renderers over IPC. New tabs/renderers spawned after Cotabby launches are covered because the
/// browser rebuilds the tree on demand once primed.
///
/// Owned by `FocusTracker`, which calls it once per poll and lends it the one fact it cannot know:
/// whether Cotabby is off for an app.
///
/// `@MainActor` because all AX calls must run on the main thread, matching `FocusTracker`.
@MainActor
final class ChromiumAccessibilityEnabler {
    /// One running app. macOS reuses process identifiers, and entries outlive their process, so the
    /// pid alone would let a new app inherit what a quit one answered and never be primed.
    private struct ProcessKey: Hashable {
        let pid: pid_t
        let bundleIdentifier: String?
    }

    /// What each browser process answered: primed, or unsupported (some Electron builds do not
    /// advertise `AXManualAccessibility`). A process with no entry has not been primed yet.
    private var processStates: [ProcessKey: ChromiumPrimingPolicy.ProcessState] = [:]

    /// The frontmost PID seen on the previous poll tick, used to detect activation edges. Updated on
    /// every call (including for apps we never prime) so a switch away and back is always an edge.
    private var lastFrontmostPID: pid_t?

    /// Whether this activation's first write has yet to go out. An app that may not be woken right now
    /// (Cotabby is paused, the kill switch is on) keeps it owed.
    private var isFirstWriteOwed = false

    /// Uptime of this activation's first write while its second is still owed, otherwise nil. Belongs
    /// to the frontmost app, so every activation edge drops it: Chromium pauses a covered window,
    /// and writing to an app in the background would be wasted.
    private var firstWriteAt: TimeInterval?

    /// The same answer that stops `FocusTracker` from walking an app's tree: Cotabby is off, paused,
    /// or disabled for this bundle identifier.
    private let isCotabbyOff: @MainActor (String?) -> Bool
    private let bundleInspector: ElectronBundleInspector
    private let userDefaults: UserDefaults
    private let writeManualAccessibility: @MainActor (pid_t) -> AXError
    private let uptime: () -> TimeInterval

    /// The last four are injected only by tests, which count the writes a run of polls sends.
    init(
        isCotabbyOff: @escaping @MainActor (String?) -> Bool,
        bundleInspector: ElectronBundleInspector? = nil,
        userDefaults: UserDefaults = .standard,
        writeManualAccessibility: @escaping @MainActor (pid_t) -> AXError = {
            AXHelper.setManualAccessibility(true, forApplicationPID: $0)
        },
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.isCotabbyOff = isCotabbyOff
        self.bundleInspector = bundleInspector ?? ElectronBundleInspector()
        self.userDefaults = userDefaults
        self.writeManualAccessibility = writeManualAccessibility
        self.uptime = uptime
    }

    // Same Xcode 26.0-26.3 teardown bug as `ElectronBundleInspector`; nothing here needs the main
    // actor to be cleaned up.
    nonisolated deinit {}

    /// Primes the application if it is a Chromium/Electron surface we cover and has not been primed
    /// (or marked unsupported) yet. Safe to call every poll tick. `ChromiumPrimingPolicy` decides
    /// when a process is primed again and which fallbacks follow a rejected write.
    func primeIfNeeded(application: NSRunningApplication) {
        let pid = application.processIdentifier
        if pid != lastFrontmostPID {
            isFirstWriteOwed = true
            firstWriteAt = nil
        }
        lastFrontmostPID = pid

        let bundleIdentifier = application.bundleIdentifier
        let process = ProcessKey(pid: pid, bundleIdentifier: bundleIdentifier)
        let isListed = BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: bundleIdentifier)
        // Everything but a listed browser: those keep their single write per process.
        let isReasserted = !isListed || BrowserAppDetector.isElectronEditor(bundleIdentifier: bundleIdentifier)
        let now = uptime()
        let isFollowUp = ChromiumPrimingPolicy.shouldFollowUp(
            firstWriteAt: firstWriteAt, now: now, isCotabbyOff: { isCotabbyOff(bundleIdentifier) }
        )
        guard pid > 0,
              isFollowUp || ChromiumPrimingPolicy.shouldPrime(
                  state: processStates[process],
                  isFirstWriteOwed: isFirstWriteOwed,
                  isElectronEditor: isReasserted
              ),
              isListed || mayWakeUnlisted(application, at: now)
        else {
            return
        }
        // Spent only now that the write goes out, so a pause or the kill switch cannot use it up.
        isFirstWriteOwed = false
        firstWriteAt = nil
        // Read again here: the check above may have waited for the disk, and the follow-up has to be
        // three seconds from the write, not from the start of this poll.
        let writtenAt = uptime()

        switch writeManualAccessibility(pid) {
        case .success:
            processStates[process] = .primed
            if isReasserted, !isFollowUp { firstWriteAt = writtenAt }
            CotabbyLogger.focus.debug(
                "CHROME-PRIME enabled web accessibility for \(application.localizedName ?? "?")",
                metadata: ["listed": .stringConvertible(isListed), "follow_up": .stringConvertible(isFollowUp)])
        case .attributeUnsupported:
            // Without a fallback that took, this is an Electron build that does not expose the
            // attribute or an app that never had it; stop retrying.
            let isAwake = wakeByFallback(application)
            processStates[process] = isAwake ? .primed : .unsupported
            if !isAwake {
                CotabbyLogger.focus.debug(
                    "CHROME-PRIME rejected by \(application.localizedName ?? "?")",
                    metadata: ["listed": .stringConvertible(isListed)])
            }
        default:
            // Transient (app still launching, busy): leave a listed app unmarked so the next tick
            // retries. An unlisted app gets this activation's second write instead of one per tick.
            guard !isListed else { break }
            processStates[process] = .primed
            if !isFollowUp { firstWriteAt = writtenAt }
        }
    }

    /// Tries the other ways to wake a process that rejected `AXManualAccessibility`, and says whether
    /// one took. The policy offers any only to the browsers and the Codex shell it names.
    private func wakeByFallback(_ application: NSRunningApplication) -> Bool {
        let pid = application.processIdentifier
        let fallbacks = ChromiumPrimingPolicy.fallbacksAfterManualAccessibilityUnsupported(
            isChromiumBrowser: BrowserAppDetector.isChromiumBrowser(bundleIdentifier: application.bundleIdentifier),
            isCodexDesktop: BrowserAppDetector.isCodexDesktop(bundleIdentifier: application.bundleIdentifier),
            isEnhancedUserInterfaceDisabled: Self.isEnhancedUserInterfaceDisabled
        )
        for fallback in fallbacks {
            switch fallback {
            case .enhancedUserInterface:
                // Without Chrome's full accessibility mode it answers caret markers but never
                // character bounds or fonts, and the ghost can only guess the host's typeface.
                // Measured 2026-09: all four test fields returned empty bounds and an empty
                // font dictionary until this flag was set.
                if AXHelper.setEnhancedUserInterface(true, forApplicationPID: pid) {
                    CotabbyLogger.focus.debug(
                        "CHROME-PRIME enabled enhanced accessibility for \(application.localizedName ?? "?")")
                    return true
                }
            case .enhancedUserInterfaceConfirmedByReadBack:
                if AXHelper.setEnhancedUserInterface(true, forApplicationPID: pid, trustingWriteResult: false) {
                    return true
                }
            }
        }
        return false
    }

    /// Whether an app nobody named should be woken. An app still launching is left for a later poll:
    /// it cannot answer yet, and the failed write would spend one of the two this activation has.
    private func mayWakeUnlisted(_ application: NSRunningApplication, at now: TimeInterval) -> Bool {
        guard application.isFinishedLaunching, let bundleIdentifier = application.bundleIdentifier else { return false }
        return ChromiumPrimingPolicy.mayWakeUnlistedApp(
            bundleIdentifier: bundleIdentifier,
            isDetectionDisabled: userDefaults.bool(forKey: Self.electronDetectionDisabledDefaultsKey),
            isElectron: {
                bundleInspector.isElectron(bundleIdentifier: bundleIdentifier, bundleURL: application.bundleURL, at: now)
            },
            isCotabbyOff: { isCotabbyOff(bundleIdentifier) }
        )
    }

    /// Kill switch for waking apps found by detection, leaving only the ones `BrowserAppDetector`
    /// names. For an app that turns slow or changes its behavior once its tree is awake. An app that
    /// is already awake stays so until it is relaunched, because Cotabby never writes `false`: that
    /// would put the tree to sleep for every other assistive client too.
    ///
    /// The known change of behavior is the VS Code family's. Told that an assistive client is there,
    /// such an editor can ask "Screen reader usage detected. Do you want to enable
    /// editor.accessibilitySupport...". Answering No sets that option to `off` in the user's settings,
    /// and from then on the editor ignores every wake-up, Cotabby's included, until it is set back to
    /// `auto` or `on`. VS Code is on the named list and could always ask this; Cursor and the other
    /// forks can since detection wakes them.
    static let electronDetectionDisabledDefaultsKey = "cotabbyElectronDetectionDisabled"

    /// Kill switch for the Chromium enhanced-accessibility fallback. Some window managers misplace
    /// windows of apps that have `AXEnhancedUserInterface` set; a user who hits that can turn the
    /// fallback off and keep the caret-marker geometry (with font matching by size only).
    static let enhancedUserInterfaceDisabledDefaultsKey = "cotabbyChromiumEnhancedAccessibilityDisabled"

    private static var isEnhancedUserInterfaceDisabled: Bool {
        UserDefaults.standard.bool(forKey: enhancedUserInterfaceDisabledDefaultsKey)
    }
}
