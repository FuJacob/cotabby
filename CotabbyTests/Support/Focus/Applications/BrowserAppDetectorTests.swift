import XCTest
@testable import Cotabby

/// Verifies `BrowserAppDetector`'s two distinct classifications: the broad `isBrowser` used for
/// prompt tone hints, and the narrow `needsWebAccessibilityPriming` that gates the Chromium/Electron
/// AX recovery paths. The split matters: Safari/Firefox are browsers but must NOT trigger priming
/// or hit-testing.
final class BrowserAppDetectorTests: XCTestCase {
    func testIsBrowserCoversAllFamiliesIncludingSafariAndFirefox() {
        XCTAssertTrue(BrowserAppDetector.isBrowser(bundleIdentifier: "com.google.Chrome"))
        XCTAssertTrue(BrowserAppDetector.isBrowser(bundleIdentifier: "com.apple.Safari"))
        XCTAssertTrue(BrowserAppDetector.isBrowser(bundleIdentifier: "org.mozilla.firefox"))
        XCTAssertTrue(BrowserAppDetector.isBrowser(bundleIdentifier: "com.brave.Browser"))
        XCTAssertTrue(BrowserAppDetector.isBrowser(bundleIdentifier: "company.thebrowser.Browser"))
        XCTAssertTrue(BrowserAppDetector.isBrowser(bundleIdentifier: "com.microsoft.edgemac"))
        XCTAssertTrue(BrowserAppDetector.isBrowser(bundleIdentifier: "com.apple.SafariTechnologyPreview"))
        XCTAssertFalse(BrowserAppDetector.isBrowser(bundleIdentifier: "com.apple.Terminal"))
        XCTAssertFalse(BrowserAppDetector.isBrowser(bundleIdentifier: nil))
    }

    func testMatchingIsCaseInsensitiveAndPrefixBased() {
        // Channel suffixes (canary/beta) and case variations still match the family prefix.
        XCTAssertTrue(BrowserAppDetector.isChromiumBrowser(bundleIdentifier: "com.google.Chrome.canary"))
        XCTAssertTrue(BrowserAppDetector.isChromiumBrowser(bundleIdentifier: "COM.GOOGLE.CHROME"))
    }

    func testChromiumExcludesSafariAndFirefox() {
        XCTAssertTrue(BrowserAppDetector.isChromiumBrowser(bundleIdentifier: "com.google.Chrome"))
        XCTAssertTrue(BrowserAppDetector.isChromiumBrowser(bundleIdentifier: "com.microsoft.edgemac"))
        XCTAssertTrue(BrowserAppDetector.isChromiumBrowser(bundleIdentifier: "com.brave.Browser"))
        XCTAssertFalse(BrowserAppDetector.isChromiumBrowser(bundleIdentifier: "com.apple.Safari"))
        XCTAssertFalse(BrowserAppDetector.isChromiumBrowser(bundleIdentifier: "org.mozilla.firefox"))
    }

    func testElectronEditorAllowlist() {
        XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.clickup.desktop-app"))
        // VS Code ships under the mixed-case `com.microsoft.VSCode`; matching must be case-insensitive
        // or its entire Electron AX tree stays dormant and no suggestions ever resolve.
        XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.microsoft.VSCode"))
        XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.microsoft.VSCodeInsiders"))
        XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.vscodium"))
        // Obsidian (#791): Electron 39 / CodeMirror 6. Its app element advertises
        // AXManualAccessibility, but nothing flips it unless the bundle is allowlisted here, so the
        // editor's web-AX tree stays dormant and no focused field ever resolves.
        XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: "md.obsidian"))
        XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: "MD.Obsidian"))
        // Claude desktop (#861): stock Electron, its composer stays dormant until primed.
        XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.anthropic.claudefordesktop"))
        XCTAssertFalse(BrowserAppDetector.isBrowser(bundleIdentifier: "com.anthropic.claudefordesktop"))
        // Signal Desktop: stock Electron, its composer stays dormant until primed.
        XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: "org.whispersystems.signal-desktop"))
        XCTAssertFalse(BrowserAppDetector.isBrowser(bundleIdentifier: "org.whispersystems.signal-desktop"))
        // Slack: stock Electron, its composer stays dormant until primed (#756, #776, #822).
        XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.tinyspeck.slackmacgap"))
        XCTAssertTrue(BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "com.tinyspeck.slackmacgap"))
        XCTAssertFalse(BrowserAppDetector.isBrowser(bundleIdentifier: "com.tinyspeck.slackmacgap"))
        // Electron, but not a text-editing surface we cover: must stay out of the priming allowlist.
        XCTAssertFalse(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.hnc.Discord"))
        XCTAssertFalse(BrowserAppDetector.isElectronEditor(bundleIdentifier: nil))
    }

    func testElectronEditorAllowlistIsExactNotPrefix() {
        // Unlike the browser families, helpers and sibling ids of an allowlisted editor must not be
        // primed wholesale.
        XCTAssertFalse(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.microsoft.VSCode.helper"))
        XCTAssertFalse(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.clickup"))
        // Claude's renderer processes ship as `com.anthropic.claudefordesktop.helper`; only the main
        // app process owns the AX tree that priming targets.
        XCTAssertFalse(BrowserAppDetector.isElectronEditor(bundleIdentifier: "com.anthropic.claudefordesktop.helper"))
    }

    func testChatGPTCodexUsesEditorRecoveryWithoutBrowserClassification() {
        // The installed app is named ChatGPT but uses the Codex bundle identity. Recovery must
        // follow that identity while unrelated OpenAI apps stay outside the explicit allowlist.
        for bundleIdentifier in ["com.openai.codex", "COM.OPENAI.CODEX"] {
            XCTAssertTrue(BrowserAppDetector.isElectronEditor(bundleIdentifier: bundleIdentifier))
            XCTAssertTrue(BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: bundleIdentifier))
            XCTAssertFalse(BrowserAppDetector.isBrowser(bundleIdentifier: bundleIdentifier))
        }
        XCTAssertFalse(BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "com.openai.other"))
        XCTAssertFalse(BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "com.openai.codex.helper"))
    }

    func testNeedsPrimingForChromiumAndElectronOnly() {
        XCTAssertTrue(
            BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "com.google.Chrome"))
        XCTAssertTrue(
            BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "com.clickup.desktop-app"))
        XCTAssertTrue(
            BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "com.microsoft.VSCode"))
        XCTAssertTrue(
            BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "md.obsidian"))
        XCTAssertTrue(
            BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "com.anthropic.claudefordesktop"))
        XCTAssertFalse(
            BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "com.apple.Safari"))
        XCTAssertFalse(
            BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: "org.mozilla.firefox"))
        XCTAssertFalse(
            BrowserAppDetector.needsWebAccessibilityPriming(bundleIdentifier: nil))
    }
}
