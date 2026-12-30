import SwiftUI

/// File overview:
/// Adds an app to the table on Apps & Keys. Adding changes nothing by itself: the app starts with
/// suggestions as they were and the keys used everywhere.
struct AddAppSheet: View {
    let settings: SuggestionSettingsModel
    /// Read once when the sheet opens. A list that changed as apps start and quit would move under the
    /// pointer.
    @State private var running: [ApplicationBundleMetadata]

    @Environment(\.dismiss) private var dismiss

    init(settings: SuggestionSettingsModel, running: [ApplicationBundleMetadata]? = nil) {
        self.settings = settings
        let listed = Set(settings.appRules.map(\.bundleIdentifier))
        let apps = running ?? InstalledApps.running()
        _running = State(initialValue: apps.filter { !listed.contains($0.bundleIdentifier) })
    }

    var body: some View {
        SettingsSheet(
            title: "Add an app",
            subtitle: "Then choose whether Cotabby suggests there, and which keys it uses.",
            closeTitle: "Cancel"
        ) {
            if !running.isEmpty {
                SettingsGroup(title: "Open right now") {
                    ForEach(running, id: \.bundleIdentifier) { app in
                        HStack(spacing: DesignSpacing.edge) {
                            AppIdentity(bundleIdentifier: app.bundleIdentifier, name: app.displayName)
                            Spacer(minLength: 0)
                            Button("Add") { add([app]) }
                                .buttonStyle(.designPlain)
                                .accessibilityLabel("Add \(app.displayName)")
                        }
                        .frame(minHeight: SettingsRowMetrics.height)
                    }
                }
            }
            HairlineDivider()
            SettingsSheetRow(name: "Something else", note: "Any app, also one that isn't open") {
                Button("Choose from Applications…") {
                    add(InstalledApps.choose(prompt: "Add", message: "Choose apps to add to the list."))
                }
                .buttonStyle(.designPlain)
            }
            .padding(.top, DesignSpacing.small)
        }
    }

    private func add(_ apps: [ApplicationBundleMetadata]) {
        guard !apps.isEmpty else { return }
        for app in apps {
            settings.addPerAppShortcutApp(bundleIdentifier: app.bundleIdentifier, displayName: app.displayName)
        }
        dismiss()
    }
}
