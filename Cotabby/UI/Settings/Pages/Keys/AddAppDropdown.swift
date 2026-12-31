import AppKit
import Combine
import SwiftUI

/// File overview:
/// Adds an app to the table on Apps & Keys: one that is open right now, or any other through the file
/// picker. Adding changes nothing by itself: the app starts with suggestions as they were and the keys
/// used everywhere.
struct AddAppDropdown: View {
    @ObservedObject var settings: SuggestionSettingsModel
    @Binding var recording: KeyRecordingTarget?

    @State private var openApps: [ApplicationBundleMetadata] = []

    var body: some View {
        DesignDropdown(accessibilityName: "Add an app", value: "Add app") {
            let apps = AppRule.unlisted(openApps, in: settings.appRules)
            ForEach(apps, id: \.bundleIdentifier) { app in
                Button(InstalledApps.label(for: app, among: openApps)) { add([app]) }
            }
            if !apps.isEmpty { Divider() }
            Button("Choose from Applications…", action: choose)
        }
        .fixedSize()
        .onAppear { openApps = InstalledApps.running() }
        // Apps also open and quit in the background, without anyone leaving this window. Coming back to it
        // covers one that only moved in or out of the Dock.
        .onReceive(Self.changes) { _ in openApps = InstalledApps.running() }
    }

    private static let changes = Publishers.Merge3(
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification),
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification),
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    )

    private func add(_ apps: [ApplicationBundleMetadata]) {
        recording = nil
        // The picker can name any app, also this one, which has no use for a row.
        for app in apps where app.bundleIdentifier != Bundle.main.bundleIdentifier {
            settings.addPerAppShortcutApp(bundleIdentifier: app.bundleIdentifier, displayName: app.displayName)
        }
    }

    private func choose() {
        recording = nil
        // The recorder stops listening once the page is drawn again, and until then it would take the keys
        // typed in the picker. A run loop block, because a panel opened from the main queue holds up
        // everything else waiting there until it closes.
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                add(InstalledApps.choose(prompt: "Add", message: "Choose apps to add to the list."))
            }
        }
    }
}
