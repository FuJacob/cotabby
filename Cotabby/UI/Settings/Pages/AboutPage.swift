import AppKit
import SwiftUI

/// File overview:
/// Who made Cotabby, which version this is, and how to update or remove it. Deliberately short: support
/// and bug reports are in the sidebar, and the projects Cotabby is built with are in the license notices.
struct AboutPage: View {
    let services: SettingsServices

    @State private var isShowingNotices = false

    var body: some View {
        SettingsPageLayout(page: .about, sentence: [.plain("Made by "), .strong("Jacob Fu"), .plain(".")]) {
            Text("Thanks for using Cotabby")
        } groups: {
            SettingsGroup(title: "Cotabby", isFirst: true) {
                SettingsRow(item: .checkForUpdates, title: "Version \(version)") {
                    Button("Check for updates", action: services.checkForUpdates).buttonStyle(.designQuiet)
                }
                SettingsRow(item: .githubRepository) {
                    Button("GitHub") { CotabbyLinks.open(CotabbyLinks.repository) }
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("Source code on GitHub")
                }
                // Also where the app says it is AGPLv3 and comes without warranty, which that license
                // asks an app with a window to show. So this row has to stay.
                SettingsRow(item: .acknowledgements) {
                    Button("View") { isShowingNotices = true }
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("View open source licenses")
                }
                SettingsRow(item: .uninstall) {
                    if let dataFolder {
                        Button("Show data folder") { NSWorkspace.shared.activateFileViewerSelecting([dataFolder]) }
                            .buttonStyle(.designQuiet)
                    } else {
                        Text("No data saved yet")
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingNotices) {
            AcknowledgementsView { isShowingNotices = false }
        }
    }

    /// With the build number, which tells two builds of one version apart in a bug report.
    private var version: String {
        let version = Bundle.main.cotabbyShortVersion ?? "unknown"
        guard let build = Bundle.main.cotabbyBuildNumber, build != version else { return version }
        return "\(version) (\(build))"
    }

    /// Everything Cotabby saves besides its settings. Nil until there is something in it: the folder around
    /// it belongs to every other app, so opening that instead could get their data deleted.
    private var dataFolder: URL? {
        let folder = BundledRuntimeLocator.userRuntimeDirectoryURL().deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }
}
