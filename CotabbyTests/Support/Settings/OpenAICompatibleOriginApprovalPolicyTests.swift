import Foundation
import XCTest
@testable import Cotabby

/// Pins the endpoint approval rule: a request goes only to the server the user approved with
/// Connect, and the one-time upgrade adoption runs only when no record exists at all. A wrong row
/// here either sends the user's text to a server they never confirmed or silently stops an existing
/// endpoint user's suggestions after an update.
@MainActor
final class OpenAICompatibleOriginApprovalPolicyTests: XCTestCase {
    // MARK: - Record encoding

    func test_recordRoundTripsAndTheSentinelMeansNothingApproved() {
        XCTAssertEqual(OpenAICompatibleOriginApproval(record: "none"), .nothingApproved)
        XCTAssertEqual(OpenAICompatibleOriginApproval.nothingApproved.record, "none")

        let approved = OpenAICompatibleOriginApproval.approved(origin: "https://models.example.com:443", provider: .custom)
        XCTAssertEqual(OpenAICompatibleOriginApproval(record: approved.record), approved)
    }

    func test_record_originOnlyFormDerivesTheProviderFromTheApprovedOrigin() {
        let cases: [(String, OpenAICompatibleProvider)] = [
            ("https://api.openai.com:443", .openAI),
            ("http://127.0.0.1:11434", .ollama),
            ("http://[::1]:8080", .llamaServer),
            ("https://models.example.com:443", .custom)
        ]
        for (origin, provider) in cases {
            XCTAssertEqual(OpenAICompatibleOriginApproval(record: origin), .approved(origin: origin, provider: provider))
        }
    }

    func test_record_unknownProviderOrShapeApprovesNothing() {
        for record in ["https://models.example.com:443 future", "https://a.example.com:443 custom extra"] {
            let restoration = OpenAICompatibleOriginApprovalPolicy.restore(
                storedRecord: record,
                configuredBaseURL: "https://models.example.com/v1",
                endpointInUse: true
            )
            XCTAssertEqual(restoration.approval, .nothingApproved, record)
            XCTAssertNil(restoration.recordToPersist, "Left alone, not replaced by a guess")
        }
    }

    // MARK: - Request gate

    func test_allows_theApprovedServerOnlyWithItsApprovedProvider() throws {
        let approval = OpenAICompatibleOriginApproval.approved(origin: "https://models.example.com:443", provider: .custom)
        let server = try configuration("https://models.example.com/v1")
        for provider in OpenAICompatibleProvider.allCases {
            XCTAssertEqual(
                OpenAICompatibleOriginApprovalPolicy.allows(server, provider: provider, approval: approval),
                provider == .custom,
                "\(provider)"
            )
        }
    }

    func test_allows_onlyTheApprovedServerRegardlessOfPathCaseOrDefaultPort() throws {
        let approval = OpenAICompatibleOriginApproval.approved(origin: "https://models.example.com:443", provider: .custom)
        for spelling in [
            "https://models.example.com/v1",
            "HTTPS://Models.Example.com/custom/v1/",
            "https://models.example.com:443"
        ] {
            XCTAssertTrue(
                OpenAICompatibleOriginApprovalPolicy.allows(try configuration(spelling), provider: .custom, approval: approval),
                spelling
            )
        }

        for spelling in [
            "https://other.example.com/v1",
            "https://models.example.com:8443/v1",
            "http://10.0.0.5/v1"
        ] {
            XCTAssertFalse(
                OpenAICompatibleOriginApprovalPolicy.allows(try configuration(spelling), provider: .custom, approval: approval),
                spelling
            )
        }
    }

    func test_allows_schemeChangeOnTheSameHostNeedsApproval() throws {
        let approval = OpenAICompatibleOriginApproval.approved(origin: "http://10.0.0.5:80", provider: .custom)
        XCTAssertTrue(OpenAICompatibleOriginApprovalPolicy.allows(try configuration("http://10.0.0.5/v1"), provider: .custom, approval: approval))
        XCTAssertFalse(OpenAICompatibleOriginApprovalPolicy.allows(try configuration("https://10.0.0.5/v1"), provider: .custom, approval: approval))
    }

    func test_allows_nothingWhenNothingIsApproved() throws {
        let local = try configuration(OpenAICompatibleEndpointConfiguration.defaultBaseURLString)
        XCTAssertFalse(
            OpenAICompatibleOriginApprovalPolicy.allows(local, provider: .custom, approval: .nothingApproved),
            "Even the default loopback server needs one Connect"
        )
        XCTAssertFalse(
            OpenAICompatibleOriginApprovalPolicy.allows(local, provider: .custom, approval: .approved(origin: "not an origin", provider: .custom)),
            "An unreadable record approves nothing"
        )
    }

    // MARK: - Launch restoration

    func test_restore_existingRecordWinsAndIsNotRewritten() {
        let approved = OpenAICompatibleOriginApprovalPolicy.restore(
            storedRecord: "http://127.0.0.1:11434 ollama",
            configuredBaseURL: "https://elsewhere.example.com/v1",
            endpointInUse: true
        )
        XCTAssertEqual(approved.approval, .approved(origin: "http://127.0.0.1:11434", provider: .ollama))
        XCTAssertNil(approved.recordToPersist)

        // The adoption is one-shot: once a sentinel exists, rewriting the defaults to select the
        // endpoint and point it somewhere new does not approve that server.
        let sentinel = OpenAICompatibleOriginApprovalPolicy.restore(
            storedRecord: "none",
            configuredBaseURL: "https://elsewhere.example.com/v1",
            endpointInUse: true
        )
        XCTAssertEqual(sentinel.approval, .nothingApproved)
        XCTAssertNil(sentinel.recordToPersist)
    }

    func test_restore_originOnlyRecordIsCompletedFromItsOwnOriginNotTheDefaults() {
        let restoration = OpenAICompatibleOriginApprovalPolicy.restore(
            storedRecord: "https://models.example.com:443",
            configuredBaseURL: "https://api.openai.com/v1",
            endpointInUse: true
        )
        XCTAssertEqual(restoration.approval, .approved(origin: "https://models.example.com:443", provider: .custom))
        XCTAssertEqual(restoration.recordToPersist, "https://models.example.com:443 custom")
    }

    func test_restore_upgradingEndpointUserAdoptsTheConfiguredServerOnce() {
        let restoration = OpenAICompatibleOriginApprovalPolicy.restore(
            storedRecord: nil,
            configuredBaseURL: "http://192.168.1.50:8000/v1/",
            endpointInUse: true
        )
        XCTAssertEqual(restoration.approval, .approved(origin: "http://192.168.1.50:8000", provider: .custom))
        XCTAssertEqual(restoration.recordToPersist, "http://192.168.1.50:8000 custom")
    }

    func test_restore_everyoneElseRecordsTheSentinel() {
        let notUsingEndpoint = OpenAICompatibleOriginApprovalPolicy.restore(
            storedRecord: nil,
            configuredBaseURL: OpenAICompatibleEndpointConfiguration.defaultBaseURLString,
            endpointInUse: false
        )
        XCTAssertEqual(notUsingEndpoint.approval, .nothingApproved)
        XCTAssertEqual(notUsingEndpoint.recordToPersist, "none")

        let invalidURL = OpenAICompatibleOriginApprovalPolicy.restore(
            storedRecord: nil,
            configuredBaseURL: "http://models.example.com/v1",
            endpointInUse: true
        )
        XCTAssertEqual(invalidURL.approval, .nothingApproved, "A URL Cotabby would refuse is never adopted")
        XCTAssertEqual(invalidURL.recordToPersist, "none")
    }

    func test_endpointInUse_coversTheSelectedEngineAndActivePowerProfiles() {
        XCTAssertTrue(endpointInUse(selected: .openAICompatible))
        XCTAssertFalse(endpointInUse(selected: .llamaOpenSource))
        XCTAssertTrue(endpointInUse(selected: .appleIntelligence, switching: true, battery: .openAICompatible))
        XCTAssertTrue(endpointInUse(selected: .llamaOpenSource, switching: true, pluggedIn: .openAICompatible))
        XCTAssertFalse(
            endpointInUse(selected: .llamaOpenSource, switching: false, battery: .openAICompatible),
            "A profile that power switching never applies does not count"
        )
    }

    // MARK: - Helpers

    private func configuration(_ baseURL: String) throws -> OpenAICompatibleEndpointConfiguration {
        try OpenAICompatibleEndpointConfiguration(baseURLString: baseURL, modelName: "m", apiMode: .chatCompletions)
    }

    private func endpointInUse(
        selected: SuggestionEngineKind,
        switching: Bool = false,
        battery: SuggestionEngineKind = .llamaOpenSource,
        pluggedIn: SuggestionEngineKind = .llamaOpenSource
    ) -> Bool {
        OpenAICompatibleOriginApprovalPolicy.endpointInUse(
            selectedEngine: selected,
            isPowerBasedModelSwitchingEnabled: switching,
            batteryEngine: battery,
            pluggedInEngine: pluggedIn
        )
    }
}
