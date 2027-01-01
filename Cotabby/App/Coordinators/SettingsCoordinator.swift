import AppKit
import SwiftUI

/// File overview:
/// Owns Cotabby's settings window as a long-lived AppKit resource.
/// This lives in `App/` for the same reason as `WelcomeCoordinator`: window lifetime and activation
/// rules are application concerns, while SwiftUI only renders the content hosted inside the window.
///
/// In frontend terms, this is closer to a route/window controller than a pure view. The important
/// invariant is that the app only creates one settings window and reuses it when the user opens
/// Settings again from the menu.
@MainActor
final class SettingsCoordinator: NSObject, NSWindowDelegate {
    private let appUpdateManager: AppUpdateManager
    private let permissionManager: PermissionManager
    private let permissionGuidanceController: PermissionGuidanceController
    private let suggestionSettings: SuggestionSettingsModel
    private let openAICompatibleConnectionModel: OpenAICompatibleConnectionModel
    private let foundationModelAvailabilityService: FoundationModelAvailabilityService
    private let runtimeModel: RuntimeBootstrapModel
    private let modelDownloadManager: ModelDownloadManager
    private let huggingFaceSearchService: HuggingFaceSearchService
    private let performanceMetricsStore: PerformanceMetricsStore
    private let qualityMetricsStore: SuggestionQualityMetricsStore
    private let systemMetricsStore: SystemMetricsStore
    private let onShowWelcome: () -> Void
    private let clearEmojiHistory: () -> Void
    private let typingHistoryStore: TypingHistoryStore
    private let lowPowerModeMonitor: LowPowerModeMonitor
    private let powerSourceMonitor: PowerSourceMonitor
    private let usesNewInterface: Bool

    private var settingsWindowController: NSWindowController?
    /// Outlives the window, so an item can be requested before the window exists.
    private let navigation = SettingsNavigationModel()

    /// Whether this coordinator currently owns an open Settings window. This intentionally means
    /// "created and not closed" rather than `isVisible`: AppKit reports miniaturized windows as
    /// visible during reopen handling, and should be allowed to restore those normally.
    var isSettingsWindowOpen: Bool {
        settingsWindowController?.window != nil
    }

    init(
        appUpdateManager: AppUpdateManager,
        permissionManager: PermissionManager,
        permissionGuidanceController: PermissionGuidanceController,
        suggestionSettings: SuggestionSettingsModel,
        openAICompatibleConnectionModel: OpenAICompatibleConnectionModel,
        foundationModelAvailabilityService: FoundationModelAvailabilityService,
        runtimeModel: RuntimeBootstrapModel,
        modelDownloadManager: ModelDownloadManager,
        huggingFaceSearchService: HuggingFaceSearchService,
        performanceMetricsStore: PerformanceMetricsStore,
        qualityMetricsStore: SuggestionQualityMetricsStore,
        systemMetricsStore: SystemMetricsStore,
        onShowWelcome: @escaping () -> Void,
        clearEmojiHistory: @escaping () -> Void,
        typingHistoryStore: TypingHistoryStore,
        lowPowerModeMonitor: LowPowerModeMonitor,
        powerSourceMonitor: PowerSourceMonitor,
        usesNewInterface: Bool = NewInterfaceFlag.isEnabled
    ) {
        self.appUpdateManager = appUpdateManager
        self.permissionManager = permissionManager
        self.permissionGuidanceController = permissionGuidanceController
        self.suggestionSettings = suggestionSettings
        self.openAICompatibleConnectionModel = openAICompatibleConnectionModel
        self.foundationModelAvailabilityService = foundationModelAvailabilityService
        self.runtimeModel = runtimeModel
        self.modelDownloadManager = modelDownloadManager
        self.huggingFaceSearchService = huggingFaceSearchService
        self.performanceMetricsStore = performanceMetricsStore
        self.qualityMetricsStore = qualityMetricsStore
        self.systemMetricsStore = systemMetricsStore
        self.onShowWelcome = onShowWelcome
        self.clearEmojiHistory = clearEmojiHistory
        self.typingHistoryStore = typingHistoryStore
        self.lowPowerModeMonitor = lowPowerModeMonitor
        self.powerSourceMonitor = powerSourceMonitor
        self.usesNewInterface = usesNewInterface
    }

    /// Shows the settings window, reusing the existing instance if it is already open.
    /// Reusing one window avoids subtle state duplication and matches standard macOS settings
    /// behavior where there is a single shared preferences surface for the app.
    /// - Parameter item: a setting to open on and point out, wherever the window was before.
    func showSettings(revealing item: SettingsItem? = nil) {
        if let item { navigation.reveal(item) }
        if let window = settingsWindowController?.window {
            // A minimized window is still "open" (it keeps Cotabby in the Dock and switcher), so
            // restore it explicitly; `makeKeyAndOrderFront` alone leaves it in the Dock.
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            applyActivationPolicy()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let window = usesNewInterface ? makeRedesignedWindow() : makeCurrentWindow()
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.level = .normal
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self

        let windowController = NSWindowController(window: window)
        settingsWindowController = windowController

        // Promote before activating: an `.accessory` app is not in Command-Tab, and activation
        // requested while still `.accessory` does not give the app a Dock tile or switcher slot.
        applyActivationPolicy()
        NSApp.activate(ignoringOtherApps: true)
        windowController.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else {
            return
        }

        if closingWindow == settingsWindowController?.window {
            settingsWindowController = nil
            navigation.windowDidClose()
            // Drop back to a menu-bar-only app so the Dock tile and switcher entry disappear. The
            // status item, input monitor, and focus tracking are independent of activation policy.
            applyActivationPolicy()
        }
    }

    // MARK: - Windows

    /// The redesigned window has no title bar of its own: the sidebar runs up under the window's buttons.
    private func makeRedesignedWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: SettingsWindowView.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let hostingController = NSHostingController(
            rootView: SettingsWindowView(services: makeServices(), navigation: navigation)
        )
        // The window decides its size. Otherwise a page with little on it would shrink the window.
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        window.contentMinSize = SettingsWindowView.minimumSize
        window.setContentSize(SettingsWindowView.defaultSize)
        window.center()
        // Last, because restoring the frame the user left has to win over the default size.
        window.setFrameAutosaveName("CotabbyRedesignedSettingsWindow")
        return window
    }

    private func makeServices() -> SettingsServices {
        SettingsServices(
            status: CotabbyStatusServices(
                permissionManager: permissionManager,
                runtimeModel: runtimeModel,
                suggestionSettings: suggestionSettings,
                connectionModel: openAICompatibleConnectionModel,
                appleIntelligence: foundationModelAvailabilityService,
                lowPowerModeMonitor: lowPowerModeMonitor
            ),
            powerSourceMonitor: powerSourceMonitor,
            permissionGuidanceController: permissionGuidanceController,
            modelDownloadManager: modelDownloadManager,
            huggingFaceSearchService: huggingFaceSearchService,
            performanceMetricsStore: performanceMetricsStore,
            qualityMetricsStore: qualityMetricsStore,
            systemMetricsStore: systemMetricsStore,
            typingHistoryStore: typingHistoryStore,
            checkForUpdates: { [appUpdateManager] in appUpdateManager.checkForUpdates() },
            showWelcome: onShowWelcome,
            clearEmojiHistory: clearEmojiHistory,
            quit: { NSApplication.shared.terminate(nil) }
        )
    }

    /// The window released users have, until the redesign is switched on for everyone.
    private func makeCurrentWindow() -> NSWindow {
        let hostingController = NSHostingController(
            rootView: AnyView(
                SettingsContainerView(
                    appUpdateManager: appUpdateManager,
                    permissionManager: permissionManager,
                    permissionGuidanceController: permissionGuidanceController,
                    suggestionSettings: suggestionSettings,
                    openAICompatibleConnectionModel: openAICompatibleConnectionModel,
                    foundationModelAvailabilityService: foundationModelAvailabilityService,
                    runtimeModel: runtimeModel,
                    modelDownloadManager: modelDownloadManager,
                    huggingFaceSearchService: huggingFaceSearchService,
                    performanceMetricsStore: performanceMetricsStore,
                    qualityMetricsStore: qualityMetricsStore,
                    systemMetricsStore: systemMetricsStore,
                    onShowWelcome: onShowWelcome,
                    clearEmojiHistory: clearEmojiHistory,
                    typingHistoryStore: typingHistoryStore,
                    onQuit: { NSApplication.shared.terminate(nil) },
                    navigation: navigation
                )
            )
        )
        // Sized so the native split view opens with a readable sidebar, a comfortable grouped
        // detail form, and room for the Home pane's status-card row to breathe. The user can still
        // resize from here; the sidebar provides its own range.
        let initialFrame = CGRect(x: 0, y: 0, width: 1060, height: 720)
        let minSize = NSSize(width: 900, height: 560)
        // Bump the autosave name to reset everyone onto the current default instead of restoring
        // any narrower frame saved before the Home redesign.
        let autosaveName = "CotabbySettingsWindowV7"

        let window = NSWindow(
            contentRect: initialFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.center()
        window.minSize = minSize
        window.setFrameAutosaveName(autosaveName)
        window.contentViewController = hostingController
        return window
    }

    /// Syncs the process activation policy with whether Settings exists. `LSUIElement` makes
    /// Cotabby launch as `.accessory`; this is the only place that changes it at runtime.
    private func applyActivationPolicy() {
        let policy = SettingsActivationPolicy.policy(isSettingsWindowOpen: isSettingsWindowOpen)
        guard NSApp.activationPolicy() != policy else {
            return
        }
        NSApp.setActivationPolicy(policy)
    }
}
