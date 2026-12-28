import XCTest
@testable import Cotabby

/// Pins how saved addresses map to providers (the migration every existing endpoint user goes
/// through) and the per-provider facts Settings shows.
final class OpenAICompatibleProviderProfileTests: XCTestCase {
    func test_detect_recognizesKnownServicesAndLocalDefaultPortsOnly() {
        let cases: [(String, OpenAICompatibleProvider)] = [
            ("http://127.0.0.1:11434/v1", .ollama),
            ("http://localhost:11434", .ollama),
            ("http://127.0.0.1:1234/v1", .lmStudio),
            ("http://[::1]:8080/v1", .llamaServer),
            ("https://api.openai.com/v1", .openAI),
            ("https://openrouter.ai/api/v1", .openRouter),
            ("https://api.deepseek.com", .deepSeek),
            ("https://api.groq.com/openai/v1", .groq),
            // A LAN machine on Ollama's port could be running anything.
            ("http://192.168.1.20:11434/v1", .custom),
            ("http://127.0.0.1:9000/v1", .custom),
            ("https://my-proxy.example.com/v1", .custom),
            ("not a url", .custom),
            ("", .custom)
        ]
        for (url, expected) in cases {
            XCTAssertEqual(OpenAICompatibleProvider.detect(baseURLString: url), expected, url)
        }
    }

    func test_everyNamedProviderHasAValidDefaultAddressThatDetectsBackToItself() throws {
        for provider in OpenAICompatibleProvider.allCases where provider != .custom {
            let url = try XCTUnwrap(provider.profile.defaultBaseURL, "\(provider)")
            XCTAssertNoThrow(
                try OpenAICompatibleEndpointConfiguration(baseURLString: url, modelName: "m", apiMode: .chatCompletions),
                "\(provider)"
            )
            XCTAssertEqual(OpenAICompatibleProvider.detect(baseURLString: url), provider)
        }
        XCTAssertNil(OpenAICompatibleProvider.custom.profile.defaultBaseURL)
    }

    func test_cloudProvidersNeedKeysAndLocalOnesDoNot() {
        for provider in OpenAICompatibleProvider.allCases {
            let profile = provider.profile
            switch profile.location {
            case .thisMac:
                XCTAssertFalse(profile.requiresAPIKey, "\(provider)")
            case .cloud:
                XCTAssertTrue(profile.requiresAPIKey, "\(provider)")
                XCTAssertNotNil(profile.apiKeyPageURL, "\(provider)")
            case .userDefined:
                XCTAssertEqual(provider, .custom)
            }
        }
    }

    func test_apiKeyProblem_asksForAKeyOnlyWhereTheServiceItselfRequiresOne() {
        func problem(_ provider: OpenAICompatibleProvider, _ key: String?, _ address: String) -> String? {
            provider.profile.apiKeyProblem(key, address: address)
        }
        let openAI = "https://api.openai.com/v1"
        XCTAssertEqual(problem(.openAI, "   ", openAI), "Paste your OpenAI API key, then connect.")
        XCTAssertNotNil(problem(.openAI, "", " https://API.openai.com "), "Spelling does not change the service")
        XCTAssertNil(problem(.openAI, "sk-test", openAI))
        XCTAssertNil(problem(.openAI, nil, openAI), "A key that could not be read is not a missing key")
        XCTAssertNil(problem(.openAI, "", "http://127.0.0.1:4000/v1"), "A proxy behind the tile may need none")
        XCTAssertNil(problem(.ollama, "", "http://127.0.0.1:11434/v1"), "Local servers need no key")
        XCTAssertNil(problem(.custom, "", "https://models.example.com/v1"), "Custom's key is optional")
    }

    func test_automaticAPIMode_leavesTextCompletionsBehindOnlyWhenSwitchingToAServiceWithoutThem() {
        func mode(
            _ provider: OpenAICompatibleProvider,
            from saved: OpenAICompatibleProvider,
            at address: String? = nil
        ) -> OpenAICompatibleAPIMode {
            provider.profile.automaticAPIMode(
                saved: .completions,
                savedProvider: saved,
                address: address ?? provider.profile.defaultBaseURL ?? ""
            )
        }
        XCTAssertEqual(mode(.deepSeek, from: .ollama), .chatCompletions)
        XCTAssertEqual(mode(.lmStudio, from: .ollama), .completions)
        XCTAssertEqual(mode(.deepSeek, from: .ollama, at: "http://127.0.0.1:4000/v1"), .completions)
        XCTAssertEqual(mode(.deepSeek, from: .deepSeek), .completions, "Set on this provider, so deliberate")
    }

    func test_modelGuidance_keepsModelsThatHearAudioButWriteText() {
        let custom = OpenAICompatibleProvider.custom.profile
        for model in ["Qwen2-Audio-7B-Instruct", "Qwen/Qwen2-Audio-7B-Instruct", "granite-speech-3.3-8b",
                      "audio-team/llama-3.1", "embed-labs/llama-3.1"] {
            XCTAssertEqual(custom.guidance(forModel: model), .unknown, model)
        }
        for model in ["gpt-4o-audio-preview", "gpt-audio", "gpt-realtime", "openai/whisper-large-v3", "nomic-embed-text"] {
            XCTAssertEqual(custom.guidance(forModel: model), .notTextGeneration, model)
        }
    }

    func test_modelGuidance_leadsWithRecommendedAndFlagsModelsThatCannotWork() {
        let openAI = OpenAICompatibleProvider.openAI.profile
        XCTAssertEqual(openAI.guidance(forModel: "gpt-6-luna"), .recommended)
        XCTAssertEqual(openAI.guidance(forModel: "gpt-6.3-astra"), .cannotDisableReasoning)
        XCTAssertEqual(openAI.guidance(forModel: "o3"), .cannotDisableReasoning)
        XCTAssertEqual(openAI.guidance(forModel: "o3-mini"), .cannotDisableReasoning)
        XCTAssertEqual(openAI.guidance(forModel: "o3x"), .unknown, "A prefix matches whole dash-separated parts")
        XCTAssertEqual(openAI.guidance(forModel: "text-embedding-3-small"), .notTextGeneration)
        XCTAssertEqual(openAI.guidance(forModel: "gpt-4o-mini-tts"), .notTextGeneration)
        XCTAssertEqual(openAI.guidance(forModel: "gpt-4.1-mini"), .unknown)

        XCTAssertEqual(OpenAICompatibleProvider.groq.profile.guidance(forModel: "openai/gpt-oss-120b"), .cannotDisableReasoning)
        XCTAssertEqual(OpenAICompatibleProvider.ollama.profile.guidance(forModel: "qwen3.5:2b"), .unknown)
        XCTAssertEqual(OpenAICompatibleProvider.ollama.profile.guidance(forModel: "nomic-embed-text"), .notTextGeneration)
    }
}
