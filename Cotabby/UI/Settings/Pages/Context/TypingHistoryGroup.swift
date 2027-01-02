import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// File overview:
/// Typing history on the Context page: whether it is used and, once it is, whether it grows, where it
/// never records, importing and deleting. `TypingHistoryStore` owns the preferences and the encrypted
/// file, and only touches the file or the Keychain when one of these controls is used.
struct TypingHistoryGroup: View {
    @ObservedObject var store: TypingHistoryStore

    @State private var isConfirmingDelete = false
    /// An import was started since the page was opened, so its result is news here.
    @State private var hasImported = false

    var body: some View {
        SettingsGroup(title: "What you've typed before") {
            SettingsSwitchRow(
                item: .typingHistory, isOn: Binding(get: { store.preferences.isUsingHistory }, set: { store.turn(on: $0) })
            )
            // The catalog has one item for all of typing history, so these rows bring their own words.
            VStack(alignment: .leading, spacing: 0) {
                if store.showsOptions {
                    recording
                    excludedApps
                }
                if store.showsImport(startedHere: hasImported) { importing }
                if store.showsSavedEntries { savedEntries }
            }
            .padding(.leading, SettingsRowMetrics.nestedInset)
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

    private var recording: some View {
        SettingsSheetSwitchRow(
            name: "Record what I type",
            note: "Saves the text of fields where Cotabby is active",
            help: "Password fields, password managers, terminals and apps you turn off are never recorded.",
            isOn: Binding(get: { store.preferences.isRecording }, set: { store.setRecording($0) })
        )
        // Recording into a history that did not open would overwrite it.
        .disabled(store.status != .ready)
    }

    @ViewBuilder
    private var excludedApps: some View {
        SettingsSheetRow(name: "Never record in") {
            Button("Add app", action: chooseAppsToExclude).buttonStyle(.designQuiet)
        }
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
            .padding(.leading, SettingsRowMetrics.nestedInset)
        }
    }

    private var importing: some View {
        SettingsSheetRow(name: "Import from Cotypist", note: TypingHistoryWording.importNote(store.importState)) {
            // With typing history off, the row is only there to say how the import went.
            if store.showsOptions {
                Button("Choose file", action: chooseExport)
                    .buttonStyle(.designQuiet)
                    .disabled(!store.canImport)
                    .opacity(store.canImport ? 1 : 0.5)
                    .accessibilityLabel("Choose a Cotypist export to import")
            }
        }
    }

    private var savedEntries: some View {
        SettingsSheetRow(
            name: TypingHistoryWording.entries(status: store.status, count: store.recordCount),
            note: TypingHistoryWording.problem(status: store.status, deletionError: store.deletionError),
            noteNeedsAttention: true
        ) {
            Button("Delete all") { isConfirmingDelete = true }
                .buttonStyle(.designQuiet)
                .disabled(!store.canDeleteAll)
                .opacity(store.canDeleteAll ? 1 : 0.5)
                .accessibilityLabel("Delete all typing history")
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
        hasImported = true
        Task { await store.importCotypistExport(from: url) }
    }
}

extension TypingHistoryStore {
    /// Suggestions use the history. One that cannot be opened is not read, whatever the switch says.
    var isRead: Bool {
        if case .unavailable = status { return false }
        return preferences.isUsingHistory
    }

    /// The page's one switch. Off also stops recording, whose own switch goes away with it. On starts
    /// nothing but reading: keeping what someone types is a choice they make by itself.
    func turn(on isOn: Bool) {
        setUsingHistory(isOn)
        if !isOn { setRecording(false) }
    }

    /// Settings saved by an older version can record without using the history, and that must not go on unseen.
    var showsOptions: Bool { preferences.isUsingHistory || preferences.isRecording }

    /// An import goes on when typing history is turned off, so how it went has to stay in sight, until the
    /// page is left.
    func showsImport(startedHere: Bool) -> Bool {
        showsOptions || importState == .importing || (startedHere && importState != .idle)
    }

    /// Turning typing history off keeps what was saved, so what is there, and the way to delete it, stay.
    var showsSavedEntries: Bool {
        showsOptions || recordCount > 0
            || TypingHistoryWording.problem(status: status, deletionError: deletionError) != nil
    }
}
