import Foundation

/// File overview:
/// Decides whether the configured endpoint may receive a request, and what the approval record
/// should be after launch.
///
/// Why this lives in `Support/`: the server URL, its provider, and the selected engine are plain
/// UserDefaults keys, which any process running as the same user can rewrite. The approval record is
/// kept in the Keychain instead, and a request is only allowed when the configured server and
/// provider both match it. The provider counts because it picks which API key is sent: checking the
/// server alone would let a rewritten default send, say, the OpenAI key to an approved custom
/// server. Keeping
/// that comparison and the one-time upgrade rule pure means `SuggestionSettingsModel` only moves
/// values between the Keychain and memory, and tests can pin every case without a Keychain.

/// What the Keychain says about which endpoint server, and whose API key, the user approved with
/// Connect.
nonisolated enum OpenAICompatibleOriginApproval: Equatable, Sendable {
    /// A record exists but names no server: a fresh install, an upgrade that had no endpoint in use,
    /// or a settings reset. Nothing may be sent until the user presses Connect.
    case nothingApproved
    /// The serialized `OpenAICompatibleEndpointOrigin` the user approved, and the provider whose API
    /// key may go to it.
    case approved(origin: String, provider: OpenAICompatibleProvider)

    /// Sentinel stored for `.nothingApproved`. A serialized origin always starts with a scheme, so
    /// it can never collide. Storing a sentinel rather than deleting the record matters: a missing
    /// record is what triggers the one-time upgrade adoption, and that must never run twice.
    static let noneRecord = "none"

    /// A record is `<origin> <provider>`. Builds before providers wrote the origin alone; its provider
    /// is then derived from that origin, never from the defaults. The origin comes from the Keychain,
    /// so this cannot approve anything the user did not, and a server that is not a known service
    /// gets the Custom key at most. A provider this build does not know approves nothing.
    init(record: String) {
        let parts = record.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1 where record != Self.noneRecord:
            self = .approved(origin: record, provider: .detect(baseURLString: record))
        case 2:
            guard let provider = OpenAICompatibleProvider(rawValue: parts[1]) else { fallthrough }
            self = .approved(origin: parts[0], provider: provider)
        default:
            self = .nothingApproved
        }
    }

    var record: String {
        switch self {
        case .nothingApproved: return Self.noneRecord
        case .approved(let origin, let provider): return "\(origin) \(provider.rawValue)"
        }
    }
}

enum OpenAICompatibleOriginApprovalPolicy {
    /// The approval to use after launch, plus the record to write back when none existed yet or it
    /// was in the origin-only form.
    struct Restoration: Equatable {
        let approval: OpenAICompatibleOriginApproval
        let recordToPersist: String?
    }

    /// `storedRecord` is nil only when the Keychain has no record at all, which happens once: on the
    /// first launch of a build that knows about approvals. An existing endpoint user then adopts the
    /// server they already have configured so the upgrade does not silently stop their suggestions.
    /// Everyone else gets the `.nothingApproved` sentinel, so a later rewrite of the defaults cannot
    /// make this adoption run again.
    static func restore(
        storedRecord: String?,
        configuredBaseURL: String,
        endpointInUse: Bool
    ) -> Restoration {
        if let storedRecord {
            let approval = OpenAICompatibleOriginApproval(record: storedRecord)
            // An unreadable record approves nothing and is left alone, not replaced by a guess.
            let isOriginOnly = approval != .nothingApproved && approval.record != storedRecord
            return Restoration(approval: approval, recordToPersist: isOriginOnly ? approval.record : nil)
        }

        let approval: OpenAICompatibleOriginApproval
        if endpointInUse, let origin = origin(forBaseURL: configuredBaseURL) {
            approval = .approved(origin: origin, provider: .detect(baseURLString: configuredBaseURL))
        } else {
            approval = .nothingApproved
        }
        return Restoration(approval: approval, recordToPersist: approval.record)
    }

    /// Whether `configuration` points at the approved server and `provider` is the one approved for
    /// it. Path, case, a default port, and a trailing slash do not matter; scheme, host, and port do.
    static func allows(
        _ configuration: OpenAICompatibleEndpointConfiguration,
        provider: OpenAICompatibleProvider,
        approval: OpenAICompatibleOriginApproval
    ) -> Bool {
        guard case .approved(let approvedOrigin, let approvedProvider) = approval,
              provider == approvedProvider,
              let origin = OpenAICompatibleEndpointOrigin(url: configuration.baseURL) else {
            return false
        }
        return origin.serialized == approvedOrigin
    }

    /// The serialized origin for a base URL as the user typed it, validated by the same rules a
    /// request uses. Nil for a URL Cotabby would refuse to call anyway.
    static func origin(forBaseURL baseURLString: String) -> String? {
        guard let configuration = try? OpenAICompatibleEndpointConfiguration(
            baseURLString: baseURLString,
            modelName: "",
            apiMode: .chatCompletions
        ) else {
            return nil
        }
        return OpenAICompatibleEndpointOrigin(url: configuration.baseURL)?.serialized
    }

    /// Whether an upgrading user relies on the endpoint: selected now, or reached through a power
    /// profile. A power-profile user would otherwise lose suggestions the next time the power
    /// source switches the engine.
    static func endpointInUse(
        selectedEngine: SuggestionEngineKind,
        isPowerBasedModelSwitchingEnabled: Bool,
        batteryEngine: SuggestionEngineKind,
        pluggedInEngine: SuggestionEngineKind
    ) -> Bool {
        if selectedEngine == .openAICompatible { return true }
        guard isPowerBasedModelSwitchingEnabled else { return false }
        return batteryEngine == .openAICompatible || pluggedInEngine == .openAICompatible
    }
}
