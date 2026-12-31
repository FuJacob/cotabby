import LaunchAtLogin
import SwiftUI

/// File overview:
/// Home answers "is Cotabby working, and how is it set up?" in a status and one sentence, then holds the
/// few settings that belong to the app itself: starting it, its icon, its permissions and starting over.
struct HomePage: View {
    private let services: SettingsServices
    private let navigation: SettingsNavigationModel

    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var permissions: PermissionManager
    @ObservedObject private var runtime: RuntimeBootstrapModel
    @ObservedObject private var connection: OpenAICompatibleConnectionModel
    @ObservedObject private var appleIntelligence: FoundationModelAvailabilityService
    @ObservedObject private var lowPowerMode: LowPowerModeMonitor
    /// Only read to say truthfully what suggestions are made from.
    @ObservedObject private var typingHistory: TypingHistoryStore
    /// macOS owns this one, and its own Settings can change it, so it is read again whenever
    /// Cotabby comes to the front.
    @State private var opensAtLogin = LaunchAtLogin.isEnabled

    @State private var isConfirmingReset = false
    @State private var statusButtonFrame = CGRect.zero

    init(services: SettingsServices, navigation: SettingsNavigationModel) {
        self.services = services
        self.navigation = navigation
        settings = services.settings
        permissions = services.permissions
        runtime = services.runtime
        connection = services.connection
        appleIntelligence = services.appleIntelligence
        lowPowerMode = services.status.lowPowerModeMonitor
        typingHistory = services.typingHistoryStore
    }

    var body: some View {
        let status = MenuBarStatusResolver.resolve(services.status.everywhereInput)
        SettingsPageLayout(page: .home, sentence: HomeSentence.parts(for: status, services: services)) {
            statusSummary(status)
        } groups: {
            appGroup
            permissionsGroup
            helpGroup
            #if DEBUG
            SettingsGroup(title: "Development") {
                SettingsSwitchRow(
                    item: .developmentDebugOverlays,
                    isOn: settings.binding(\.showDevelopmentDebugOverlays) { $0.setShowDevelopmentDebugOverlays($1) }
                )
            }
            #endif
        }
        .confirmationDialog(
            "Reset all settings to their defaults?", isPresented: $isConfirmingReset, titleVisibility: .visible
        ) {
            Button("Reset All Settings", role: .destructive) { settings.resetToDefaults() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your permissions, Open at login and word count stay. This can't be undone.")
        }
    }

    // MARK: - Status

    @ViewBuilder
    private func statusSummary(_ status: MenuBarStatus) -> some View {
        Text(status.message)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
        if let action = status.action {
            let button = Button(action.title) { perform(action) }
                .background(ScreenFrameReader(frameInScreen: $statusButtonFrame))
            if status.tone == .needsAttention {
                button.buttonStyle(.designPrimary)
            } else {
                button.buttonStyle(.designPlain).padding(.trailing, DesignSpacing.tight)
            }
        }
    }

    /// The menu's actions, except that "open the settings" here only changes the page.
    private func perform(_ action: MenuBarStatus.Action) {
        switch action {
        case .turnOn, .resume: settings.enableCotabby()
        case .allowAccessibility, .fixAccessibility:
            services.permissionGuidanceController.requestAccess(
                for: .accessibility, sourceFrameInScreen: statusButtonFrame.isEmpty ? nil : statusButtonFrame
            )
        case .retryModel: services.status.retryModel()
        case .retryEndpoint: services.status.retryEndpoint()
        case .chooseEngine: navigation.reveal(.engine)
        case .getModel: navigation.reveal(.downloadModels)
        case .setUpEndpoint: navigation.reveal(.endpointProvider)
        case .openEndpointSettings: navigation.reveal(.endpointStatus)
        case .openBatterySettings: navigation.reveal(.lowPowerModeAutoDisable)
        // These are about one app or site, which Home never reports.
        case .openGhosttySettings, .turnOnInApp, .turnOnOnSite, .turnOnInIntegratedTerminals: break
        }
    }

    // MARK: - Groups

    private var appGroup: some View {
        SettingsGroup(title: "Cotabby", isFirst: true) {
            SettingsSwitchRow(
                item: .enableGlobally, isOn: settings.binding(\.isGloballyEnabled) { $0.setGloballyEnabled($1) }
            )
            SettingsSwitchRow(item: .openAtLogin, isOn: $opensAtLogin)
                .onChange(of: opensAtLogin) { _, isOn in
                    guard isOn != LaunchAtLogin.isEnabled else { return }
                    LaunchAtLogin.isEnabled = isOn
                    // macOS can refuse, and the switch should show what is true.
                    opensAtLogin = LaunchAtLogin.isEnabled
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    opensAtLogin = LaunchAtLogin.isEnabled
                }
            SettingsSwitchRow(
                item: .showMenuBarIcon,
                note: settings.isMenuBarIconVisible ? nil : "Open Cotabby again to get back here",
                isOn: settings.binding(\.isMenuBarIconVisible) { $0.setMenuBarIconVisible($1) }
            )
            if settings.isMenuBarIconVisible {
                SettingsSwitchRow(
                    item: .showWordCount, isNested: true,
                    isOn: settings.binding(\.isMenuBarWordCountVisible) { $0.setMenuBarWordCountVisible($1) }
                )
                if settings.isMenuBarWordCountVisible { wordCountPeriodRow }
            }
        }
    }

    private var wordCountPeriodRow: some View {
        let item = SettingsItem.wordCountPeriod
        return SettingsRow(item: item, isNested: true) {
            DesignDropdown(accessibilityName: item.row.title, value: settings.menuBarWordCountPeriod.displayLabel) {
                Picker(item.row.title, selection: settings.binding(\.menuBarWordCountPeriod) {
                    $0.setMenuBarWordCountPeriod($1)
                }) {
                    ForEach(MenuBarWordCountPeriod.allCases) { period in Text(period.displayLabel).tag(period) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }

    private var permissionsGroup: some View {
        SettingsGroup(title: "Permissions") {
            PermissionSettingsRow(
                item: .accessibility, permission: .accessibility, grant: permissions.accessibilityGrant,
                guidance: services.permissionGuidanceController
            )
            PermissionSettingsRow(
                item: .screenRecording, permission: .screenRecording,
                grant: permissions.screenRecordingGranted ? .full : .notGranted,
                guidance: services.permissionGuidanceController
            )
        }
    }

    private var helpGroup: some View {
        SettingsGroup(title: "Help") {
            SettingsRow(item: .onboarding) {
                Button("Open", action: services.showWelcome).buttonStyle(.designQuiet)
            }
            SettingsRow(item: .resetAllSettings) {
                Button("Reset…") { isConfirmingReset = true }.buttonStyle(.designQuiet)
            }
            HStack {
                Text("Quit Cotabby").font(DesignFont.body).foregroundStyle(DesignColor.text)
                Spacer(minLength: 0)
                Button("⌘Q", action: services.quit)
                    .buttonStyle(.designQuiet)
                    .keyboardShortcut("q")
                    .accessibilityLabel("Quit Cotabby")
            }
            .frame(minHeight: SettingsRowMetrics.height)
        }
    }
}

/// A permission, and the button that starts granting it.
private struct PermissionSettingsRow: View {
    let item: SettingsItem
    let permission: CotabbyPermissionKind
    let grant: AccessibilityGrant
    let guidance: PermissionGuidanceController

    @State private var buttonFrame = CGRect.zero

    var body: some View {
        SettingsRow(item: item) {
            switch grant {
            case .full:
                Text("Allowed").foregroundStyle(DesignColor.textSecondary)
            case .chosenAppsOnly:
                Text("Some apps only").foregroundStyle(DesignColor.attentionText)
                button("Fix")
            case .notGranted:
                button("Allow")
            }
        }
    }

    private func button(_ title: String) -> some View {
        Button(title) {
            guidance.requestAccess(for: permission, sourceFrameInScreen: buttonFrame.isEmpty ? nil : buttonFrame)
        }
        .buttonStyle(.designPlain)
        .background(ScreenFrameReader(frameInScreen: $buttonFrame))
        .accessibilityLabel("\(title) \(item.row.title)")
    }
}

/// The sentence on Home: how Cotabby is set up while it works, or why it does not.
enum HomeSentence {
    @MainActor
    static func parts(for status: MenuBarStatus, services: SettingsServices) -> [SettingsSentencePart] {
        let settings = services.settings
        if !settings.isGloballyEnabled { return [.plain("No suggestions anywhere until you turn it on.")] }
        if status.action == .getModel {
            return [.plain("Download a model to start, or choose "), .link("another engine", .engine), .plain(".")]
        }
        // An endpoint's own error can run to paragraphs; its settings show all of it.
        if status.tone == .needsAttention, let detail = status.detail { return [.plain(shortened(detail))] }
        let sources = ContextSources(
            settings: settings, history: services.typingHistoryStore,
            canReadScreen: services.permissions.screenRecordingGranted
        )
        return [
            // Paused or still loading, the setup is worth showing, but not as if it were happening.
            .plain(status.tone == .working ? "Suggesting " : "Normally suggests "), .link(settings.lengthPhrase, .suggestions),
            .plain(" in "), .link(settings.lookPhrase, .look),
            .plain(" with "), .link(services.status.writerPhrase, .engine),
            .plain(", from "), .link(sources.summary, .context), .plain(".")
        ]
    }

    static func shortened(_ detail: String, limit: Int = 160) -> String {
        guard detail.count > limit else { return detail }
        return detail.prefix(limit).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
