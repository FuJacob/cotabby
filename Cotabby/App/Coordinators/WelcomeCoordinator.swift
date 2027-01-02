import AppKit
import SwiftUI

/// File overview:
/// Owns the first-run welcome experience. This type persists whether onboarding has already been
/// shown and manages the one compact AppKit window that hosts the SwiftUI welcome wizard.
///
/// We keep this in `App/` instead of `UI/` because it owns lifecycle and persistence, not just
/// rendering. In React terms, this is a tiny controller/store plus a window host.
@MainActor
final class WelcomeCoordinator: NSObject, NSWindowDelegate {
    private let permissionManager: PermissionManager
    private let permissionGuidanceController: PermissionGuidanceController
    private let runtimeModel: RuntimeBootstrapModel
    private let modelDownloadManager: ModelDownloadManager
    private let suggestionSettings: SuggestionSettingsModel
    private let foundationModelAvailabilityService: FoundationModelAvailabilityService
    /// Shared with Settings so a server connected during onboarding shows as connected there too.
    private let openAICompatibleConnectionModel: OpenAICompatibleConnectionModel
    private let powerSourceMonitor: PowerSourceMonitor
    private let userDefaults: UserDefaults

    private var welcomeWindowController: NSWindowController?
    /// Kept with the setup window, to tell it when that window closes.
    private var setupModel: SetupModel?
    private var permissionReminderWindowController: NSWindowController?

    init(
        permissionManager: PermissionManager,
        permissionGuidanceController: PermissionGuidanceController,
        runtimeModel: RuntimeBootstrapModel,
        modelDownloadManager: ModelDownloadManager,
        suggestionSettings: SuggestionSettingsModel,
        foundationModelAvailabilityService: FoundationModelAvailabilityService,
        openAICompatibleConnectionModel: OpenAICompatibleConnectionModel,
        powerSourceMonitor: PowerSourceMonitor,
        userDefaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        self.permissionGuidanceController = permissionGuidanceController
        self.runtimeModel = runtimeModel
        self.modelDownloadManager = modelDownloadManager
        self.suggestionSettings = suggestionSettings
        self.foundationModelAvailabilityService = foundationModelAvailabilityService
        self.openAICompatibleConnectionModel = openAICompatibleConnectionModel
        self.powerSourceMonitor = powerSourceMonitor
        self.userDefaults = userDefaults
    }

    /// Read fresh on every use rather than cached: UserDefaults is the source of truth, and the
    /// wizard's own callbacks rewrite it while a window is open.
    private var progress: OnboardingProgress {
        OnboardingProgress.load(from: userDefaults)
    }

    /// Presents the welcome wizard if the user has not completed the current onboarding version.
    ///
    /// Completion is stamped when the user finishes the wizard (taps "Start Using Cotabby"), not
    /// when the window first appears. So if the user closes the window mid-flow, or macOS forces a
    /// relaunch to apply a permission, the wizard reappears on next launch at the step they reached.
    func presentIfNeeded() {
        guard !progress.isCompleted else {
            return
        }

        showWelcome()
    }

    /// Shows just the permission step when the user completed onboarding previously but one or
    /// more required permissions are now missing (e.g., after a permission-prompted restart, or
    /// if the user later revoked a permission in System Settings).
    func presentPermissionReminderIfNeeded() {
        guard progress.isCompleted,
              !permissionManager.requiredPermissionsGranted,
              permissionReminderWindowController == nil
        else {
            return
        }

        showPermissionReminder()
    }

    /// Manual entry point for reopening the welcome screen later from the menu.
    func showWelcome() {
        if let window = welcomeWindowController?.window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        showSetup()
    }

    /// Setup wins when both are open, because it covers the permission too.
    private var openWindowController: NSWindowController? {
        welcomeWindowController ?? permissionReminderWindowController
    }

    /// Whether the setup window or the permission reminder exists and has not been closed.
    var isWindowOpen: Bool {
        openWindowController != nil
    }

    /// For when the user opens Cotabby again. It never opens a window that is not there.
    func bringWindowForward() {
        openWindowController.map(present)
    }

    /// Every step is the same size, so this window is never resized.
    private func showSetup() {
        let model = SetupModel(
            services: .init(
                permissions: permissionManager, guidance: permissionGuidanceController, runtime: runtimeModel,
                downloads: modelDownloadManager, settings: suggestionSettings,
                appleIntelligence: foundationModelAvailabilityService, connection: openAICompatibleConnectionModel,
                powerSource: powerSourceMonitor
            ),
            startingAt: .resuming(
                progress.resumeStep, hasRequiredPermissions: permissionManager.requiredPermissionsGranted
            ),
            interruptedAt: .resuming(progress.resumeStep, hasRequiredPermissions: true),
            isReturningUser: progress.isReturningUser,
            onStepChange: { [weak self] in self?.recordProgress(reaching: $0) },
            onFinish: { [weak self] in self?.completeOnboarding() }
        )
        let windowController = makeOnboardingWindowController(
            title: "Welcome to Cotabby",
            contentSize: SetupWindowView.size,
            contentViewController: NSHostingController(rootView: SetupWindowView(model: model))
        )
        welcomeWindowController = windowController
        setupModel = model
        present(windowController)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else {
            return
        }

        // Either window can have the drag-helper guidance overlay anchored to one of its buttons,
        // so it must not outlive the window it points into.
        if closingWindow == welcomeWindowController?.window {
            permissionGuidanceController.dismiss()
            welcomeWindowController = nil
            setupModel?.windowClosed()
            setupModel = nil
        } else if closingWindow == permissionReminderWindowController?.window {
            permissionGuidanceController.dismiss()
            permissionReminderWindowController = nil
        }
    }

    /// Both onboarding surfaces share one window recipe: chromeless (hidden title over a
    /// full-size content view) so the SwiftUI backdrop reads edge to edge, draggable from anywhere
    /// because there is no visible title bar to grab, and kept alive after close because the
    /// coordinator, not AppKit, decides when its controller is released.
    private func makeOnboardingWindowController(
        title: String,
        contentSize: NSSize,
        contentViewController: NSViewController
    ) -> NSWindowController {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .normal
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        window.contentViewController = contentViewController
        return NSWindowController(window: window)
    }

    /// Cotabby is a menu bar (accessory) app, so it has to activate itself before a window it
    /// opens can become key; otherwise the window appears behind whatever app the user was in.
    private func present(_ windowController: NSWindowController) {
        NSApp.activate(ignoringOtherApps: true)
        windowController.showWindow(nil)
        windowController.window?.makeKeyAndOrderFront(nil)
    }

    /// Called when the user completes the full onboarding wizard ("Start Using Cotabby"). This is
    /// the only thing that clears the gate: closing the window mid-flow leaves the stored progress
    /// unchanged, so the wizard returns on next launch.
    private func completeOnboarding() {
        let current = progress
        current.completing().save(to: userDefaults, replacing: current)
        permissionGuidanceController.dismiss()
        welcomeWindowController?.close()
    }

    private func recordProgress(reaching step: WelcomeStep) {
        let current = progress
        current.reaching(step).save(to: userDefaults, replacing: current)
    }

    private func showPermissionReminder() {
        let reminder = NSHostingController(rootView: SetupPermissionReminder(
            permissions: permissionManager, guidance: permissionGuidanceController,
            settings: suggestionSettings,
            onDismiss: { [weak self] in self?.dismissPermissionReminder() }
        ))
        let windowController = makeOnboardingWindowController(
            title: "Cotabby Permissions", contentSize: reminder.view.fittingSize, contentViewController: reminder
        )
        permissionReminderWindowController = windowController
        present(windowController)
    }

    private func dismissPermissionReminder() {
        permissionGuidanceController.dismiss()
        permissionReminderWindowController?.close()
    }
}
