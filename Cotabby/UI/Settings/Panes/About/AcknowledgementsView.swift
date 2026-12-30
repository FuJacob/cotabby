import SwiftUI

/// File overview:
/// Modal sheet preserving upstream attribution and the third-party packages Cotabby ships with. Each
/// row names the project, summarizes its role, and links to its repo. The intent
/// is attribution, not a full license dump; the GitHub repo carries the verbatim license texts.
struct AcknowledgementsView: View {
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Self.entries) { entry in
                        AcknowledgementRow(entry: entry)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Each project ships under its own license.").foregroundStyle(.secondary)
                        if let licenses = URL(string: Self.licenseTexts) {
                            Link("Read the license texts", destination: licenses)
                        }
                        if let notices = URL(string: Self.spellingNotices) {
                            Link("Spelling and dictionary notices", destination: notices)
                        }
                    }
                    .font(.caption)
                }
                .padding(20)
            }
        }
        .frame(width: 520, height: 460)
    }

    @ViewBuilder
    private var header: some View {
        HStack {
            Text("Acknowledgements")
                .font(.system(size: 15, weight: .semibold))
            Spacer(minLength: 0)
            Button("Done", action: onClose)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private static let licenseTexts =
        "https://github.com/FuJacob/cotabby/tree/main/Cotabby/Resources/ThirdPartyLicenses"
    /// SymSpell and the word lists, which that folder leaves to this file.
    private static let spellingNotices = "https://github.com/FuJacob/cotabby/blob/main/THIRD_PARTY_LICENSES.md"

    private static let entries: [AcknowledgementEntry] = [
        AcknowledgementEntry(
            name: "Cotabby",
            summary: "Cotabby was originally created by FuJacob "
                + "and developed with jam-cai, akramj13, and other contributors. "
                + "Includes contributions by McHamster and other contributors. "
                + "Distributed under AGPLv3, without warranty; redistribution is permitted under that license.",
            url: "https://github.com/FuJacob/cotabby"
        ),
        AcknowledgementEntry(
            name: "Cotabby’s license",
            summary: "The GNU Affero General Public License v3.0.",
            url: "https://github.com/FuJacob/cotabby/blob/main/LICENSE"
        ),
        AcknowledgementEntry(
            name: "Sparkle",
            summary: "Secure automatic updates for production builds of Cotabby.",
            url: "https://github.com/sparkle-project/Sparkle"
        ),
        AcknowledgementEntry(
            name: "LaunchAtLogin",
            summary: "Login-item integration for starting Cotabby with macOS.",
            url: "https://github.com/sindresorhus/LaunchAtLogin-Modern"
        ),
        AcknowledgementEntry(
            name: "llama.cpp",
            summary: "On-device inference engine for GGUF models on the Open Source path.",
            url: "https://github.com/ggml-org/llama.cpp"
        ),
        AcknowledgementEntry(
            name: "swift-log",
            summary: "Logging façade Cotabby uses across runtime, focus, and suggestion subsystems.",
            url: "https://github.com/apple/swift-log"
        ),
        AcknowledgementEntry(
            name: "SymSpell",
            summary: "Symmetric-delete spelling correction (MIT, by Wolf Garbe), ported to Swift for "
                + "inline autocorrect. Bundled language dictionaries derive from Google Books Ngram "
                + "data (CC BY 3.0) and licensed SCOWL/Hunspell word lists. See "
                + "THIRD_PARTY_LICENSES.md for the notices.",
            url: "https://github.com/wolfgarbe/SymSpell"
        ),
        AcknowledgementEntry(
            name: "CotabbyInference",
            summary: "Swift wrapper around llama.cpp that exposes the inference API Cotabby links against.",
            url: "https://github.com/FuJacob/cotabbyinference"
        ),
        AcknowledgementEntry(
            name: "Gabarito",
            summary: "Typeface for Cotabby's name and page titles, by Naipe Foundry (SIL Open Font License 1.1).",
            url: "https://github.com/naipefoundry/gabarito"
        )
    ]
}

private struct AcknowledgementEntry: Identifiable {
    let name: String
    let summary: String
    let url: String

    var id: String { name }
}

private struct AcknowledgementRow: View {
    let entry: AcknowledgementEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(entry.name)
                    .font(.system(size: 13, weight: .semibold))
                if let url = URL(string: entry.url) {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            Text(entry.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
