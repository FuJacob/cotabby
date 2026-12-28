import XCTest
@testable import Cotabby

/// Exercises the field-scoped state machine with no real screenshot or TCC permission access.
@MainActor
final class VisualContextCoordinatorTests: XCTestCase {
    func test_refreshUsesLatestFieldTextAndOnlyNotifiesWhenExcerptChanges() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        var live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "First draft")
        coordinator.refreshContextProvider = { live }
        var notifications = 0
        coordinator.onInjectedContextReady = { _ in notifications += 1 }
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        defer { coordinator.cancel() }
        try await waitUntil { generator.contexts.count >= 1 && coordinator.status == .ready }
        live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Updated draft")
        try await waitUntil { generator.contexts.count >= 2 }
        XCTAssertEqual(generator.contexts.last?.precedingText, "Updated draft")
        XCTAssertEqual(notifications, 1, "Identical screen text must not restart predictions every refresh")
        generator.text = "A new message arrived"
        try await waitUntil { notifications == 2 }
        XCTAssertEqual(coordinator.latestExcerpt, generator.text)
    }

    func test_screenChangeExplainedByTheFieldsOwnEditIsNotReportedAsNavigation() async throws {
        // Accepting words puts them on screen. A refresh that sees both new field text and new screen
        // text must not look like navigation, or it retires the suggestion the user is accepting.
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        var live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please review")
        coordinator.refreshContextProvider = { live }
        var notifications = 0
        coordinator.onInjectedContextReady = { _ in notifications += 1 }
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        defer { coordinator.cancel() }
        try await waitUntil { notifications == 1 }

        live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please review the attached")
        generator.text = "Please review the attached"
        try await waitUntil { coordinator.latestExcerpt == "Please review the attached" }
        XCTAssertEqual(notifications, 1, "The user's own accepted words changed the screen")

        // An edit does not explain the rest of the screen: the same draft carried into another
        // conversation shows that conversation's lines, and that is still navigation.
        live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please review the attached file")
        generator.text = "Please review the attached file\nA new message arrived"
        try await waitUntil { notifications == 2 }
    }

    func test_acceptLandingMidCaptureIsStillTheFieldsOwnEdit() async throws {
        // The refresh reads the field, then an accept lands before the screenshot. The pixels show
        // words the pre-capture text lacks; the text read after OCR must still claim them.
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        var live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please review")
        coordinator.refreshContextProvider = { live }
        var notifications = 0
        coordinator.onInjectedContextReady = { _ in notifications += 1 }
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        defer { coordinator.cancel(); generator.pending?.resume(); generator.pending = nil }
        try await waitUntil { notifications == 1 }

        generator.suspendNext = true
        try await waitUntil { generator.pending != nil }
        XCTAssertEqual(generator.contexts.last?.precedingText, "Please review")
        live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please review the attached")
        generator.text = "Project agenda and deadline\nPlease review the attached"
        generator.pending?.resume()
        generator.pending = nil
        try await waitUntil { coordinator.latestExcerpt == generator.text }
        XCTAssertEqual(notifications, 1, "Words accepted during the capture are the user's own edit")
    }

    func test_ocrJitterKeepsTheCurrentExcerptByteIdenticalWithoutNotifying() async throws {
        let generator = StubVisualContextGenerator()
        let original = "Investigate screen context sessi\nThe newest message asks about the deadline"
        generator.text = original
        let coordinator = makeCoordinator(generator)
        let live = CotabbyTestFixtures.focusedInputSnapshot()
        coordinator.refreshContextProvider = { live }
        var notifications = 0
        coordinator.onInjectedContextReady = { _ in notifications += 1 }
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        defer { coordinator.cancel() }
        try await waitUntil { coordinator.status == .ready }

        // The same screen read again with a truncated title flickering: the prompt keeps the
        // exact text it already had, so neither the suggestion nor the KV prefix is reset.
        generator.text = "Investigate screen context sessic\nThe newest message asks about the deadline"
        let reads = generator.completedCount
        try await waitUntil { generator.completedCount >= reads + 2 }
        XCTAssertEqual(coordinator.latestExcerpt, original)
        XCTAssertEqual(coordinator.excerpt(for: FocusedInputContext(snapshot: live, generation: 1)), original)
        XCTAssertEqual(notifications, 1)

        generator.text = original + "\nCan you send the final numbers by Friday"
        try await waitUntil { notifications == 2 }
        XCTAssertEqual(coordinator.latestExcerpt, generator.text)
    }

    func test_permissionRevocationStopsRefreshAndClearsExcerpt() async throws {
        let generator = StubVisualContextGenerator()
        var allowed = true
        let coordinator = makeCoordinator(generator, permission: { allowed })
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        coordinator.refreshContextProvider = { snapshot }
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        defer { coordinator.cancel() }
        try await waitUntil { coordinator.status == .ready }
        allowed = false
        try await waitUntil { coordinator.status == .idle }
        XCTAssertNil(coordinator.latestExcerpt)
        XCTAssertEqual(generator.contexts.count, 1)
    }

    func test_newFieldCannotInheritPreviousFieldExcerpt() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        var live = CotabbyTestFixtures.focusedInputSnapshot()
        coordinator.refreshContextProvider = { live }
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        defer { coordinator.cancel() }
        try await waitUntil { coordinator.status == .ready }
        live = CotabbyTestFixtures.focusedInputSnapshot(elementIdentifier: "other", focusChangeSequence: 2)
        try await waitUntil { coordinator.status == .idle }
        XCTAssertNil(coordinator.latestExcerpt)
        XCTAssertEqual(generator.contexts.count, 1)
    }

    func test_keepsReadyExcerptWhileRefreshIsSuspendedAndRejectsLateResultAfterCancel() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        coordinator.refreshContextProvider = { snapshot }
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        try await waitUntil { coordinator.status == .ready }
        generator.suspendNext = true
        try await waitUntil { generator.pending != nil }
        XCTAssertEqual(coordinator.status, .ready)
        XCTAssertEqual(coordinator.latestExcerpt, "Project agenda and deadline")
        coordinator.cancel()
        let completedBeforeResume = generator.completedCount
        generator.pending?.resume()
        generator.pending = nil
        // The stub counts completion in the same main-actor job that hands the result back, so
        // once it is observed the coordinator has already had its chance to (wrongly) apply it.
        try await waitUntil { generator.completedCount == completedBeforeResume + 1 }
        XCTAssertEqual(coordinator.status, .idle)
        XCTAssertNil(coordinator.latestExcerpt)
    }

    func test_endpointRefreshKeepsOriginalCropAndLimits() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        coordinator.refreshContextProvider = { snapshot }
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .default)
        defer { coordinator.cancel() }
        try await waitUntil { coordinator.status == .ready }
        try await waitUntil { generator.contexts.count >= 2 }
        XCTAssertTrue(generator.configurations.allSatisfy { $0 == .default })
    }

    func test_sessionStartedWithUnreadableTitleServesExcerptOnceACaptureReadsIt() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        // The first poll timed out on the title; the same field's later polls read it.
        let unreadable = CotabbyTestFixtures.focusedInputSnapshot(windowTitle: nil)
        let readable = CotabbyTestFixtures.focusedInputSnapshot(windowTitle: "Team chat")
        var live = unreadable
        coordinator.refreshContextProvider = { live }
        coordinator.startSessionIfNeeded(for: unreadable, configuration: .local)
        defer { coordinator.cancel() }
        try await waitUntil { coordinator.status == .ready }
        let readableContext = FocusedInputContext(snapshot: readable, generation: 1)
        XCTAssertNil(
            coordinator.excerpt(for: readableContext),
            "An excerpt captured while the title was unknown must not reach a request that knows it"
        )

        live = readable
        let capturesBefore = generator.contexts.count
        try await waitUntil { generator.contexts.count > capturesBefore && coordinator.excerpt(for: readableContext) != nil }
        XCTAssertEqual(coordinator.excerpt(for: readableContext), generator.text)
    }

    func test_reusedComposerClearsPublishedExcerptDuringNavigationSettleDelay() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        var live = CotabbyTestFixtures.focusedInputSnapshot(windowTitle: "First chat")
        coordinator.refreshContextProvider = { live }
        var published: String?
        coordinator.onStateChange = { _, excerpt in published = excerpt }
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        defer { coordinator.cancel() }
        try await waitUntil { coordinator.status == .ready }
        XCTAssertNotNil(published)

        // Even an unchanged AX handle, sequence, text and frame cannot hide a new conversation.
        live = CotabbyTestFixtures.focusedInputSnapshot(windowTitle: "Second chat")
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        XCTAssertNil(published)
        XCTAssertNil(coordinator.latestExcerpt)
        XCTAssertNil(coordinator.excerpt(for: FocusedInputContext(snapshot: live, generation: 1)))
        generator.text = "Current conversation"
        try await waitUntil { coordinator.latestExcerpt == "Current conversation" }
    }

    func test_expiredExcerptIsUnusableWhileRefreshIsSuspended() async throws {
        let generator = StubVisualContextGenerator()
        var uptime: TimeInterval = 10
        let coordinator = VisualContextCoordinator(
            screenshotContextGenerator: generator, screenRecordingPermissionProvider: { true },
            refreshIntervalNanoseconds: 30_000_000, now: { uptime }
        )
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        coordinator.refreshContextProvider = { snapshot }
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        defer { coordinator.cancel(); generator.pending?.resume(); generator.pending = nil }
        try await waitUntil { coordinator.status == .ready }
        generator.suspendNext = true
        try await waitUntil { generator.pending != nil }
        uptime += 6
        XCTAssertNil(coordinator.excerpt(for: FocusedInputContext(snapshot: snapshot, generation: 1)))
        XCTAssertNil(coordinator.latestExcerpt)
        // The completed OCR is also old: completion time cannot reset the age of captured pixels.
        generator.pending?.resume()
        generator.pending = nil
        try await waitUntil {
            coordinator.status == .unavailable("Screen context expired before recognition completed.")
        }
        XCTAssertNil(coordinator.latestExcerpt)
    }

    func test_timerExpiresExcerptWithoutAnotherRequest() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = VisualContextCoordinator(
            screenshotContextGenerator: generator, screenRecordingPermissionProvider: { true },
            excerptLifetimeNanoseconds: 80_000_000
        )
        coordinator.startSessionIfNeeded(for: CotabbyTestFixtures.focusedInputSnapshot(), configuration: .default)
        defer { coordinator.cancel() }
        try await waitUntil { coordinator.status == .ready }
        try await waitUntil { coordinator.latestExcerpt == nil }
        XCTAssertEqual(coordinator.status, .unavailable("Screen context expired; waiting for a fresh capture."))
    }

    func test_lateOCRFromPreviousChatCannotPublishIntoReplacementSession() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        var live = CotabbyTestFixtures.focusedInputSnapshot()
        coordinator.refreshContextProvider = { live }
        generator.suspendNext = true
        coordinator.startSessionIfNeeded(for: live, configuration: .default)
        defer { coordinator.cancel(); generator.pending?.resume(); generator.pending = nil }
        try await waitUntil { generator.pending != nil }
        live = CotabbyTestFixtures.focusedInputSnapshot(focusChangeSequence: 2)
        coordinator.startSessionIfNeeded(for: live, configuration: .default)
        generator.pending?.resume()
        generator.pending = nil
        try await waitUntil { generator.completedCount >= 1 }
        XCTAssertNil(coordinator.latestExcerpt)
        generator.text = "New chat facts"
        try await waitUntil { coordinator.latestExcerpt == "New chat facts" }
    }

    func test_secureFieldNeverStartsCapture() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        coordinator.startSessionIfNeeded(for: CotabbyTestFixtures.focusedInputSnapshot(isSecure: true), configuration: .local)
        // A negative result can only be observed by outlasting the 250 ms session-start settle delay.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(generator.contexts.isEmpty)
        XCTAssertEqual(coordinator.status, .idle)
    }

    func test_repeatedStartsForTheSameFieldCoalesceIntoOneCapture() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        defer { coordinator.cancel() }

        // Pending duplicate: ignored while the settle delay is still running.
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        try await waitUntil { coordinator.status == .ready }

        // Active duplicate: ignored synchronously, so the ready excerpt is not torn down.
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        XCTAssertEqual(coordinator.status, .ready)
        XCTAssertEqual(coordinator.latestExcerpt, "Project agenda and deadline")
        // Without a refresh provider there is no periodic recapture, so one start means one capture.
        XCTAssertEqual(generator.contexts.count, 1)
    }

    /// The Claude desktop composer drops its placeholder a keystroke or two into typing. The same
    /// field and focus session must keep its ready excerpt instead of re-capturing and re-running
    /// OCR, which also changed the prompt head and forced a full llama re-prefill.
    func test_placeholderHiddenByTypingKeepsTheReadySession() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        let empty = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "", fieldPlaceholder: "Type / for commands.")
        let typed = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "df", fieldPlaceholder: nil)
        defer { coordinator.cancel() }
        coordinator.startSessionIfNeeded(for: empty, configuration: .local)
        try await waitUntil { coordinator.status == .ready }

        coordinator.startSessionIfNeeded(for: typed, configuration: .local)
        XCTAssertEqual(coordinator.status, .ready)
        XCTAssertEqual(
            coordinator.excerpt(for: FocusedInputContext(snapshot: typed, generation: 2)), "Project agenda and deadline"
        )
        // Outlast the 250 ms settle delay: a restart would have captured a second time by now.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(generator.contexts.count, 1)
    }

    func test_churningFocusOnlyCapturesTheSettledField() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        defer { coordinator.cancel() }

        coordinator.startSessionIfNeeded(for: CotabbyTestFixtures.focusedInputSnapshot(focusChangeSequence: 1), configuration: .local)
        coordinator.startSessionIfNeeded(for: CotabbyTestFixtures.focusedInputSnapshot(focusChangeSequence: 2), configuration: .local)
        try await waitUntil { coordinator.status == .ready }

        XCTAssertEqual(generator.contexts.map(\.focusChangeSequence), [2])
    }

    func test_missingPermissionParksSessionUntilPermissionIsGranted() async throws {
        let generator = StubVisualContextGenerator()
        var allowed = false
        let coordinator = makeCoordinator(generator, permission: { allowed })
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        defer { coordinator.cancel() }

        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        let parked = VisualContextStatus.unavailable(
            "Screen Recording permission is required for screenshot-derived prompt context."
        )
        try await waitUntil { coordinator.status == parked }
        XCTAssertTrue(generator.contexts.isEmpty)

        // The same field would normally be ignored as a duplicate; a granted permission restarts it.
        allowed = true
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        try await waitUntil { coordinator.status == .ready }
        XCTAssertEqual(generator.contexts.count, 1)
    }

    func test_captureBlockedOnPermissionRestartsForTheSameFieldOnceGranted() async throws {
        // The provider can say "granted" while the capture itself is still refused. That session
        // is parked like one that launched without permission, so the next start for the same
        // field retries instead of being coalesced away as a duplicate.
        let message = "Screen Recording permission is required to capture screenshot context."
        let generator = StubVisualContextGenerator()
        generator.error = ScreenshotContextGenerationError.permissionMissing(message)
        let coordinator = makeCoordinator(generator)
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        defer { coordinator.cancel() }

        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        try await waitUntil { coordinator.status == .unavailable(message) }
        XCTAssertEqual(generator.contexts.count, 1)

        generator.error = nil
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        try await waitUntil { coordinator.status == .ready }
        XCTAssertEqual(generator.contexts.count, 2)
    }

    func test_anUnavailableCaptureIsNotRetriedByARepeatedStartForTheSameField() async throws {
        let generator = StubVisualContextGenerator()
        generator.error = ScreenshotContextGenerationError.unavailable("Too little text")
        let coordinator = makeCoordinator(generator)
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        defer { coordinator.cancel() }

        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        try await waitUntil { coordinator.status == .unavailable("Too little text") }

        generator.error = nil
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        // Longer than the settle delay a restart would need before capturing again.
        try await Task.sleep(nanoseconds: 400_000_000)

        XCTAssertEqual(generator.contexts.count, 1)
        XCTAssertEqual(coordinator.status, .unavailable("Too little text"))
    }

    func test_generatorErrorsBecomeSessionStatusWithoutAnExcerpt() async throws {
        let cases: [(ScreenshotContextGenerationError, VisualContextStatus)] = [
            (.permissionMissing("No permission"), .unavailable("No permission")),
            (.unavailable("Too little text"), .unavailable("Too little text")),
            (.failed("Capture broke"), .failed("Capture broke"))
        ]
        for (error, expectedStatus) in cases {
            let generator = StubVisualContextGenerator()
            generator.error = error
            let coordinator = makeCoordinator(generator)
            var published: [VisualContextStatus] = []
            coordinator.onStateChange = { status, _ in published.append(status) }

            coordinator.startSessionIfNeeded(for: CotabbyTestFixtures.focusedInputSnapshot(), configuration: .local)
            try await waitUntil { coordinator.status == expectedStatus }

            XCTAssertNil(coordinator.latestExcerpt)
            XCTAssertEqual(published.last, expectedStatus)
            coordinator.cancel()
        }
    }

    func test_configurationChangeDropsTheReadyExcerptImmediately() async throws {
        let generator = StubVisualContextGenerator()
        let coordinator = makeCoordinator(generator)
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        defer { coordinator.cancel() }
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        try await waitUntil { coordinator.status == .ready }

        // Switching to the endpoint profile must not keep serving text captured with the wider
        // on-device crop, even for the same field.
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .default)
        XCTAssertNil(coordinator.latestExcerpt)
        XCTAssertEqual(coordinator.status, .idle)

        try await waitUntil { coordinator.status == .ready }
        XCTAssertEqual(generator.configurations, [.local, .default])
    }

    func test_refreshParksWhenTheFieldIsIdleAndResumesOnTheNextEdit() async throws {
        let generator = StubVisualContextGenerator()
        var uptime: TimeInterval = 10
        let coordinator = TestLifetime.retain(VisualContextCoordinator(
            screenshotContextGenerator: generator, screenRecordingPermissionProvider: { true },
            refreshIntervalNanoseconds: 30_000_000, now: { uptime },
            secondsSinceKeyDown: { 60 }
        ))
        var live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Draft")
        coordinator.refreshContextProvider = { live }
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        defer { coordinator.cancel() }
        try await waitUntil { generator.contexts.count >= 2 }

        // Nothing typed for longer than the idle cutoff: the next timer parks instead of capturing.
        uptime += VisualContextRefreshPacing.defaultIdleCutoff
        try await Task.sleep(nanoseconds: 120_000_000)
        let parkedCount = generator.contexts.count
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(generator.contexts.count, parkedCount, "An idle field must not keep capturing the screen")

        // A focus publish that repeats the same text is not an edit and does not wake it.
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(generator.contexts.count, parkedCount)

        // Neither is a selection made with the mouse, though it takes the selected text out of the
        // snapshot (`VisualContextRefreshPacingTests` covers the other changes that are not edits).
        live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Dr", selection: NSRange(location: 2, length: 3))
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Draft")
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(generator.contexts.count, parkedCount, "Selecting text must not wake the refresh")

        // A paste from the mouse menu, with no key pressed, does.
        live = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Draft continues")
        coordinator.startSessionIfNeeded(for: live, configuration: .local)
        try await waitUntil { generator.contexts.count > parkedCount }
        XCTAssertEqual(generator.contexts.last?.precedingText, "Draft continues")
    }

    func test_failingCapturesBackOffInsteadOfRetryingEveryTick() async throws {
        let generator = StubVisualContextGenerator()
        generator.error = ScreenshotContextGenerationError.failed("OCR broke")
        let coordinator = TestLifetime.retain(makeCoordinator(generator))
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot()
        coordinator.refreshContextProvider = { snapshot }
        coordinator.startSessionIfNeeded(for: snapshot, configuration: .local)
        defer { coordinator.cancel() }
        try await waitUntil { coordinator.status == .failed("OCR broke") }
        let firstFailure = generator.contexts.count

        // At a fixed 30 ms tick this window would hold about twenty retries; doubling waits
        // (60, 120, 240, 480 ms) leave room for three or four.
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertLessThanOrEqual(generator.contexts.count - firstFailure, 5)
        XCTAssertGreaterThanOrEqual(generator.contexts.count - firstFailure, 2, "Backoff must still retry")
    }

    private func makeCoordinator(
        _ generator: StubVisualContextGenerator,
        permission: @escaping @MainActor () -> Bool = { true }
    ) -> VisualContextCoordinator {
        VisualContextCoordinator(
            screenshotContextGenerator: generator, screenRecordingPermissionProvider: permission,
            refreshIntervalNanoseconds: 30_000_000
        )
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Visual-context state did not settle")
    }
}

@MainActor
private final class StubVisualContextGenerator: ScreenshotContextGenerating {
    var contexts: [FocusedInputSnapshot] = []
    var configurations: [VisualContextConfiguration] = []
    var text = "Project agenda and deadline"
    var suspendNext = false
    var pending: CheckedContinuation<Void, Never>?
    var error: Error?
    /// Incremented in the same main-actor job that returns the result to the coordinator.
    private(set) var completedCount = 0

    func generateContext(
        for context: FocusedInputSnapshot,
        configuration: VisualContextConfiguration,
        onStatusChange: (@MainActor @Sendable (VisualContextStatus) -> Void)?
    ) async throws -> VisualContextExcerpt {
        contexts.append(context)
        configurations.append(configuration)
        onStatusChange?(.capturing)
        if suspendNext {
            suspendNext = false
            await withCheckedContinuation { pending = $0 }
        }
        completedCount += 1
        if let error {
            throw error
        }
        return VisualContextExcerpt(text: text)
    }
}
