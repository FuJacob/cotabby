import AppKit
import Combine
import SwiftUI

/// File overview:
/// Owns Cotabby's menu bar icon and the panel that opens from it.
///
/// SwiftUI's `MenuBarExtra` could provide both, but the window it creates belongs to macOS: it draws its
/// own rounded backing around ours, a double outline that changed with each macOS release. Owning the
/// window means there is only one surface. In return this class handles what the system did: placing
/// the panel, and closing it on a click elsewhere, on Escape, or on a change of app, Space or display
/// setup.
///
/// `AppDelegate` owns the single instance for the life of the app.
@MainActor
final class MenuPanelController: NSObject {
    private let services: MenuPanelServices
    private let coordinator: SuggestionCoordinator
    private let statusItem: NSStatusItem
    private let attentionDot = AttentionDotView()
    private(set) lazy var panel: NSPanel = makePanel()
    private var clickMonitors: [Any] = []
    /// When the click that last closed the menu was pressed. The same click can also press the icon.
    private var closingClickTime: TimeInterval?
    /// Where the menu hangs from while it is open. Fixed at opening: a menu bar that hides itself, as in
    /// full screen, takes the icon off screen while the menu is still in use.
    private var anchor: Anchor?
    private var cancellables = Set<AnyCancellable>()

    /// The clicks the icon answers itself, by opening or closing the menu.
    private static let iconClicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]

    struct Anchor {
        let icon: CGRect
        /// The visible frame of the icon's screen.
        let visibleFrame: CGRect
    }

    init(services: MenuPanelServices, coordinator: SuggestionCoordinator) {
        self.services = services
        self.coordinator = coordinator
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        // Lets macOS remember where the user dragged the icon.
        statusItem.autosaveName = Self.iconName
        // Command-dragging the icon off the menu bar hides it, the same as the switch in Settings.
        statusItem.behavior = .removalAllowed
        configureButton()
        observeIcon()
        observeReasonsToClose()
    }

    // MARK: - Icon

    /// The name macOS saves the icon's position under.
    private static let iconName = "CotabbyMenu"

    /// macOS puts a new icon to the left of all the others. On a full menu bar that is behind the notch,
    /// where nobody can see or click it, so Cotabby asks for a place near the clock instead.
    ///
    /// The key is the one AppKit itself saves a dragged icon's position under. It is not documented; if
    /// macOS ever ignores it, the icon only goes back to the left end. It is written once, so an icon the
    /// user has moved stays where they put it. Call it before creating the controller, which adds the icon.
    static func setStartingPosition(in defaults: UserDefaults = .standard) {
        let key = "NSStatusItem Preferred Position \(iconName)"
        guard defaults.object(forKey: key) == nil else { return }
        // Points from the right edge of the screen, well clear of the notch on the smallest MacBook.
        defaults.set(260, forKey: key)
    }

    /// Whether the user can get to the icon. `isVisible` stays true for an icon macOS has hidden behind
    /// the notch.
    var isIconReachable: Bool {
        guard statusItem.isVisible else { return false }
        guard let icon = iconFrame, let window = statusItem.button?.window else { return true }
        return !MenuBarRecoveryPolicy.isHiddenByNotch(
            icon: icon,
            isWindowVisible: window.occlusionState.contains(.visible),
            rightOfNotch: window.screen?.auxiliaryTopRightArea
        )
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        let image = NSImage(named: "MenuBarCatIcon")
        image?.isTemplate = true
        // The cat is taller than it is wide, so a square size would stretch it.
        if let image, image.size.height > 0 {
            image.size = NSSize(width: 18 * image.size.width / image.size.height, height: 18)
        }
        button.image = image
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        button.target = self
        button.action = #selector(togglePanel)
        // Menus open on press, not release.
        button.sendAction(on: Self.iconClicks)

        attentionDot.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(attentionDot)
        NSLayoutConstraint.activate([
            attentionDot.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 15),
            attentionDot.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: 6),
            attentionDot.widthAnchor.constraint(equalToConstant: 6),
            attentionDot.heightAnchor.constraint(equalToConstant: 6)
        ])
    }

    /// `objectWillChange` fires before the new value is stored, so the icon is redrawn on the next pass
    /// of the main queue. The throttle folds bursts together, since settings publish many values at once.
    private func observeIcon() {
        Publishers.MergeMany(
            services.suggestionSettings.objectWillChange.eraseToAnyPublisher(),
            services.permissionManager.objectWillChange.eraseToAnyPublisher(),
            services.runtimeModel.objectWillChange.eraseToAnyPublisher(),
            services.connectionModel.objectWillChange.eraseToAnyPublisher(),
            services.appleIntelligence.objectWillChange.eraseToAnyPublisher(),
            services.lowPowerModeMonitor.objectWillChange.eraseToAnyPublisher(),
            services.applicationMonitor.objectWillChange.eraseToAnyPublisher(),
            services.fieldMonitor.objectWillChange.eraseToAnyPublisher(),
            coordinator.$totalTabAcceptedWordCount.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            // Midnight resets today's count alone, so it needs its own redraw.
            coordinator.$todayTabAcceptedWordCount.removeDuplicates().map { _ in () }.eraseToAnyPublisher()
        )
        .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self] in self?.updateIcon() }
        .store(in: &cancellables)
        updateIcon()

        statusItem.publisher(for: \.isVisible)
            .dropFirst()
            .filter { !$0 }
            .sink { [weak self] _ in
                // The menu hangs from the icon, so it goes too.
                self?.close()
                self?.services.suggestionSettings.setMenuBarIconVisible(false)
            }
            .store(in: &cancellables)
    }

    private func updateIcon() {
        let settings = services.suggestionSettings
        statusItem.isVisible = settings.isMenuBarIconVisible
        guard let button = statusItem.button else { return }

        let input = services.statusInput
        let status = MenuBarStatusResolver.resolve(input)
        let state = MenuBarIconState(status: status, input: input)
        button.alphaValue = state == .resting ? 0.45 : 1
        attentionDot.isHidden = state != .needsAttention
        let wordCount = settings.isMenuBarWordCountVisible
            ? WordCountFormatter.compactLabel(for: settings.menuBarWordCountPeriod.displayedCount(
                today: coordinator.todayTabAcceptedWordCount, allTime: coordinator.totalTabAcceptedWordCount
            )) : nil
        button.title = wordCount ?? ""
        // This label replaces the title for VoiceOver, so it has to include the count.
        let label = state.accessibilityLabel(for: status, input: input)
        button.setAccessibilityLabel(wordCount.map { "\(label), words accepted: \($0)" } ?? label)
    }

    // MARK: - Panel

    @objc private func togglePanel() {
        // This very click already closed the menu, so it must not open it again.
        if let click = NSApp.currentEvent, isMouseDown(click),
           Self.isSamePress(click.timestamp, closingClickTime) { return }
        if panel.isVisible {
            close()
        } else if let anchor = clickedAnchor() {
            open(at: anchor)
        }
    }

    func open(at anchor: Anchor) {
        self.anchor = anchor
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.setFrame(panel.frame, display: false)
        // The panel does not activate Cotabby, so the user's app stays in front and keeps its field;
        // being key is only what lets Escape, Tab and the shortcuts reach the menu.
        panel.makeKeyAndOrderFront(nil)
        // The button clears its highlight when the mouse is released, after this returns.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            statusItem.button?.highlight(panel.isVisible)
        }
        startWatchingClicks()
    }

    func close() {
        guard panel.isVisible else { return }
        stopWatchingClicks()
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
    }

    private func makePanel() -> MenuPanelWindow {
        let root = MenuPanelContainer(services: services) { [weak self] in self?.close() }
            .clipShape(RoundedRectangle(cornerRadius: DesignRadius.panel, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DesignRadius.panel, style: .continuous)
                    .strokeBorder(DesignColor.edge, lineWidth: 1)
            }
        let host = NSHostingController(rootView: root)
        // The window follows the menu's size, which changes with the status and the rows shown.
        host.sizingOptions = .preferredContentSize

        let panel = MenuPanelWindow(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        panel.contentViewController = host
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // macOS draws the shadow around whatever is not transparent, so it follows the rounded corners.
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.setAccessibilityLabel("Cotabby")
        panel.onCancel = { [weak self] in self?.close() }
        panel.placement = { [weak self] size in self?.panelFrame(for: size) }
        return panel
    }

    private func panelFrame(for size: CGSize) -> CGRect? {
        anchor.map { MenuPanelPlacement.frame(size: size, icon: $0.icon, visibleFrame: $0.visibleFrame) }
    }

    private func isMouseDown(_ event: NSEvent) -> Bool {
        [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
    }

    /// macOS may deliver one click to the monitor and the icon as two events. Both carry the time of the
    /// press itself, however late they arrive, so clicks waiting in line are still told apart. The
    /// allowance is far shorter than anyone needs to move to the icon and press again.
    static func isSamePress(_ time: TimeInterval, _ other: TimeInterval?) -> Bool {
        guard let other else { return false }
        // `magnitude` rather than `abs`, which Xcode 26.3 finds ambiguous here because C++ adds its own.
        return (time - other).magnitude < 0.05
    }

    /// Every display has its own copy of the icon, but the app is only told about one. The pointer says
    /// which was clicked. VoiceOver presses the button without the pointer, which may then be over
    /// another app's icon, so it is only believed after a real click.
    private func clickedAnchor() -> Anchor? {
        guard let icon = iconFrame else { return nil }
        let isClick = NSApp.currentEvent.map(isMouseDown) ?? false
        let screens = NSScreen.screens
        guard let place = MenuPanelPlacement.iconPlace(
            icon: icon,
            click: isClick ? NSEvent.mouseLocation : nil,
            screens: screens.map(\.frame),
            menuBarHeight: max(icon.height, NSStatusBar.system.thickness)
        ) else { return NSScreen.main.map { Anchor(icon: icon, visibleFrame: $0.visibleFrame) } }
        return Anchor(icon: place.icon, visibleFrame: screens[place.screenIndex].visibleFrame)
    }

    private var iconFrame: CGRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    // MARK: - Closing

    private func startWatchingClicks() {
        stopWatchingClicks()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Clicks in other apps arrive at the global monitor, clicks in Cotabby's own windows at the
        // local one. A dropdown opened from the menu tracks its own clicks and reaches neither.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            self?.closeUnlessIconAnswers(event)
        }) { clickMonitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            if let self, event.window !== self.panel { self.closeUnlessIconAnswers(event) }
            return event
        }) { clickMonitors.append(monitor) }
    }

    private func stopWatchingClicks() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
    }

    /// A click on the icon also runs `togglePanel`, which does the closing, except for a middle click,
    /// which the icon ignores. Only the icon's position now counts: in full screen it leaves with the menu bar, and a click where it was is a click elsewhere.
    /// A click on another display's copy closes here, and is remembered for `togglePanel` to ignore.
    private func closeUnlessIconAnswers(_ click: NSEvent) {
        let iconAnswers = Self.iconClicks.contains(NSEvent.EventTypeMask(type: click.type))
        if iconAnswers, iconFrame?.contains(Self.screenLocation(of: click)) == true { return }
        // Only a click the icon also answers can reach `togglePanel` a second time.
        closingClickTime = iconAnswers ? click.timestamp : nil
        close()
    }

    /// Where the click landed. `NSEvent.mouseLocation` is where the pointer is now, and it can have moved
    /// onto or off the icon since. An event without a window already carries screen coordinates.
    static func screenLocation(of click: NSEvent) -> CGPoint {
        click.window?.convertPoint(toScreen: click.locationInWindow) ?? click.locationInWindow
    }

    private func observeReasonsToClose() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.close() }
                .store(in: &cancellables)
        }
        // A display was added, removed, moved or resized, so the place the menu hangs from is out of date.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.close() }
            .store(in: &cancellables)
    }
}

/// Borderless windows refuse the keyboard by default; the menu needs it for Escape, Tab and shortcuts.
private final class MenuPanelWindow: NSPanel {
    var onCancel: (() -> Void)?
    /// Where the window belongs at a given size.
    var placement: ((CGSize) -> CGRect?)?

    /// Every resize comes through here, including those the hosted view makes as the menu's rows change.
    /// Deciding the position in the same step is what keeps the menu attached to its icon; moving the
    /// window after a resize loses to the frame AppKit is still applying.
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(placement?(frameRect.size) ?? frameRect, display: flag)
        invalidateShadow()
    }

    override var canBecomeKey: Bool { true }

    /// AppKit sends this for Escape and for Command-Period.
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// The amber dot on the icon. A view of its own because the cat is a template image, which macOS
/// recolors as a whole to suit the menu bar.
private final class AttentionDotView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(DesignColor.attention).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    /// Clicks go to the button underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
