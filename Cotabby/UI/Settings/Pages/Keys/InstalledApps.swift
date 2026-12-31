import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// File overview:
/// Names, icons and pickers for apps on this Mac. Settings store only bundle identifiers, which stay the
/// same when an app moves or updates, so the rest is looked up when it is drawn.
enum InstalledApps {
    static func icon(for bundleIdentifier: String) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return NSWorkspace.shared.icon(for: .applicationBundle)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    static func name(for bundleIdentifier: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return bundleIdentifier
        }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// An open panel can name any app, also one that is not running or closes when it loses focus.
    static func choose(prompt: String, message: String) -> [ApplicationBundleMetadata] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = prompt
        panel.message = message
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.compactMap { ApplicationBundleMetadata(appURL: $0) }
    }

    /// The apps in the Dock right now, without Cotabby.
    static func running() -> [ApplicationBundleMetadata] {
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app -> ApplicationBundleMetadata? in
                guard let identifier = app.bundleIdentifier, !identifier.isEmpty else { return nil }
                return ApplicationBundleMetadata(
                    bundleIdentifier: identifier, displayName: app.localizedName ?? identifier
                )
            }
        return sortedOnce(apps)
    }

    /// Its name, and where another app in the list has the same one, also the identifier that tells them apart.
    static func label(for app: ApplicationBundleMetadata, among apps: [ApplicationBundleMetadata]) -> String {
        let isShared = apps.contains {
            $0.bundleIdentifier != app.bundleIdentifier
                && $0.displayName.localizedCaseInsensitiveCompare(app.displayName) == .orderedSame
        }
        return isShared ? "\(app.displayName) (\(app.bundleIdentifier))" : app.displayName
    }

    /// Each app once, by name.
    static func sortedOnce(_ apps: [ApplicationBundleMetadata]) -> [ApplicationBundleMetadata] {
        var seen: Set<String> = []
        return apps
            .filter { seen.insert($0.bundleIdentifier).inserted }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}

/// An app's icon and name, as every list of apps shows them.
struct AppIdentity: View {
    let bundleIdentifier: String
    let name: String

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: InstalledApps.icon(for: bundleIdentifier))
                .resizable()
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text(name)
                .font(DesignFont.body)
                .foregroundStyle(DesignColor.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        // Tells two apps with the same name apart.
        .help(bundleIdentifier)
    }
}
