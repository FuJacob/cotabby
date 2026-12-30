import AppKit
import SwiftUI

/// File overview:
/// Who made Cotabby, what it is built with, and how to update or remove it.
struct AboutPage: View {
    let services: SettingsServices

    @State private var isShowingNotices = false

    private var version: String { Bundle.main.cotabbyShortVersion ?? "unknown" }

    var body: some View {
        SettingsPageLayout(
            page: .about, sentence: [.plain("Version "), .strong(version), .plain(". Free and open source.")]
        ) {
            Text("Thanks for using Cotabby")
        } groups: {
            SettingsGroup(title: "Cotabby", isFirst: true) {
                SettingsRow(item: .checkForUpdates, title: "Version \(version)", note: buildNote) {
                    Button("Check for updates", action: services.checkForUpdates).buttonStyle(.designQuiet)
                }
                SettingsRow(item: .support) { link("Ko-fi", CotabbyLinks.support, "Support Cotabby on Ko-fi") }
                SettingsRow(item: .githubRepository) { link("GitHub", CotabbyLinks.repository, "Source code on GitHub") }
                SettingsRow(item: .wiki) { link("Open", CotabbyLinks.contributorGuide, "Open the contributor guide") }
                CreditRow(name: "License", note: "Free to use, change and share, without warranty") {
                    link("AGPLv3", CotabbyLinks.license, "Read the AGPLv3 license")
                }
            }
            SettingsGroup(title: "Made by") {
                CreditRow(name: "FuJacob", note: "Created Cotabby") {
                    link("GitHub", "https://github.com/FuJacob", "FuJacob on GitHub")
                }
                CreditRow(name: "jam-cai, akramj13, McHamster and other contributors") {
                    link("See everyone", CotabbyLinks.contributors, "See everyone who contributed")
                }
            }
            SettingsGroup(title: "Built with") {
                ForEach(Credit.all) { credit in
                    CreditRow(name: credit.name, note: credit.use) {
                        link("GitHub", credit.address, "\(credit.name) on GitHub")
                    }
                }
                SettingsRow(item: .acknowledgements) {
                    Button("View") { isShowingNotices = true }
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("View license notices")
                }
            }
            SettingsGroup(title: "Uninstall") {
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

    /// The build number is what a bug report needs, but only when it says more than the version.
    private var buildNote: String? {
        guard let build = Bundle.main.cotabbyBuildNumber, build != Bundle.main.cotabbyShortVersion else { return nil }
        return "Build \(build)"
    }

    private func link(_ title: String, _ address: String, _ accessibilityLabel: String) -> some View {
        Button(title) { CotabbyLinks.open(address) }
            .buttonStyle(.designQuiet)
            .accessibilityLabel(accessibilityLabel)
    }

    /// Everything Cotabby saves besides its settings. Nil until there is something in it: the folder around
    /// it belongs to every other app, so opening that instead could get their data deleted.
    private var dataFolder: URL? {
        let folder = BundledRuntimeLocator.userRuntimeDirectoryURL().deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }
}

private struct CreditRow<Control: View>: View {
    let name: String
    var note: String?
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: DesignSpacing.edge) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(DesignFont.body).foregroundStyle(DesignColor.text)
                if let note {
                    Text(note).font(DesignFont.caption).foregroundStyle(DesignColor.textSecondary)
                }
            }
            .padding(.vertical, 5)
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: SettingsRowMetrics.height)
    }
}

/// An open source project Cotabby ships with. The full notices are in `AcknowledgementsView`.
private struct Credit: Identifiable {
    let name: String
    let use: String
    let address: String

    var id: String { name }

    static let all = [
        Credit(name: "llama.cpp", use: "Runs models on your Mac", address: "https://github.com/ggml-org/llama.cpp"),
        Credit(name: "CotabbyInference", use: "Connects Cotabby to llama.cpp", address: "https://github.com/FuJacob/cotabbyinference"),
        Credit(name: "SymSpell", use: "Spelling fixes, by Wolf Garbe", address: "https://github.com/wolfgarbe/SymSpell"),
        Credit(name: "Sparkle", use: "Updates", address: "https://github.com/sparkle-project/Sparkle"),
        Credit(name: "LaunchAtLogin", use: "Opens Cotabby at login", address: "https://github.com/sindresorhus/LaunchAtLogin-Modern"),
        Credit(name: "swift-log", use: "Logging", address: "https://github.com/apple/swift-log"),
        Credit(name: "Gabarito", use: "The typeface of this page's title", address: "https://github.com/naipefoundry/gabarito")
    ]
}
