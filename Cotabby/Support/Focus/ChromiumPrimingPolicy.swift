import Foundation

/// The decisions behind `ChromiumAccessibilityEnabler`, kept free of Accessibility writes so they
/// can be unit tested: whether an app nobody named may be woken, whether a process should be primed
/// on this poll, when one more write is owed, and which fallbacks to try when a process rejects
/// `AXManualAccessibility`.
nonisolated enum ChromiumPrimingPolicy {
    /// What is known about one process. A process that was never primed has no entry.
    enum ProcessState: Equatable, Sendable {
        /// A priming write was accepted. Throttles priming to once per process (and once per
        /// activation for Electron editors) so the per-tick call is a cheap lookup. An app found by
        /// detection is marked primed even when the write failed in passing, so a busy app is held
        /// to its writes per activation instead of being retried on every poll.
        case primed
        /// Every way of priming was rejected as unsupported; retrying each tick would be a doomed
        /// cross-process write.
        case unsupported
    }

    /// A way to wake the web accessibility tree once `AXManualAccessibility` is unsupported.
    enum Fallback: Equatable, Sendable {
        /// `AXEnhancedUserInterface`, trusting a successful write.
        case enhancedUserInterface
        /// `AXEnhancedUserInterface`, believing only the value read back afterwards.
        case enhancedUserInterfaceConfirmedByReadBack
    }

    /// Password managers and wallets that are not in `TypingHistoryDefaultExclusions`. Exact
    /// identifiers, as in that list: a guessed one would only look like protection. It is a list of
    /// known apps and not a way to recognise one, so a wallet missing from it is woken like any other
    /// Electron app until it is added or the user turns Cotabby off for it.
    private static let secretKeepingBundleIdentifiers: Set<String> = [
        "com.keepersecurity.passwordmanager", // Keeper
        "net.antelle.keeweb",                 // KeeWeb
        "app.padloc",                         // Padloc
        "pw.buttercup.desktop",               // Buttercup
        "app.bramble.desktop",                // Bramble
        "com.jumpcloud.pwm.desktop.live",     // JumpCloud Password Manager
        "com.ledger.live",                    // Ledger Wallet
        "io.atomicwallet",                    // Atomic Wallet
        "com.electron.exodus",                // Exodus
        "so.onekey.wallet.desktop",           // OneKey
        "com.electron.daedalus-mainnet",      // Daedalus
        "com.mymonero.mymonero-desktop",      // MyMonero
        "io.trezor.TrezorSuite"               // Trezor Suite
    ]

    /// Whether an app outside `BrowserAppDetector`'s named list may be woken because its bundle says
    /// it is built on Electron.
    ///
    /// Waking a tree is not private to Cotabby: once it is up, every assistive client on the Mac can
    /// read the app's windows. That is the user's gain in a chat app and nobody's in the rest, so
    /// these stay asleep:
    /// - the password managers and wallets listed above, whose windows are the vault;
    /// - terminals, where Cotabby never completes, so waking one would only cost it work;
    /// - apps where Cotabby is off, paused or disabled, for the same reason (a listed app is still
    ///   woken there, as before).
    ///
    /// The two closures come last because they cost more than a set lookup: the first may read the
    /// bundle from disk, so an excluded app's bundle is never opened.
    static func mayWakeUnlistedApp(
        bundleIdentifier: String,
        isDetectionDisabled: Bool,
        isElectron: () -> Bool,
        isCotabbyOff: () -> Bool
    ) -> Bool {
        guard !isDetectionDisabled,
              !TypingHistoryDefaultExclusions.isExcluded(bundleIdentifier: bundleIdentifier),
              !secretKeepingBundleIdentifiers.contains(bundleIdentifier),
              !TerminalAppDetector.isTerminal(bundleIdentifier: bundleIdentifier)
        else {
            return false
        }
        return isElectron() && !isCotabbyOff()
    }

    /// Whether to send the `AXManualAccessibility` write this poll.
    ///
    /// Electron editors are re-primed on every activation edge (each time the app becomes
    /// frontmost), not just once per process. Observed on VS Code: the first write returns success
    /// while the app is long-running, yet the web-AX tree stays dormant for minutes; a later
    /// re-assert wakes it promptly. One extra AX write per app switch is negligible, and Chromium
    /// browsers keep the once-per-process behavior that already works for them. An app woken by
    /// detection is treated as an Electron editor here; `shouldFollowUp` adds the write after this one.
    ///
    /// `isFirstWriteOwed` holds from the activation edge until a write goes out, not for the edge's own
    /// poll alone: an app reached while Cotabby is paused is woken when the pause ends, without waiting
    /// for the next app switch.
    static func shouldPrime(state: ProcessState?, isFirstWriteOwed: Bool, isElectronEditor: Bool) -> Bool {
        switch state {
        case .unsupported:
            return false
        case .primed:
            return isFirstWriteOwed && isElectronEditor
        case nil:
            return true
        }
    }

    /// How long after an activation's first write the second one is sent: clear of the two seconds
    /// Electron waits, with room for the renderer to build the tree.
    static let followUpDelay: TimeInterval = 3

    /// Whether to send the second and last write of an activation to an Electron app.
    ///
    /// An accepted write proves nothing. Current Electron versions switch the tree on two seconds
    /// after the write, and a write inside those two seconds starts the wait again. They also tell
    /// the app at once, with the state from before the switch, so VS Code records "no assistive
    /// client" and keeps its editor's text to itself until a second write arrives with the tree
    /// already on. Waiting for the user to switch away and back is what left it silent for minutes.
    ///
    /// The write goes out whatever the focused field shows, because nothing Cotabby can read tells
    /// an informed editor from an uninformed one. VS Code's shows no text, but Cursor's, built on an
    /// older editor, shows the one word before the caret, and a search box beside either shows all
    /// of its text. Guessing wrong costs a context of one word until the next app switch; not
    /// guessing costs one write.
    ///
    /// `firstWriteAt` is nil when no second write is owed. While Cotabby is off for the app the
    /// write stays owed instead of being spent, so a listed editor gets nothing there beyond the one
    /// write per activation it always got.
    static func shouldFollowUp(firstWriteAt: TimeInterval?, now: TimeInterval, isCotabbyOff: () -> Bool) -> Bool {
        guard let firstWriteAt, now - firstWriteAt >= followUpDelay else { return false }
        return !isCotabbyOff()
    }

    /// The fallbacks to try, in order, for an app that rejected `AXManualAccessibility`. Empty
    /// means the process is simply unsupported.
    ///
    /// - Chrome itself rejects `AXManualAccessibility` (an Electron addition). Its full
    ///   accessibility mode, the one that computes inline text boxes so character bounds and font
    ///   attributes exist, is switched on by the VoiceOver signal instead. The user's kill switch
    ///   turns this off, because some window managers misplace windows of apps that have it set.
    /// - Codex embeds Chromium in a native shell that also rejects it; the same switch exposes the
    ///   composed web tree there. That shell can report an error after applying the value, so only
    ///   a read-back says whether it took. Kept specific to Codex: setting the flag on arbitrary
    ///   apps is what affects window managers.
    static func fallbacksAfterManualAccessibilityUnsupported(
        isChromiumBrowser: Bool,
        isCodexDesktop: Bool,
        isEnhancedUserInterfaceDisabled: Bool
    ) -> [Fallback] {
        var fallbacks: [Fallback] = []
        if isChromiumBrowser, !isEnhancedUserInterfaceDisabled {
            fallbacks.append(.enhancedUserInterface)
        }
        if isCodexDesktop {
            fallbacks.append(.enhancedUserInterfaceConfirmedByReadBack)
        }
        return fallbacks
    }
}
