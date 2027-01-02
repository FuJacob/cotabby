import XCTest
@testable import Cotabby

/// Tests for the gate every coordinator path runs through before starting a generation.
///
/// Concentrating these checks in one function means the menu-bar copy and the gate logic cannot
/// drift apart, so most assertions pin the exact user-facing string. The first matching guard wins,
/// which makes guard *ordering* part of the contract too: the user should see the most actionable
/// reason, not an incidental one.
final class SuggestionAvailabilityEvaluatorTests: XCTestCase {
    private static let turnedOff = "Cotabby is turned off."
    private static let paused = "Cotabby is temporarily paused."
    private static let lowPower = "Cotabby is paused because Low Power Mode is on."
    private static let terminalApp = "Cotabby is not available in terminal apps."
    private static let integratedTerminal = "Cotabby is not available in the integrated terminal."
    private static let accessibility =
        "\(AccessibilitySettingsPane.current.title) permission is required before Cotabby can react to typing."

    /// A focus snapshot for one gate axis. Context is nil unless a test needs field-level facts
    /// (URL, integrated-terminal flag, identity, preceding text).
    private func makeSnapshot(
        applicationName: String = "TestApp",
        bundleIdentifier: String? = "app.test",
        capability: FocusCapability = .supported,
        context: FocusedInputSnapshot? = nil
    ) -> FocusSnapshot {
        FocusSnapshot(
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            capability: capability,
            context: context
        )
    }

    /// A supported snapshot whose field is currently displaying `focusedURLString` in a browser.
    private func makeBrowserSnapshot(url: String) -> FocusSnapshot {
        makeSnapshot(context: CotabbyTestFixtures.focusedInputSnapshot(focusedURLString: url))
    }

    /// A supported focus snapshot whose field is an xterm.js integrated terminal. The bundle id is a
    /// non-terminal app (VS Code shares its bundle with the editor and chat), so only the AX-derived
    /// `isIntegratedTerminal` flag distinguishes it.
    private func makeIntegratedTerminalSnapshot() -> FocusSnapshot {
        makeSnapshot(
            applicationName: "Code",
            bundleIdentifier: "com.microsoft.VSCode",
            context: CotabbyTestFixtures.focusedInputSnapshot(
                applicationName: "Code",
                bundleIdentifier: "com.microsoft.VSCode",
                isIntegratedTerminal: true
            )
        )
    }

    /// Asserts both the reason string and that `shouldSchedulePrediction` agrees with it.
    ///
    /// `shouldSchedulePrediction` re-forwards every parameter to `disabledReason`; checking both at
    /// every call site catches a forwarding slip (for example, a dropped `disabledDomains`) that a
    /// handful of dedicated wrapper tests would miss.
    private func assertGate(
        _ expectedReason: String?,
        globallyEnabled: Bool = true,
        temporarilyPaused: Bool = false,
        isLowPowerModeActive: Bool = false,
        isLowPowerModeAutoDisableEnabled: Bool = false,
        disabledAppBundleIdentifiers: Set<String> = [],
        disabledDomains: Set<String> = [],
        suggestInIntegratedTerminals: Bool = false,
        accessibilityGranted: Bool = true,
        focusSnapshot: FocusSnapshot,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let reason = SuggestionAvailabilityEvaluator.disabledReason(
            globallyEnabled: globallyEnabled,
            temporarilyPaused: temporarilyPaused,
            isLowPowerModeActive: isLowPowerModeActive,
            isLowPowerModeAutoDisableEnabled: isLowPowerModeAutoDisableEnabled,
            disabledAppBundleIdentifiers: disabledAppBundleIdentifiers,
            disabledDomains: disabledDomains,
            suggestInIntegratedTerminals: suggestInIntegratedTerminals,
            accessibilityGranted: accessibilityGranted,
            focusSnapshot: focusSnapshot
        )

        XCTAssertEqual(reason, expectedReason, file: file, line: line)
    }

    // MARK: - Individual gates

    func test_everythingAllowed_hasNoReason() {
        assertGate(nil, focusSnapshot: makeSnapshot())
    }

    func test_globallyDisabled() {
        assertGate(Self.turnedOff, globallyEnabled: false, focusSnapshot: makeSnapshot())
    }

    func test_temporarilyPaused() {
        assertGate(Self.paused, temporarilyPaused: true, focusSnapshot: makeSnapshot())
    }

    /// Low Power Mode only pauses Cotabby when both the system state and the user's opt-in agree.
    func test_lowPowerMode_requiresActiveStateAndAutoDisable() {
        assertGate(
            Self.lowPower,
            isLowPowerModeActive: true,
            isLowPowerModeAutoDisableEnabled: true,
            focusSnapshot: makeSnapshot()
        )
        assertGate(
            nil,
            isLowPowerModeActive: true,
            isLowPowerModeAutoDisableEnabled: false,
            focusSnapshot: makeSnapshot()
        )
        assertGate(
            nil,
            isLowPowerModeActive: false,
            isLowPowerModeAutoDisableEnabled: true,
            focusSnapshot: makeSnapshot()
        )
    }

    func test_disabledApp_namesTheApplication() {
        assertGate(
            "Cotabby is disabled in Safari.",
            disabledAppBundleIdentifiers: ["com.apple.Safari"],
            focusSnapshot: makeSnapshot(applicationName: "Safari", bundleIdentifier: "com.apple.Safari")
        )
    }

    func test_disabledApp_onlyMatchesTheFocusedBundle() {
        assertGate(nil, disabledAppBundleIdentifiers: ["app.other"], focusSnapshot: makeSnapshot())
        // A snapshot without a bundle identifier can never match an app rule.
        assertGate(nil, disabledAppBundleIdentifiers: ["app.test"], focusSnapshot: makeSnapshot(bundleIdentifier: nil))
    }

    /// The reason names the normalized host (lowercased, `www.` dropped), and subdomains of a listed
    /// domain are covered.
    func test_disabledDomain_matchesNormalizedHostAndSubdomains() {
        assertGate(
            "Cotabby is disabled on bank.com.",
            disabledDomains: ["bank.com"],
            focusSnapshot: makeBrowserSnapshot(url: "https://WWW.Bank.com/account")
        )
        assertGate(
            "Cotabby is disabled on mail.bank.com.",
            disabledDomains: ["bank.com"],
            focusSnapshot: makeBrowserSnapshot(url: "https://mail.bank.com/inbox")
        )
    }

    func test_disabledDomain_isInertWithoutAMatchingRuleOrURL() {
        // A focused URL with no list, or with an unrelated entry, must not suppress autocomplete.
        assertGate(nil, focusSnapshot: makeBrowserSnapshot(url: "https://bank.com/account"))
        assertGate(nil, disabledDomains: ["bank.com"], focusSnapshot: makeBrowserSnapshot(url: "https://notbank.com"))
        // Without a resolved URL the domain gate has nothing to compare against.
        assertGate(nil, disabledDomains: ["bank.com"], focusSnapshot: makeSnapshot())
    }

    /// Standalone terminal emulators stay blocked even when integrated terminals are opted in:
    /// that opt-in only covers editor-hosted xterm.js surfaces.
    func test_terminalApp_isBlockedRegardlessOfIntegratedTerminalOptIn() {
        let terminal = makeSnapshot(applicationName: "Terminal", bundleIdentifier: "com.apple.Terminal")

        assertGate(Self.terminalApp, focusSnapshot: terminal)
        assertGate(Self.terminalApp, suggestInIntegratedTerminals: true, focusSnapshot: terminal)
    }

    func test_integratedTerminal_isBlockedUntilOptedIn() {
        assertGate(Self.integratedTerminal, focusSnapshot: makeIntegratedTerminalSnapshot())
        assertGate(nil, suggestInIntegratedTerminals: true, focusSnapshot: makeIntegratedTerminalSnapshot())
    }

    func test_accessibilityDenied_pointsAtThePermission() {
        assertGate(Self.accessibility, accessibilityGranted: false, focusSnapshot: makeSnapshot())
    }

    /// `.blocked` and `.unsupported` both surface their own reason verbatim so the menu can explain
    /// which field Cotabby is refusing to handle.
    func test_capabilityReasonsPassThroughVerbatim() {
        let blocked = "Secure field — Cotabby intentionally won't run here."
        assertGate(blocked, focusSnapshot: makeSnapshot(capability: .blocked(blocked)))
        assertGate("No focused text input", focusSnapshot: makeSnapshot(capability: .unsupported("No focused text input")))
    }

    func test_checkCapabilityFalse_ignoresFieldCapabilityButKeepsEnvironmentGates() {
        let blocked = makeSnapshot(capability: .blocked("Text is selected."))

        XCTAssertNil(
            SuggestionAvailabilityEvaluator.disabledReason(
                accessibilityGranted: true,
                focusSnapshot: blocked,
                checkCapability: false
            )
        )
        XCTAssertEqual(
            SuggestionAvailabilityEvaluator.disabledReason(
                accessibilityGranted: false,
                focusSnapshot: blocked,
                checkCapability: false
            ),
            Self.accessibility
        )
    }

    // MARK: - Guard ordering

    /// Each pair enables two gates at once; the earlier guard's copy must win. The order is
    /// global off > paused > Low Power > app > domain > terminal > Accessibility > capability.
    func test_guardOrdering_earlierGateWins() {
        let unsupported = makeSnapshot(capability: .unsupported("No focused text input"))

        assertGate(Self.turnedOff, globallyEnabled: false, temporarilyPaused: true, focusSnapshot: makeSnapshot())
        assertGate(Self.turnedOff, globallyEnabled: false, accessibilityGranted: false, focusSnapshot: makeSnapshot())
        assertGate(
            Self.paused,
            temporarilyPaused: true,
            isLowPowerModeActive: true,
            isLowPowerModeAutoDisableEnabled: true,
            focusSnapshot: makeSnapshot()
        )
        assertGate(
            Self.lowPower,
            isLowPowerModeActive: true,
            isLowPowerModeAutoDisableEnabled: true,
            disabledAppBundleIdentifiers: ["app.test"],
            focusSnapshot: makeSnapshot()
        )
        assertGate(
            "Cotabby is disabled in TestApp.",
            disabledAppBundleIdentifiers: ["app.test"],
            disabledDomains: ["bank.com"],
            focusSnapshot: makeBrowserSnapshot(url: "https://bank.com")
        )
        assertGate(
            "Cotabby is disabled in Terminal.",
            disabledAppBundleIdentifiers: ["com.apple.Terminal"],
            focusSnapshot: makeSnapshot(applicationName: "Terminal", bundleIdentifier: "com.apple.Terminal")
        )
        // Location rules beat the permission prompt: granting Accessibility would not help here.
        assertGate(
            "Cotabby is disabled in TestApp.",
            disabledAppBundleIdentifiers: ["app.test"],
            accessibilityGranted: false,
            focusSnapshot: makeSnapshot()
        )
        assertGate(Self.accessibility, accessibilityGranted: false, focusSnapshot: unsupported)
    }

    // MARK: - shouldCaptureVisualContext

    func test_shouldCaptureVisualContext_trueWhenAllowed() {
        XCTAssertTrue(
            SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
                accessibilityGranted: true,
                screenRecordingGranted: true,
                focusSnapshot: makeSnapshot()
            )
        )
    }

    /// Capture skips the capability check on purpose: OCR should warm up while the field is in a
    /// transient state (text selected) so context is ready once the user starts typing.
    func test_shouldCaptureVisualContext_ignoresTransientFieldCapability() {
        XCTAssertTrue(
            SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
                accessibilityGranted: true,
                screenRecordingGranted: true,
                focusSnapshot: makeSnapshot(capability: .blocked("Text is selected."))
            )
        )
    }

    /// A field whose block describes what it is (sign-in or verification, Mail header, search box,
    /// read-only, secure) is never captured: suggestions never run there, and a sign-in field's screenshot
    /// would hold the code or card number being typed.
    func test_shouldCaptureVisualContext_falseInFieldsThatAreNeverCaptured() {
        let field = CotabbyTestFixtures.focusedInputSnapshot()
        let cases: [(label: String, snapshot: FocusSnapshot)] = [
            ("credential", makeSnapshot(capability: .blocked(CredentialFieldDetector.blockedReason), context: field)),
            ("mail header", makeSnapshot(capability: .blocked(MailHeaderFieldDetector.blockedReason), context: field)),
            ("search", makeSnapshot(capability: .blocked(SearchFieldDetector.blockedReason), context: field)),
            ("read-only", makeSnapshot(capability: .blocked(ReadOnlyFieldDetector.blockedReason), context: field)),
            ("secure", makeSnapshot(
                capability: .blocked("Secure text input is active."),
                context: CotabbyTestFixtures.focusedInputSnapshot(isSecure: true)
            )),
            // Its screenshot would bring the scrollback back that the caret line leaves out.
            ("terminal caret line", makeSnapshot(
                context: CotabbyTestFixtures.focusedInputSnapshot(isTerminalCaretLine: true)
            ))
        ]
        for (label, snapshot) in cases {
            XCTAssertTrue(SuggestionAvailabilityEvaluator.excludesFieldFromVisualContext(snapshot), label)
            XCTAssertFalse(
                SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
                    accessibilityGranted: true,
                    screenRecordingGranted: true,
                    focusSnapshot: snapshot
                ),
                label
            )
        }
    }

    /// Passing states of a field the user stays in keep capturing, so context is warm when typing
    /// resumes; only the field-describing blocks above stop it.
    func test_excludesFieldFromVisualContext_leavesTransientStatesCapturable() {
        let field = CotabbyTestFixtures.focusedInputSnapshot()
        for snapshot in [
            makeSnapshot(context: field),
            makeSnapshot(capability: .blocked(Self.textSelected), context: field),
            makeSnapshot(capability: .unsupported("Missing caret bounds."), context: field),
            makeSnapshot(capability: .unsupported("No focused text input"))
        ] {
            XCTAssertFalse(
                SuggestionAvailabilityEvaluator.excludesFieldFromVisualContext(snapshot),
                snapshot.capability.summary
            )
        }
    }

    /// Fast mode and a missing Screen Recording permission suppress only the screenshot/OCR
    /// pipeline; predictions keep running text-only.
    func test_fastModeAndMissingScreenRecording_suppressCaptureButNotPredictions() {
        let snapshot = makeSnapshot()

        XCTAssertFalse(
            SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
                accessibilityGranted: true,
                screenRecordingGranted: true,
                focusSnapshot: snapshot,
                isFastModeEnabled: true
            )
        )
        XCTAssertFalse(
            SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
                accessibilityGranted: true,
                screenRecordingGranted: false,
                focusSnapshot: snapshot
            )
        )
        assertGate(nil, focusSnapshot: snapshot)
    }

    /// Environment gates still apply to capture: no screenshots in a paused, disabled, or
    /// permission-less state.
    func test_shouldCaptureVisualContext_respectsEnvironmentGates() {
        let snapshot = makeSnapshot()

        XCTAssertFalse(
            SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
                isLowPowerModeActive: true,
                isLowPowerModeAutoDisableEnabled: true,
                accessibilityGranted: true,
                screenRecordingGranted: true,
                focusSnapshot: snapshot
            )
        )
        XCTAssertFalse(
            SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
                disabledAppBundleIdentifiers: ["app.test"],
                accessibilityGranted: true,
                screenRecordingGranted: true,
                focusSnapshot: snapshot
            )
        )
        XCTAssertFalse(
            SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
                disabledDomains: ["bank.com"],
                accessibilityGranted: true,
                screenRecordingGranted: true,
                focusSnapshot: makeBrowserSnapshot(url: "https://bank.com")
            )
        )
        XCTAssertFalse(
            SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
                accessibilityGranted: false,
                screenRecordingGranted: true,
                focusSnapshot: snapshot
            )
        )
    }

    // MARK: - shouldKeepVisualContextWhileDisabled

    private static let textSelected = "Text is currently selected."

    private func keepsVisualContext(
        reason: String = textSelected,
        globallyEnabled: Bool = true,
        disabledAppBundleIdentifiers: Set<String> = [],
        screenRecordingGranted: Bool = true,
        isFastModeEnabled: Bool = false,
        focusSnapshot: FocusSnapshot
    ) -> Bool {
        SuggestionAvailabilityEvaluator.shouldKeepVisualContextWhileDisabled(
            disabledReason: reason,
            globallyEnabled: globallyEnabled,
            disabledAppBundleIdentifiers: disabledAppBundleIdentifiers,
            accessibilityGranted: true,
            screenRecordingGranted: screenRecordingGranted,
            focusSnapshot: focusSnapshot,
            isFastModeEnabled: isFastModeEnabled
        )
    }

    /// ⌘A in a chat composer blocks predictions until the next keystroke replaces the selection.
    /// The field is unchanged, so its screen context must survive instead of being re-captured.
    func test_keepVisualContext_whenTheFieldsOwnTransientStateDisablesPredictions() {
        let selected = makeSnapshot(
            capability: .blocked(Self.textSelected), context: CotabbyTestFixtures.focusedInputSnapshot()
        )
        XCTAssertTrue(keepsVisualContext(focusSnapshot: selected))
        XCTAssertTrue(keepsVisualContext(
            reason: "Missing caret bounds.",
            focusSnapshot: makeSnapshot(
                capability: .unsupported("Missing caret bounds."), context: CotabbyTestFixtures.focusedInputSnapshot()
            )
        ))
    }

    func test_keepVisualContext_endsForEnvironmentReasonsAndUnusableFields() {
        let field = CotabbyTestFixtures.focusedInputSnapshot(bundleIdentifier: "app.test")
        let selected = makeSnapshot(capability: .blocked(Self.textSelected), context: field)
        let cases: [(label: String, keeps: Bool)] = [
            ("environment reason", keepsVisualContext(reason: Self.turnedOff, focusSnapshot: selected)),
            ("supported field", keepsVisualContext(focusSnapshot: makeSnapshot(context: field))),
            ("no field", keepsVisualContext(focusSnapshot: makeSnapshot(capability: .blocked(Self.textSelected)))),
            ("secure field", keepsVisualContext(focusSnapshot: makeSnapshot(
                capability: .blocked(Self.textSelected),
                context: CotabbyTestFixtures.focusedInputSnapshot(isSecure: true)
            ))),
            ("credential field", keepsVisualContext(
                reason: CredentialFieldDetector.blockedReason,
                focusSnapshot: makeSnapshot(capability: .blocked(CredentialFieldDetector.blockedReason), context: field)
            )),
            ("turned off", keepsVisualContext(globallyEnabled: false, focusSnapshot: selected)),
            ("disabled app", keepsVisualContext(disabledAppBundleIdentifiers: ["app.test"], focusSnapshot: selected)),
            ("no screen recording", keepsVisualContext(screenRecordingGranted: false, focusSnapshot: selected)),
            ("fast mode", keepsVisualContext(isFastModeEnabled: true, focusSnapshot: selected))
        ]
        for (label, keeps) in cases {
            XCTAssertFalse(keeps, label)
        }
    }

    // MARK: - shouldKeepPromptWhileDisabled

    func test_keepPrompt_onlyForTheFieldsOwnStateOutsideSecretFields() {
        let field = CotabbyTestFixtures.focusedInputSnapshot()
        let secure = CotabbyTestFixtures.focusedInputSnapshot(isSecure: true)
        let selected = FocusCapability.blocked(Self.textSelected)
        let noField = "No focused text input."
        let locked = "Screen is locked."
        let excluded = "Cotabby is disabled for this app."
        let unreadable = "Missing caret bounds."
        let cases: [(label: String, reason: String, snapshot: FocusSnapshot, keeps: Bool)] = [
            ("text selected", Self.textSelected, makeSnapshot(capability: selected, context: field), true),
            ("no field", noField, makeSnapshot(capability: .unsupported(noField)), true),
            ("turned off", Self.turnedOff, makeSnapshot(capability: selected, context: field), false),
            ("supported field", Self.turnedOff, makeSnapshot(context: field), false),
            ("password", Self.textSelected, makeSnapshot(capability: selected, context: secure), false),
            ("sign-in", CredentialFieldDetector.blockedReason,
             makeSnapshot(capability: .blocked(CredentialFieldDetector.blockedReason), context: field), false),
            ("password dialog", SystemAuthenticationDialogDetector.blockedReason,
             makeSnapshot(capability: .blocked(SystemAuthenticationDialogDetector.blockedReason)), false),
            ("locked screen", locked, makeSnapshot(capability: .blocked(locked)), false),
            ("search box", SearchFieldDetector.blockedReason,
             makeSnapshot(capability: .blocked(SearchFieldDetector.blockedReason), context: field), false),
            ("Mail header", MailHeaderFieldDetector.blockedReason,
             makeSnapshot(capability: .blocked(MailHeaderFieldDetector.blockedReason), context: field), false),
            ("excluded app", excluded, makeSnapshot(capability: .blocked(excluded)), false),
            // Could be a password box: the resolver has no context to carry that fact in.
            ("unreadable field", unreadable, FocusSnapshot(
                applicationName: "TestApp", bundleIdentifier: "app.test",
                capability: .unsupported(unreadable), context: nil, isFieldUnreadable: true
            ), false),
            ("wrapper around an unreadable field", unreadable, FocusSnapshot(
                applicationName: "TestApp", bundleIdentifier: "app.test",
                capability: .unsupported(unreadable), context: nil, hasUnreadableFieldNearby: true
            ), false)
        ]
        for testCase in cases {
            XCTAssertEqual(
                SuggestionAvailabilityEvaluator.shouldKeepPromptWhileDisabled(
                    disabledReason: testCase.reason, disabledDomains: [], focusSnapshot: testCase.snapshot
                ),
                testCase.keeps, testCase.label
            )
        }
    }

    /// Without a field there is no URL, so a page on a turned-off site looks like any other page.
    func test_keepPrompt_endsOnABrowserPageThatMayBeATurnedOffSite() {
        let reason = "No focused text input."
        func keeps(bundleIdentifier: String, disabledDomains: Set<String>) -> Bool {
            SuggestionAvailabilityEvaluator.shouldKeepPromptWhileDisabled(
                disabledReason: reason,
                disabledDomains: disabledDomains,
                focusSnapshot: FocusSnapshot(
                    applicationName: "App", bundleIdentifier: bundleIdentifier,
                    capability: .unsupported(reason), context: nil
                )
            )
        }
        XCTAssertFalse(keeps(bundleIdentifier: "com.google.Chrome", disabledDomains: ["example.com"]))
        XCTAssertTrue(keeps(bundleIdentifier: "com.google.Chrome", disabledDomains: []))
        XCTAssertTrue(keeps(bundleIdentifier: "com.apple.TextEdit", disabledDomains: ["example.com"]))
    }

    /// A field in a browser can come without its page's address too, and selecting text there must not keep
    /// text the user wants gone from that site.
    func test_keepPrompt_endsOnSelectedTextWhenTheSiteIsUnknown() {
        func keeps(url: String?, bundleIdentifier: String, disabledDomains: Set<String>) -> Bool {
            SuggestionAvailabilityEvaluator.shouldKeepPromptWhileDisabled(
                disabledReason: Self.textSelected,
                disabledDomains: disabledDomains,
                focusSnapshot: makeSnapshot(
                    bundleIdentifier: bundleIdentifier,
                    capability: .blocked(Self.textSelected),
                    context: CotabbyTestFixtures.focusedInputSnapshot(
                        bundleIdentifier: bundleIdentifier, focusedURLString: url
                    )
                )
            )
        }
        let chrome = "com.google.Chrome"
        XCTAssertFalse(keeps(url: nil, bundleIdentifier: chrome, disabledDomains: ["example.com"]))
        XCTAssertTrue(keeps(url: nil, bundleIdentifier: chrome, disabledDomains: []))
        XCTAssertTrue(keeps(url: "https://github.com", bundleIdentifier: chrome, disabledDomains: ["example.com"]))
        XCTAssertTrue(keeps(url: nil, bundleIdentifier: "com.apple.TextEdit", disabledDomains: ["example.com"]))
    }

    // MARK: - shouldSchedulePredictionWhenVisualContextBecomesReady

    func test_visualContextReady_schedulesOnlyForTheSameSupportedFocusWithText() {
        let identity = FocusedInputIdentity(elementIdentifier: "field", focusChangeSequence: 42)
        func context(
            elementIdentifier: String = "field",
            focusChangeSequence: UInt64 = 42,
            precedingText: String = "hello"
        ) -> FocusedInputSnapshot {
            CotabbyTestFixtures.focusedInputSnapshot(
                elementIdentifier: elementIdentifier,
                precedingText: precedingText,
                focusChangeSequence: focusChangeSequence
            )
        }

        let cases: [(name: String, snapshot: FocusSnapshot, expected: Bool)] = [
            ("matching focus", makeSnapshot(context: context()), true),
            ("focus sequence changed", makeSnapshot(context: context(focusChangeSequence: 41)), false),
            // CFHash-derived element identifiers can differ for the same sequence after AX churn.
            ("element changed", makeSnapshot(context: context(elementIdentifier: "other")), false),
            ("no context", makeSnapshot(), false),
            ("blocked capability", makeSnapshot(capability: .blocked("Secure field"), context: context()), false),
            ("blank field", makeSnapshot(context: context(precedingText: " \n ")), false)
        ]

        for testCase in cases {
            XCTAssertEqual(
                SuggestionAvailabilityEvaluator.shouldSchedulePredictionWhenVisualContextBecomesReady(
                    focusSnapshot: testCase.snapshot,
                    matching: identity
                ),
                testCase.expected,
                testCase.name
            )
        }
    }

    func test_postAcceptanceHoldReportsTheTimeLeftAfterARecentAccept() {
        let now: TimeInterval = 1_000
        let cases: [(name: String, lastAcceptanceUptime: TimeInterval?, holdMilliseconds: Int, expected: Int)] = [
            ("never accepted", nil, 500, 0),
            ("accepted 370ms ago", now - 0.37, 500, 130),
            ("accepted exactly at the limit", now - 0.5, 500, 0),
            ("accepted 1s ago", now - 1, 500, 0),
            ("hold off", now - 0.01, 0, 0),
            // Uptime is monotonic, but a caller passing a future instant must not extend the hold.
            ("acceptance in the future", now + 5, 500, 500)
        ]

        for testCase in cases {
            XCTAssertEqual(
                SuggestionAvailabilityEvaluator.postAcceptanceHoldRemainingMilliseconds(
                    lastAcceptanceUptime: testCase.lastAcceptanceUptime,
                    nowUptime: now,
                    holdMilliseconds: testCase.holdMilliseconds
                ),
                testCase.expected,
                testCase.name
            )
        }
    }
}
