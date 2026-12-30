import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// File overview:
/// Everything about typing history: whether it is used, whether it grows, where it never records,
/// importing and deleting. `TypingHistoryStore` owns the preferences and the encrypted file, and only
/// touches the file or the Keychain when one of these buttons is pressed.
struct TypingHistorySheet: View {
    @ObservedObject var store: TypingHistoryStore

    @State private var isConfirmingDelete = false

    var body: some View {
        SettingsSheet(title: "Typing history", subtitle: SettingsItem.typingHistory.row.help) {
            switches
            excludedApps
            savedEntries
        }
        .confirmationDialog("Delete all typing history?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button(TypingHistoryWording.deleteButton(count: store.recordCount), role: .destructive) { store.deleteAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This removes everything recorded and imported, its encryption key, and any diagnostic logs. "
                    + "It can't be undone."
            )
        }
    }

    @ViewBuilder
    private var switches: some View {
        SettingsSheetSwitchRow(
            name: "Learn from what I've typed",
            note: "Never sent to an endpoint",
            help: "Only Apple Intelligence and models on this Mac use it.",
            isOn: Binding(get: { store.preferences.isUsingHistory }, set: { store.setUsingHistory($0) })
        )
        SettingsSheetSwitchRow(
            name: "Record what I type",
            note: "Encrypted on this Mac",
            help: "Saves the text of fields where Cotabby is active.",
            isOn: Binding(get: { store.preferences.isRecording }, set: { store.setRecording($0) })
        )
        // Recording into a history that did not open would overwrite it.
        .disabled(store.status != .ready)
        .padding(.bottom, DesignSpacing.small)
    }

    private var excludedApps: some View {
        SettingsGroup(title: "Never record in") {
            ForEach(store.preferences.excludedBundleIdentifiers, id: \.self) { identifier in
                let name = InstalledApps.name(for: identifier)
                HStack(spacing: DesignSpacing.edge) {
                    AppIdentity(bundleIdentifier: identifier, name: name)
                    Spacer(minLength: 0)
                    Button("Remove") { store.setExcluded(identifier, excluded: false) }
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("Remove \(name)")
                }
                .frame(minHeight: SettingsRowMetrics.height)
            }
            Button("Add app…", action: chooseAppsToExclude).buttonStyle(.designQuiet)
            SettingsSheetNote(
                text: "Password fields, password managers, terminals and apps you turn off are never recorded."
            )
        }
    }

    private var savedEntries: some View {
        SettingsGroup(title: "Saved") {
            SettingsSheetRow(
                name: "Import from Cotypist", note: TypingHistoryWording.importNote(store.importState)
            ) {
                Button("Choose file…", action: chooseExport)
                    .buttonStyle(.designQuiet)
                    .disabled(!store.canImport)
                    .opacity(store.canImport ? 1 : 0.5)
                    .accessibilityLabel("Choose a Cotypist export to import")
            }
            SettingsSheetRow(
                name: TypingHistoryWording.entries(status: store.status, count: store.recordCount),
                note: TypingHistoryWording.problem(status: store.status, deletionError: store.deletionError),
                noteNeedsAttention: true
            ) {
                Button("Delete all…") { isConfirmingDelete = true }
                    .buttonStyle(.designQuiet)
                    .disabled(!store.canDeleteAll)
                    .opacity(store.canDeleteAll ? 1 : 0.5)
                    .accessibilityLabel("Delete all typing history")
            }
        }
    }

    private func chooseAppsToExclude() {
        let apps = InstalledApps.choose(prompt: "Add", message: "Choose apps where typing is never recorded.")
        for app in apps { store.setExcluded(app.bundleIdentifier, excluded: true) }
    }

    private func chooseExport() {
        let panel = NSOpenPanel()
        panel.title = "Import from Cotypist"
        panel.message = "Choose user_inputs.json from your Cotypist export."
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await store.importCotypistExport(from: url) }
    }
}
