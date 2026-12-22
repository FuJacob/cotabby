import XCTest
@testable import Cotabby

final class ChromiumPrimingPolicyTests: XCTestCase {
    // MARK: - Whether to prime

    func test_aProcessNeverSeenIsPrimed() {
        for isFirstWriteOwed in [false, true] {
            for isElectronEditor in [false, true] {
                XCTAssertTrue(ChromiumPrimingPolicy.shouldPrime(
                    state: nil, isFirstWriteOwed: isFirstWriteOwed, isElectronEditor: isElectronEditor
                ))
            }
        }
    }

    /// A browser primed once stays primed: no write per poll, and none per app switch either.
    func test_aPrimedBrowserIsNotPrimedAgain() {
        XCTAssertFalse(ChromiumPrimingPolicy.shouldPrime(state: .primed, isFirstWriteOwed: false, isElectronEditor: false))
        XCTAssertFalse(ChromiumPrimingPolicy.shouldPrime(state: .primed, isFirstWriteOwed: true, isElectronEditor: false))
    }

    /// VS Code can accept the first write and stay dormant; re-asserting on activation wakes it.
    func test_aPrimedElectronEditorIsReassertedOnlyOnActivation() {
        XCTAssertTrue(ChromiumPrimingPolicy.shouldPrime(state: .primed, isFirstWriteOwed: true, isElectronEditor: true))
        XCTAssertFalse(ChromiumPrimingPolicy.shouldPrime(state: .primed, isFirstWriteOwed: false, isElectronEditor: true))
    }

    func test_anUnsupportedProcessIsNeverRetried() {
        for isFirstWriteOwed in [false, true] {
            for isElectronEditor in [false, true] {
                XCTAssertFalse(ChromiumPrimingPolicy.shouldPrime(
                    state: .unsupported, isFirstWriteOwed: isFirstWriteOwed, isElectronEditor: isElectronEditor
                ))
            }
        }
    }

    // MARK: - Waking an app nobody named

    private func mayWake(
        _ bundleIdentifier: String, detectionDisabled: Bool = false, electron: Bool = true, cotabbyOff: Bool = false
    ) -> Bool {
        ChromiumPrimingPolicy.mayWakeUnlistedApp(
            bundleIdentifier: bundleIdentifier,
            isDetectionDisabled: detectionDisabled,
            isElectron: { electron },
            isCotabbyOff: { cotabbyOff }
        )
    }

    func test_onlyAnElectronAppIsWoken() {
        XCTAssertTrue(mayWake("com.example.chat"))
        XCTAssertFalse(mayWake("com.example.native", electron: false))
    }

    /// Several password managers are Electron. Awake, their windows are readable to every assistive
    /// client on the Mac, so the whole typing-history list is held to as well as the wallets.
    func test_appsThatKeepSecretsStayAsleep() {
        for identifier in TypingHistoryDefaultExclusions.passwordManagerBundleIdentifiers {
            XCTAssertFalse(mayWake(identifier), identifier)
        }
        for identifier in [
            "com.keepersecurity.passwordmanager", "net.antelle.keeweb", "app.padloc", "com.ledger.live",
            "io.trezor.TrezorSuite", "io.atomicwallet", "com.electron.exodus", "so.onekey.wallet.desktop"
        ] {
            XCTAssertFalse(mayWake(identifier), identifier)
        }
    }

    func test_terminalsStayAsleep() {
        XCTAssertFalse(mayWake("co.zeit.hyper"), "Hyper is an Electron terminal, where Cotabby never completes")
    }

    func test_theKillSwitchAndCotabbyBeingOffKeepAppsAsleep() {
        XCTAssertFalse(mayWake("com.example.chat", detectionDisabled: true))
        XCTAssertFalse(mayWake("com.example.chat", cotabbyOff: true))
    }

    /// The Electron check may read the bundle from disk, so an app already ruled out never gets there.
    func test_anExcludedAppsBundleIsNeverInspected() {
        for (identifier, detectionDisabled) in [("com.bitwarden.desktop", false), ("com.example.chat", true)] {
            _ = ChromiumPrimingPolicy.mayWakeUnlistedApp(
                bundleIdentifier: identifier,
                isDetectionDisabled: detectionDisabled,
                isElectron: {
                    XCTFail("Inspected \(identifier)")
                    return true
                },
                isCotabbyOff: { false }
            )
        }
    }

    // MARK: - The follow-up write

    func test_theFollowUpWaitsOutElectronsTimer() {
        XCTAssertFalse(ChromiumPrimingPolicy.shouldFollowUp(firstWriteAt: nil, now: 100, isCotabbyOff: { false }))
        XCTAssertFalse(ChromiumPrimingPolicy.shouldFollowUp(firstWriteAt: 100, now: 102.5, isCotabbyOff: { false }))
        XCTAssertTrue(ChromiumPrimingPolicy.shouldFollowUp(firstWriteAt: 100, now: 103, isCotabbyOff: { false }))
    }

    func test_noFollowUpIsSentWhileCotabbyIsOff() {
        XCTAssertFalse(ChromiumPrimingPolicy.shouldFollowUp(firstWriteAt: 100, now: 200, isCotabbyOff: { true }))
    }

    // MARK: - Fallbacks

    private func fallbacks(
        chromium: Bool = false, codex: Bool = false, disabled: Bool = false
    ) -> [ChromiumPrimingPolicy.Fallback] {
        ChromiumPrimingPolicy.fallbacksAfterManualAccessibilityUnsupported(
            isChromiumBrowser: chromium, isCodexDesktop: codex, isEnhancedUserInterfaceDisabled: disabled
        )
    }

    func test_aChromiumBrowserFallsBackToEnhancedUserInterface() {
        XCTAssertEqual(fallbacks(chromium: true), [.enhancedUserInterface])
    }

    func test_theKillSwitchRemovesTheBrowserFallback() {
        XCTAssertEqual(fallbacks(chromium: true, disabled: true), [])
    }

    /// The kill switch is about window managers and browsers; Codex has no other way to be read.
    func test_codexFallsBackToAReadBackEvenWithTheKillSwitchOn() {
        XCTAssertEqual(fallbacks(codex: true), [.enhancedUserInterfaceConfirmedByReadBack])
        XCTAssertEqual(fallbacks(codex: true, disabled: true), [.enhancedUserInterfaceConfirmedByReadBack])
    }

    func test_anOrdinaryElectronAppHasNoFallback() {
        XCTAssertEqual(fallbacks(), [])
        XCTAssertEqual(fallbacks(disabled: true), [])
    }

    func test_theBrowserFallbackIsTriedBeforeTheReadBack() {
        XCTAssertEqual(fallbacks(chromium: true, codex: true), [.enhancedUserInterface, .enhancedUserInterfaceConfirmedByReadBack])
    }
}
