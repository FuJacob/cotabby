import AppKit
import SwiftUI

/// File overview:
/// Connects the redesigned menu to the app. It reads the long-lived services into a
/// `MenuPanelContent` for `MenuPanelView` to draw, and carries out the `MenuPanelIntent`s that come
/// back. What the values mean is decided elsewhere, by `MenuBarStatusResolver` and
/// `MenuBarStatusSources`.

/// The services the menu reads and calls, all owned by `CotabbyAppEnvironment`. Grouped so whichever
/// window hosts the menu passes one value along.
@MainActor
struct MenuPanelServices {
    let permissionManager: PermissionManager
    let permissionGuidanceController: PermissionGuidanceController
    let runtimeModel: RuntimeBootstrapModel
    let suggestionSettings: SuggestionSettingsModel
    let connectionModel: OpenAICompatibleConnectionModel
    let appleIntelligence: FoundationModelAvailabilityService
    let powerSourceMonitor: PowerSourceMonitor
    let lowPowerModeMonitor: LowPowerModeMonitor
    let applicationMonitor: ExternalApplicationMonitor
    let fieldMonitor: ExternalFieldMonitor
    let checkForUpdates: () -> Void
    /// Opens Settings, on one item when given.
    let openSettings: (SettingsItem?) -> Void
    let reportBug: () -> Void
}

extension MenuPanelServices {
    /// What the status depends on, read from the services as they are now.
    var statusInput: MenuBarStatusInput {
        let app = applicationMonitor.latestExternalApplication
        // The field may belong to an app the user has since left, and then says nothing about this one.
        let field = fieldMonitor.latestField.flatMap { $0.bundleIdentifier == app?.bundleIdentifier ? $0 : nil }
        return MenuBarStatusInput(
            isGloballyEnabled: suggestionSettings.isGloballyEnabled,
            pauseState: suggestionSettings.pauseState,
            accessibility: .init(permissionManager.accessibilityGrant),
            accessibilityPaneName: AccessibilitySettingsPane.current.title,
            selectedEngine: suggestionSettings.selectedEngine,
            appleIntelligence: appleIntelligence.state,
            hasInstalledModel: !runtimeModel.availableModels.isEmpty,
            modelState: runtimeModel.state,
            endpoint: .init(
                configurationError: suggestionSettings.openAICompatibleConfigurationError,
                connection: connectionModel.lacksModelList ? .idle : connectionModel.state,
                listingFailure: connectionModel.listingFailure,
                health: connectionModel.health
            ),
            isPausedForLowPowerMode: lowPowerModeMonitor.isLowPowerModeEnabled
                && suggestionSettings.isLowPowerModeAutoDisableEnabled,
            disabledAppName: app.flatMap {
                suggestionSettings.suggests(inApplication: $0.bundleIdentifier) ? nil : $0.displayName
            },
            needsGhosttySetting: app?.bundleIdentifier == TerminalAppDetector.ghosttyBundleIdentifier
                && !suggestionSettings.suggestInGhostty,
            disabledSiteHost: field?.siteHost.flatMap {
                BrowserDomain.isHostDisabled($0, disabledDomains: PerDomainDisableSettings.disabledDomains()) ? $0 : nil
            },
            isTerminalApp: TerminalAppDetector.isTerminal(bundleIdentifier: app?.bundleIdentifier),
            isDisabledIntegratedTerminal: field?.isIntegratedTerminal == true
                && !suggestionSettings.suggestInIntegratedTerminals,
            field: field?.field ?? .available
        )
    }
}

struct MenuPanelContainer: View {
    private let services: MenuPanelServices
    /// Closes the menu. Called before anything that opens a window the menu would cover.
    private let dismiss: () -> Void

    @ObservedObject private var permissions: PermissionManager
    @ObservedObject private var runtime: RuntimeBootstrapModel
    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var connection: OpenAICompatibleConnectionModel
    @ObservedObject private var appleIntelligence: FoundationModelAvailabilityService
    @ObservedObject private var powerSource: PowerSourceMonitor
    @ObservedObject private var lowPowerMode: LowPowerModeMonitor
    @ObservedObject private var applications: ExternalApplicationMonitor
    @ObservedObject private var fields: ExternalFieldMonitor
    @State private var isPresented = false

    init(services: MenuPanelServices, dismiss: @escaping () -> Void) {
        self.services = services
        self.dismiss = dismiss
        // `@ObservedObject` watches one object each, so every service whose changes should redraw the
        // menu is listed; reading them through `services` alone would not subscribe.
        permissions = services.permissionManager
        runtime = services.runtimeModel
        settings = services.suggestionSettings
        connection = services.connectionModel
        appleIntelligence = services.appleIntelligence
        powerSource = services.powerSourceMonitor
        lowPowerMode = services.lowPowerModeMonitor
        applications = services.applicationMonitor
        fields = services.fieldMonitor
    }

    var body: some View {
        MenuPanelView(content: content, send: perform)
            // The view outlives each opening, so `onAppear` alone would run once and never again.
            .background(WindowVisibilityReader(isVisible: $isPresented))
            .onChange(of: isPresented) { _, isPresented in if isPresented { refresh() } }
    }

    /// These change outside Cotabby, with nothing to announce it.
    private func refresh() {
        permissions.refresh()
        runtime.refreshAvailableModels()
        appleIntelligence.refresh()
    }

    // MARK: - Reading

    private var content: MenuPanelContent {
        MenuPanelContent(
            // "Cotabby Dev" in the dev app, which can run beside the released one.
            appName: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Cotabby",
            version: Bundle.main.cotabbyShortVersion,
            status: MenuBarStatusResolver.resolve(services.statusInput),
            engine: enginePicker,
            model: modelPicker,
            length: lengthPicker,
            screenReading: screenReading,
            readsClipboard: settings.isClipboardContextEnabled,
            app: appSwitch
        )
    }

    private var appSwitch: MenuPanelContent.AppSwitch? {
        // Cotabby cannot work in terminals, so a switch there would do nothing. Ghostty has to be turned on in
        // Settings first, which explains that it takes pictures of the terminal.
        guard let app = applications.latestExternalApplication,
              !TerminalAppDetector.isTerminal(bundleIdentifier: app.bundleIdentifier),
              settings.suggestInGhostty || app.bundleIdentifier != TerminalAppDetector.ghosttyBundleIdentifier
        else { return nil }
        return .init(
            name: app.displayName,
            isOn: settings.suggests(inApplication: app.bundleIdentifier)
        )
    }

    private var screenReading: MenuPanelContent.ScreenReading {
        // The permission only matters once the user wants the screen read, so the switch comes first.
        if settings.isFastModeEnabled { return .off }
        return permissions.screenRecordingGranted ? .on : .needsPermission
    }

    private var enginePicker: MenuPanelContent.Picker {
        .init(
            value: settings.selectedEngine.displayLabel,
            selectedID: settings.selectedEngine.rawValue,
            choices: SuggestionEngineKind.allCases.map { engine in
                .init(
                    id: engine.rawValue,
                    title: SuggestionEngineSelectionPolicy.pickerLabel(
                        for: engine, foundationModelAvailable: appleIntelligence.isAvailable
                    ),
                    isAvailable: isSelectable(engine)
                )
            }
        )
    }

    private func isSelectable(_ engine: SuggestionEngineKind) -> Bool {
        SuggestionEngineSelectionPolicy.isSelectable(engine, foundationModelAvailable: appleIntelligence.isAvailable)
    }

    private var modelPicker: MenuPanelContent.Picker? {
        switch settings.selectedEngine {
        case .appleIntelligence:
            return nil
        case .llamaOpenSource:
            // With none installed, the status above already offers to get one.
            guard !runtime.availableModels.isEmpty else { return nil }
            let selected = runtime.availableModels.first { $0.filename == runtime.selectedModelFilename }
            let isLoading = if case .loading = runtime.state { true } else { false }
            return .init(
                value: selected?.displayName ?? "Choose…",
                selectedID: selected?.filename,
                choices: runtime.availableModels.map { .init(id: $0.filename, title: $0.displayName) },
                isEnabled: !isLoading
            )
        case .openAICompatible:
            let current = settings.openAICompatibleModelName
            var names = connection.models.map(\.id)
            // A name typed by hand may not be listed, and must still show as the one in use.
            if !current.isEmpty, !names.contains(current) { names.insert(current, at: 0) }
            guard !names.isEmpty else { return nil }
            return .init(
                value: current.isEmpty ? "Choose…" : current,
                selectedID: current.isEmpty ? nil : current,
                choices: names.map { .init(id: $0, title: $0) }
            )
        }
    }

    private static let customLengthID = "custom"

    private var lengthPicker: MenuPanelContent.Picker {
        let custom = SuggestionWordRange.clamped(
            low: settings.customWordCountLowWords, high: settings.customWordCountHighWords
        )
        let customTitle = "\(custom.lowWords)–\(custom.highWords) words"
        let presets = SuggestionWordCountPreset.allCases.map { preset in
            MenuPanelContent.Choice(
                id: preset.rawValue, title: preset.displayLabel.replacingOccurrences(of: "-", with: "–")
            )
        }
        let selectedID = settings.isUsingCustomWordCountRange
            ? Self.customLengthID : settings.selectedWordCountPreset.rawValue
        return .init(
            value: presets.first { $0.id == selectedID }?.title ?? customTitle,
            selectedID: selectedID,
            choices: presets + [.init(id: Self.customLengthID, title: "Custom (\(customTitle))")]
        )
    }

    // MARK: - Acting

    // One flat line per intent reads better than the same switch cut into pieces.
    // swiftlint:disable:next cyclomatic_complexity
    private func perform(_ intent: MenuPanelIntent, sourceFrame: CGRect?) {
        switch intent {
        case .perform(let action): perform(action, sourceFrame: sourceFrame)
        case .pause(let duration): settings.pauseSuggestions(for: duration)
        case .selectEngine(let id): SuggestionEngineKind(rawValue: id).map(selectEngine)
        case .selectModel(let id): selectModel(id)
        case .selectLength(let id):
            if id == Self.customLengthID {
                settings.selectLengthChoice(.custom)
            } else if let preset = SuggestionWordCountPreset(rawValue: id) {
                settings.selectLengthChoice(.preset(preset))
            }
        // The stored setting is the inverse, "fast mode", which reads nothing from the screen.
        case .setScreenReading(let isOn): settings.setFastModeEnabled(!isOn)
        case .allowScreenRecording: requestAccess(.screenRecording, sourceFrame: sourceFrame)
        case .setClipboardReading(let isOn): settings.setClipboardContextEnabled(isOn)
        case .setAppEnabled(let isOn): setCurrentAppEnabled(isOn)
        case .openSettings: openSettings(nil)
        case .checkForUpdates:
            dismiss()
            services.checkForUpdates()
        case .reportBug:
            dismiss()
            services.reportBug()
        case .quit: NSApplication.shared.terminate(nil)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func perform(_ action: MenuBarStatus.Action, sourceFrame: CGRect?) {
        switch action {
        case .turnOn, .resume: settings.enableCotabby()
        case .allowAccessibility, .fixAccessibility: requestAccess(.accessibility, sourceFrame: sourceFrame)
        case .chooseEngine: openSettings(.engine)
        case .getModel: openSettings(.downloadModels)
        case .retryModel: retryModel()
        case .retryEndpoint: retryEndpoint()
        case .setUpEndpoint: openSettings(.endpointProvider)
        case .openEndpointSettings: openSettings(.endpointStatus)
        case .openBatterySettings: openSettings(.lowPowerModeAutoDisable)
        case .openGhosttySettings: openSettings(.suggestInGhostty)
        case .turnOnInApp: setCurrentAppEnabled(true)
        case .turnOnInIntegratedTerminals: settings.setSuggestInIntegratedTerminals(true)
        // Never offered (`MenuActionPlacement`): nothing in the app can change a site rule yet.
        case .turnOnOnSite: break
        }
    }

    private func openSettings(_ item: SettingsItem?) {
        dismiss()
        services.openSettings(item)
    }

    private func requestAccess(_ permission: CotabbyPermissionKind, sourceFrame: CGRect?) {
        // Closed first: the helper has to be visible beside System Settings, not under the menu.
        dismiss()
        services.permissionGuidanceController.requestAccess(for: permission, sourceFrameInScreen: sourceFrame)
    }

    private func setCurrentAppEnabled(_ isOn: Bool) {
        guard let app = applications.latestExternalApplication else { return }
        if isOn {
            settings.removeDisabledApplication(bundleIdentifier: app.bundleIdentifier)
        } else {
            settings.disableApplication(bundleIdentifier: app.bundleIdentifier, displayName: app.displayName)
        }
    }

    private func retryModel() {
        guard let filename = runtime.selectedModelFilename ?? runtime.availableModels.first?.filename else { return }
        Task { await runtime.selectModel(filename) }
    }

    private func retryEndpoint() {
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        Task { await connector.retry() }
    }

    /// With power-based switching on, the engine and model belong to the current power source's profile.
    /// Setting them directly would be undone the next time the switcher runs.
    private func selectEngine(_ engine: SuggestionEngineKind) {
        guard isSelectable(engine) else { return }
        guard settings.isPowerBasedModelSwitchingEnabled else {
            settings.selectEngine(engine)
            return
        }
        switch engine {
        case .appleIntelligence: applyProfile(.appleIntelligence)
        case .llamaOpenSource: applyProfile(.llama(filename: runtime.selectedModelFilename ?? ""))
        case .openAICompatible:
            applyProfile(.openAICompatible(modelName: settings.openAICompatibleModelName))
            // The switcher skips an endpoint without a model. The user asked for this one, so select it and
            // let the status offer to set it up.
            if settings.openAICompatibleModelName.isEmpty { settings.selectEngine(engine) }
        }
    }

    private func selectModel(_ id: String) {
        let isEndpoint = settings.selectedEngine == .openAICompatible
        if settings.isPowerBasedModelSwitchingEnabled {
            applyProfile(isEndpoint ? .openAICompatible(modelName: id) : .llama(filename: id))
        } else if isEndpoint {
            settings.setOpenAICompatibleModelName(id)
        } else {
            Task { await runtime.selectModel(id) }
        }
    }

    private func applyProfile(_ profile: PowerProfile) {
        settings.setPowerProfile(profile, for: PowerSource(isPluggedIn: powerSource.isPluggedIn))
    }
}
