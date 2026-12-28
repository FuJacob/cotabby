import Foundation

/// Classifies applications by browser family from their bundle identifier.
///
/// Two distinct questions live here on purpose:
///
/// - `isBrowser` is the broad "is the user typing in a web browser" check used for prompt tone
///   hints. It includes Safari and Firefox.
/// - `needsWebAccessibilityPriming` is the narrow "does this app hide its web text behind the
///   Chromium/Electron lazy-accessibility model" check that gates the expensive AX recovery paths
///   (renderer priming, cursor hit-testing, deeper candidate walks). It deliberately excludes
///   Safari/Firefox: WebKit builds its accessibility tree without an assistive client flipping a
///   flag, and Gecko does not use the Chromium text-marker model, so priming/hit-testing buys
///   nothing there and would only widen the blast radius.
///
/// Neither decides alone which apps are woken. `ChromiumAccessibilityEnabler` also wakes apps that
/// `ElectronBundleDetector` recognizes from their bundle, and those get the wake-up and nothing else.
///
/// Matching is by case-insensitive bundle-identifier prefix to tolerate channel suffixes
/// (`com.google.Chrome.canary`, `com.google.Chrome.beta`, etc.).
nonisolated enum BrowserAppDetector {
    /// Every browser family, used for the broad "typing in a browser" tone hint.
    private static let browserBundlePrefixes: [String] = [
        "com.apple.safari",
        "com.apple.safaritechnologypreview",
        "com.google.chrome",
        "org.mozilla.firefox",
        "company.thebrowser.browser",  // Arc
        "com.brave.browser",
        "com.microsoft.edgemac"
    ]

    /// Chromium-family browsers whose web content uses the lazy web-AX tree and opaque text-marker
    /// selection model. Safari/Firefox are intentionally absent (see type doc).
    private static let chromiumBundlePrefixes: [String] = [
        "com.google.chrome",
        "company.thebrowser.browser",  // Arc
        "com.brave.browser",
        "com.microsoft.edgemac"
    ]

    /// Electron apps (Chromium under the hood) whose editors get every Chromium-specific behavior:
    /// the wake-up, the cursor hit test, the deeper element walk, Tab that keeps accepting in a
    /// one-line composer, and web-field trust without DOM attributes. Those change how Cotabby reads
    /// and types in an app, so an app earns them by name, after someone has looked at it.
    ///
    /// The list is no longer what decides whether an Electron app is woken. It was, on the view that
    /// most Electron apps are not text-editing surfaces and priming them wholesale risked unexpected
    /// behavior. In practice an app missing here showed no suggestions at all until somebody reported
    /// it (Slack, Notion, Element and Joplin among them, tracked in #626), while the risk sat in the
    /// other behaviors above, which one flag switched on together. Waking is now decided separately,
    /// from the app's bundle (`ElectronBundleDetector`), with password managers and the like left
    /// asleep (`ChromiumPrimingPolicy.mayWakeUnlistedApp`). This list is what remains when that is
    /// turned off (`cotabbyElectronDetectionDisabled`).
    ///
    /// Entries are lowercased and matched case-insensitively (see `isElectronEditor`). VS Code's real
    /// bundle id is the mixed-case `com.microsoft.VSCode`, so an exact match would silently miss it
    /// and leave the editor's entire Electron AX tree dormant: no focused field resolves for the
    /// editor, the Copilot chat, or the integrated terminal, so no suggestions appear anywhere in the
    /// app even though screenshot-based OCR keeps working.
    ///
    /// Obsidian (`md.obsidian`, issue #791) is the same failure in a different editor. Its
    /// CodeMirror 6 surface is a `contenteditable` with `role="textbox"`, which Chromium exposes as
    /// `AXTextArea` only once the web-AX tree is awake. A read-only probe of Obsidian 1.12.7
    /// (Electron 39) showed the application element advertising `AXManualAccessibility` (settable,
    /// value 0) while the focused window held a single bare `AXGroup`: the dormant renderer view.
    /// With the bundle absent here nothing ever flipped that switch, so the system-wide focus query
    /// returned nil and the tracker reported "No focused Accessibility element" on every tick.
    ///
    /// The Claude desktop app (`com.anthropic.claudefordesktop`, issue #861, reported alongside
    /// Obsidian) is the same failure in a chat composer. It is a stock Electron app (Electron 44 /
    /// Chromium 152 as of Claude 4.29), so its composer is a `contenteditable` that only resolves
    /// once `AXManualAccessibility` wakes the renderer; without an entry here the composer stayed
    /// dormant unless some other assistive client had already woken it.
    ///
    /// Signal Desktop (`org.whispersystems.signal-desktop`, 8.35 / Electron 45) is the same failure in
    /// a messenger: its composer is a `contenteditable` in a stock Electron renderer that stays
    /// dormant until primed.
    ///
    /// Cursor is intentionally absent: it ships under opaque ToDesktop bundle ids
    /// (`com.todesktop.<hash>`) that change between builds, so there is no stable id to allowlist
    /// here without a broad `com.todesktop.` prefix that would also prime unrelated ToDesktop apps.
    private static let electronEditorBundleIdentifiers: Set<String> = [
        "com.anthropic.claudefordesktop",  // Claude desktop (Electron chat composer) — #861
        "com.automattic.beeper.desktop",   // Beeper Desktop (Electron chat composer)
        "com.clickup.desktop-app",
        // The Chromium-based ChatGPT/Codex desktop build identifies as com.openai.codex.
        // Match its bundle identity, not its display name, so focus recovery can reach its composer.
        codexDesktopBundleIdentifier,
        "com.microsoft.vscode",          // Visual Studio Code
        "com.microsoft.vscodeinsiders",  // VS Code - Insiders
        "com.vscodium",                  // VSCodium (FOSS VS Code build)
        "md.obsidian",                   // Obsidian (Electron, CodeMirror 6 editor) — #791
        "org.whispersystems.signal-desktop"  // Signal Desktop (Electron chat composer)
    ]

    private static let codexDesktopBundleIdentifier = "com.openai.codex"

    /// Broad check: is the user typing inside any web browser? Used for prompt tone hints.
    static func isBrowser(bundleIdentifier: String?) -> Bool {
        hasMatchingPrefix(bundleIdentifier, in: browserBundlePrefixes)
    }

    /// Narrow check: is this a Chromium-family browser (web content via lazy web-AX + text markers)?
    static func isChromiumBrowser(bundleIdentifier: String?) -> Bool {
        hasMatchingPrefix(bundleIdentifier, in: chromiumBundlePrefixes)
    }

    /// Is this a named Electron editor we intentionally cover? Case-insensitive because macOS bundle
    /// ids are case-insensitive in practice and VS Code's is mixed-case (`com.microsoft.VSCode`); a
    /// case-sensitive exact match here was the reason VS Code resolved no focus and got no suggestions.
    static func isElectronEditor(bundleIdentifier: String?) -> Bool {
        guard let lowered = bundleIdentifier?.lowercased() else { return false }
        return electronEditorBundleIdentifiers.contains(lowered)
    }

    /// Is this the Chromium-based ChatGPT/Codex desktop build? It needs its own focus search and
    /// priming fallback because its native shell hides the web composer from the standard queries
    /// (see `FocusTracker` and `ChromiumAccessibilityEnabler`). Case-insensitive for the same reason
    /// as `isElectronEditor`.
    static func isCodexDesktop(bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.lowercased() == codexDesktopBundleIdentifier
    }

    /// Gate for the Chromium/Electron-specific AX recovery paths (renderer priming, cursor
    /// hit-testing, deeper candidate walk). True only for apps that actually hide web text behind
    /// the lazy web-AX model.
    static func needsWebAccessibilityPriming(bundleIdentifier: String?) -> Bool {
        isChromiumBrowser(bundleIdentifier: bundleIdentifier)
            || isElectronEditor(bundleIdentifier: bundleIdentifier)
    }

    private static func hasMatchingPrefix(_ bundleIdentifier: String?, in prefixes: [String]) -> Bool {
        guard let lower = bundleIdentifier?.lowercased() else { return false }
        return prefixes.contains { lower.hasPrefix($0) }
    }
}
