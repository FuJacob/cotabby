import XCTest
@testable import Cotabby

/// How service states become the status box's inputs. The words themselves are pinned in
/// `MenuBarStatusResolverTests`.
final class MenuBarStatusSourcesTests: XCTestCase {
    private typealias Endpoint = MenuBarStatusInput.Endpoint

    func test_endpointWithoutConfiguration_isNotSetUp_whateverTheConnectionSays() {
        for connection in [OpenAICompatibleConnectionState.idle, .ready(modelCount: 3), .failed("offline")] {
            XCTAssertEqual(endpoint(error: "Choose a model.", connection), .notSetUp("Choose a model."))
        }
        XCTAssertEqual(endpoint(error: "Choose a model.", .connecting), .connecting)
    }

    func test_endpointNotTriedYet_isNotReportedAsBroken() {
        XCTAssertEqual(endpoint(.idle), .available)
        XCTAssertEqual(endpoint(.ready(modelCount: 1)), .available)
    }

    func test_endpointThatWritesSuggestions_isAvailable_evenIfItWillNotListModels() {
        let working = OpenAICompatibleEndpointHealth.working(model: "m", latencyMilliseconds: 90)
        XCTAssertEqual(endpoint(.failed("404"), isListingFailureOver: true, health: working), .available)
        XCTAssertEqual(endpoint(.failed("404"), isListingFailureOver: true), .available)
        XCTAssertEqual(endpoint(.connecting, health: working), .available)
    }

    /// The Engine page reports both of these, so the menu and Home have to as well.
    func test_anEarlierSuccess_hidesNeitherALaterFailureNorANewAttempt() {
        let working = OpenAICompatibleEndpointHealth.working(model: "m", latencyMilliseconds: 90)
        XCTAssertEqual(endpoint(.failed("offline"), health: working), .unreachable("offline"))
        XCTAssertEqual(endpoint(.connecting, isListingFailureOver: true), .connecting)
    }

    func test_failedListing_saysWhetherTheServerAnswered() {
        XCTAssertEqual(endpoint(.failed("offline")), .unreachable("offline"))
        XCTAssertEqual(endpoint(.failed("bad key"), listingFailure: .rejected), .refused("bad key"))
        XCTAssertEqual(endpoint(.failed("busy"), listingFailure: .errored), .returnedError("busy"))
    }

    func test_failedSuggestions_winOverAWorkingModelList() {
        let expected: [(OpenAICompatibleEndpointFailure.Kind, Endpoint)] = [
            (.unavailable, .unreachable("why")), (.errored, .returnedError("why")), (.rejected, .refused("why")),
            (.noVisibleText, .returnedNoText("why")), (.keyUnreadable, .keyUnreadable("why")), (.paused, .pausedAfterRefusals("why"))
        ]
        for (kind, result) in expected {
            let health = OpenAICompatibleEndpointHealth.failing(.init(kind: kind, message: "why"))
            XCTAssertEqual(endpoint(.ready(modelCount: 2), health: health), result)
        }
        XCTAssertEqual(endpoint(.ready(modelCount: 2), health: .testing), .connecting)
    }

    // MARK: - The field

    func test_field_password_winsOverAnyOtherReason() {
        XCTAssertEqual(summary(isSecure: true, .blocked("Secure"))?.field, .password)
    }

    func test_field_macOSPasswordDialog_isAPasswordField() {
        let snapshot = FocusSnapshot(
            applicationName: "SecurityAgent", bundleIdentifier: "com.apple.SecurityAgent",
            capability: .blocked(SystemAuthenticationDialogDetector.blockedReason), context: nil
        )
        XCTAssertEqual(ExternalFieldSummary(snapshot, ownBundleIdentifier: nil)?.field, .password)
    }

    func test_field_onlyLastingBlocksCount() {
        for reason in [
            CredentialFieldDetector.blockedReason, MailHeaderFieldDetector.blockedReason,
            SearchFieldDetector.blockedReason, ReadOnlyFieldDetector.blockedReason
        ] {
            XCTAssertEqual(summary(.blocked(reason))?.field, .unsupported, reason)
        }
        XCTAssertEqual(summary(.blocked("Text is selected"))?.field, .available)
        XCTAssertEqual(summary(.supported)?.field, .available)
        XCTAssertEqual(summary(.unsupported("Unreadable"))?.field, .unsupported)
    }

    func test_field_withoutAFocusedField_hasNothingToReport() {
        let snapshot = FocusSnapshot(
            applicationName: "Finder", bundleIdentifier: "com.apple.finder",
            capability: .unsupported("No focused text input"), context: nil
        )
        XCTAssertEqual(ExternalFieldSummary(snapshot, ownBundleIdentifier: "own")?.field, .available)
    }

    func test_field_thatHasFocusButCannotBeRead_isReported() {
        let snapshot = FocusSnapshot(
            applicationName: "Notes", bundleIdentifier: "com.apple.Notes",
            capability: .unsupported("Caret bounds are unavailable."), context: nil, isFieldUnreadable: true
        )
        XCTAssertEqual(ExternalFieldSummary(snapshot, ownBundleIdentifier: "own")?.field, .unsupported)
    }

    func test_ownFieldsAndUnnamedApps_areIgnored() {
        let snapshot = CotabbyTestFixtures.focusSnapshot(for: CotabbyTestFixtures.focusedInputSnapshot())
        XCTAssertNil(ExternalFieldSummary(snapshot, ownBundleIdentifier: "com.example.TestApp"))
        XCTAssertNil(ExternalFieldSummary(.inactive, ownBundleIdentifier: "own"))
    }

    func test_siteAndIntegratedTerminal_comeFromTheField() {
        let context = CotabbyTestFixtures.focusedInputSnapshot(
            isIntegratedTerminal: true, focusedURLString: "https://github.com/FuJacob/cotabby"
        )
        let summary = ExternalFieldSummary(CotabbyTestFixtures.focusSnapshot(for: context), ownBundleIdentifier: "own")
        XCTAssertEqual(summary?.siteHost, "github.com")
        XCTAssertEqual(summary?.isIntegratedTerminal, true)
    }

    private func endpoint(
        error: String? = nil, _ connection: OpenAICompatibleConnectionState,
        listingFailure: OpenAICompatibleEndpointFailure.Kind? = nil, isListingFailureOver: Bool = false,
        health: OpenAICompatibleEndpointHealth = .unknown
    ) -> Endpoint {
        Endpoint(
            configurationError: error, connection: connection, listingFailure: listingFailure,
            isListingFailureOver: isListingFailureOver, health: health
        )
    }

    private func summary(isSecure: Bool = false, _ capability: FocusCapability) -> ExternalFieldSummary? {
        ExternalFieldSummary(
            CotabbyTestFixtures.focusSnapshot(
                for: CotabbyTestFixtures.focusedInputSnapshot(isSecure: isSecure), capability: capability
            ),
            ownBundleIdentifier: "own"
        )
    }
}
