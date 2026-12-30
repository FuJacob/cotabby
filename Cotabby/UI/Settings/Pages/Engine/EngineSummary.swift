import Foundation

/// File overview:
/// What the top of the Engine page says: whether the chosen engine works, who writes the suggestions, and
/// where the user's text goes. Pure rules over the current settings, so each case is tested without a view.

/// The chosen engine's own problem, in the menu's words.
enum EnginePageStatus {
    /// Cotabby being off, paused or missing a permission is Home's business, so those are answered here
    /// as if they were fine. Otherwise turning Cotabby off would hide a broken endpoint on its own page.
    static func resolve(_ everywhere: MenuBarStatusInput) -> MenuBarStatus {
        var input = everywhere
        input.isGloballyEnabled = true
        input.pauseState = nil
        input.accessibility = .granted
        input.isPausedForLowPowerMode = false
        return MenuBarStatusResolver.resolve(input)
    }
}

struct EngineSentence: Equatable {
    var engine: SuggestionEngineKind
    var writer: String
    var appleProblem: String?
    var hasModel = true
    var isEndpointApproved = true
    /// The host text is sent to now, nil while it stays on this Mac.
    var destination: String?
    /// The host a battery setting will switch to later, while another engine is in use.
    var laterDestination: String?

    var parts: [SettingsSentencePart] {
        switch engine {
        case .appleIntelligence:
            if let appleProblem { return [.plain(appleProblem)] }
        case .llamaOpenSource:
            if !hasModel { return [.plain("Download a model to start.")] }
        case .openAICompatible:
            if !isEndpointApproved { return [.plain("Nothing is sent to your endpoint until you connect.")] }
        }
        let author: [SettingsSentencePart] = [.plain("Written by "), .strong(writer)]
        if let destination { return author + [.plain(". Sent to "), .strong(destination), .plain(".")] }
        if let laterDestination {
            return author + [
                .plain(". Stays on this Mac until your battery settings switch to "), .strong(laterDestination), .plain(".")
            ]
        }
        return author + [.plain(". Stays on this Mac.")]
    }
}

extension EngineSentence {
    @MainActor
    init(services: SettingsServices) {
        let settings = services.settings
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: services.connection)
        let later = connector.serverInUse.flatMap { server in
            server.receivesTextNow ? nil : Self.hostOffThisMac(server.baseURLString)
        }
        self.init(
            engine: settings.selectedEngine,
            writer: services.status.writerPhrase,
            appleProblem: services.appleIntelligence.isAvailable ? nil : services.appleIntelligence.userVisibleMessage,
            hasModel: !services.runtime.availableModels.isEmpty,
            isEndpointApproved: (try? settings.openAICompatibleApprovedConfiguration) != nil,
            destination: settings.textDestination,
            laterDestination: later
        )
    }

    /// The host of an address, or nil when it is this Mac.
    static func hostOffThisMac(_ address: String) -> String? {
        let configuration = try? OpenAICompatibleEndpointConfiguration(
            baseURLString: address, modelName: "", apiMode: .chatCompletions
        )
        guard let configuration, configuration.hostScope != .loopback else { return nil }
        return configuration.baseURL.host
    }
}
