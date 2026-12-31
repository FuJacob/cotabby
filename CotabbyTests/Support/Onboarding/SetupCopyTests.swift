import XCTest
@testable import Cotabby

/// The line on setup's endpoint page is what the user agrees to by pressing Connect, so each case is spelled out.
@MainActor
final class SetupCopyTests: XCTestCase {
    private let ollama = "http://127.0.0.1:11434/v1"
    private let openAI = "https://api.openai.com/v1"

    func test_beforeConnectNothingIsSent() {
        XCTAssertEqual(
            line(ollama, .ollama), "Your text will go to 127.0.0.1:11434, on this Mac. Nothing is sent until you connect."
        )
        XCTAssertEqual(
            line(openAI, .openAI),
            "Your text and any context you turn on will go to api.openai.com. Nothing is sent until you connect."
        )
        XCTAssertEqual(
            line("http://192.168.1.20:8080/v1", .custom),
            "Your text, any context you turn on and your API key, if you use one, will go to 192.168.1.20:8080, on your network, without encryption."
                + " Nothing is sent until you connect."
        )
    }

    func test_aServerThatAlreadyReceivesTextIsNamed() {
        XCTAssertEqual(
            line(ollama, .ollama, inUse: server(openAI, .openAI, now: true)),
            "Your text will go to 127.0.0.1:11434, on this Mac. Until you connect, it still goes to api.openai.com."
        )
        let profile = line(ollama, .ollama, inUse: server(openAI, .openAI, now: false))
        XCTAssertTrue(profile.hasSuffix("a power profile can send it to api.openai.com."), profile)
        let same = line(openAI, .openAI, inUse: server(openAI, .openAI, now: true))
        XCTAssertEqual(same, "Your text and any context you turn on go to api.openai.com.")
    }

    func test_afterConnect() {
        XCTAssertEqual(
            line(ollama, .ollama, phase: .connected), "Connected. Your text will go to 127.0.0.1:11434, on this Mac."
        )
        XCTAssertEqual(
            line(ollama, .ollama, inUse: server(ollama, .ollama, now: true), phase: .connected),
            "Connected. Your text goes to 127.0.0.1:11434, on this Mac."
        )
        XCTAssertEqual(
            line(ollama, .ollama, phase: .unreachable), "No answer from 127.0.0.1:11434. Is Ollama running?"
        )
        XCTAssertEqual(
            line(openAI, .openAI, phase: .unreachable),
            "No answer from api.openai.com, where your text will go. Check your internet connection."
        )
        XCTAssertFalse(line(openAI, .openAI, phase: .tried).contains("Nothing is sent"))
    }

    func test_anAddressThatIsNotOneYet() {
        XCTAssertEqual(line("", .custom), "Enter an address to see where your text will go.")
        XCTAssertTrue(line("", .custom, inUse: server(openAI, .openAI, now: true)).hasSuffix("still goes to api.openai.com."))
    }

    func test_aLongNameKeepsItsEnd() {
        let host = String(repeating: "a.", count: 60) + "example.com"
        let text = line("https://\(host)/v1", .custom)
        XCTAssertTrue(text.contains("…"))
        XCTAssertTrue(text.contains("example.com."))
        XCTAssertFalse(text.contains(host))
    }

    func test_whyAppleIntelligenceIsUnavailable() {
        for (reason, note) in [
            ("Apple Intelligence requires macOS 26 or later. Use Open Source on this Mac.", "Needs macOS 26 or later"),
            ("This Mac is not eligible for Apple Intelligence.", "Doesn't work on this Mac"),
            ("Apple Intelligence is turned off in System Settings.", "Turned off in System Settings"),
            ("The Apple on-device model is still preparing or downloading.", "Still getting ready on this Mac"),
            ("Something new.", "Not available right now")
        ] {
            XCTAssertEqual(SetupCopy.appleIntelligenceNote(.unavailable(reason)), note)
        }
    }

    func test_aModelsNoteFollowsTheMemory() {
        func note(_ tier: OnboardingTemplate, gigabytes: UInt64) -> String {
            let hardware = HardwareCapability(physicalMemoryBytes: gigabytes * 1_073_741_824)
            return SetupCopy.modelNote(
                tier,
                model: OnboardingTemplateRecommender.resolvePlan(for: tier, engine: .llamaOpenSource).modelToDownload,
                availability: OnboardingTemplateRecommender.availability(
                    for: tier, hardware: hardware, engine: .llamaOpenSource
                )
            )
        }
        XCTAssertTrue(note(.quick, gigabytes: 16).hasSuffix(" GB"))
        XCTAssertTrue(note(.powerful, gigabytes: 8).hasSuffix("GB. May be slow on this Mac"))
        XCTAssertEqual(note(.powerful, gigabytes: 4), "Writes best. Needs more memory than this Mac has")
    }

    func test_twoServersNeverLookTheSame() {
        let domain = "." + String(repeating: "region.", count: 6) + "models.example.com"
        let long = String(repeating: "a.", count: 90)
        for (new, old) in [
            ("alpha", "beta"), ("customer-production-1", "customer-production-2"), (long + "one", long + "three")
        ] {
            let copy = SetupEndpointCopy(
                address: "https://\(new)\(domain)/v1", provider: .custom,
                serverInUse: server("https://\(old)\(domain)/v1", .custom, now: true), phase: .notConnected
            )
            let names = copy.parts.filter(\.isServer).map(\.text)
            XCTAssertEqual(Set(names).count, 2, copy.text)
            // Short enough that the line, which ends with the server in use, is never cut off.
            XCTAssertTrue(names.allSatisfy { $0.count <= 45 }, copy.text)
        }
    }

    // MARK: - Helpers

    private func line(
        _ address: String, _ provider: OpenAICompatibleProvider,
        inUse: OpenAICompatibleServerInUse? = nil, phase: SetupEndpointCopy.Phase = .notConnected
    ) -> String {
        SetupEndpointCopy(address: address, provider: provider, serverInUse: inUse, phase: phase).text
    }

    private func server(_ address: String, _ provider: OpenAICompatibleProvider, now: Bool) -> OpenAICompatibleServerInUse {
        OpenAICompatibleServerInUse(baseURLString: address, provider: provider, receivesTextNow: now)
    }
}
