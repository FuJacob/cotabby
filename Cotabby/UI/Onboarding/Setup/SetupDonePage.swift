import SwiftUI

/// The last page: what else Cotabby does, and how the model's download is going. The window can close while
/// it downloads, because `ModelDownloadManager` outlives it.
struct SetupDonePage: View {
    @ObservedObject var model: SetupModel
    @ObservedObject private var settings: SuggestionSettingsModel

    init(model: SetupModel) {
        self.model = model
        settings = model.services.settings
    }

    var body: some View {
        SetupReadinessReader(model: model) { readiness in
            SetupDoneView(
                facts: SetupDoneFacts(
                    readiness: readiness,
                    download: model.downloadState,
                    modelName: model.modelTier?.title ?? model.chosenModel?.displayName ?? "Your model",
                    stoppedAt: model.lastDownloadProgress,
                    isMenuBarIconVisible: settings.isMenuBarIconVisible,
                    features: features
                ),
                retry: { model.retryDownload() },
                finish: { model.finish() }
            )
        }
    }

    private var features: [SetupDoneFeature] {
        SetupDoneFeature.available(
            typos: .init(
                suppressCompletionsOnTypo: settings.suppressCompletionsOnTypo,
                offerTypoCorrections: settings.offerTypoCorrections,
                automaticallyFixTypos: settings.automaticallyFixTypos
            ),
            checksEnglish: settings.isSpellingDictionaryEnabled(.english),
            hasEmoji: settings.isEmojiPickerEnabled,
            hasMacros: settings.isMacroExpansionEnabled,
            keys: settings.setupTryItKeys
        )
    }
}

/// The page itself, drawn from plain facts so tests can show it at any point of a download.
struct SetupDoneView: View {
    let facts: SetupDoneFacts
    let retry: () -> Void
    let finish: () -> Void

    var body: some View {
        SetupPageLayout(title: facts.title, message: Text(facts.line)) {
            if !facts.visibleFeatures.isEmpty {
                SetupSection {
                    ForEach(Array(facts.visibleFeatures.enumerated()), id: \.offset) { SetupDoneFeatureRow(feature: $1) }
                }
            }
            if hasModelRow { SetupSection { modelRow } }
        } footer: {
            VStack(spacing: 16) {
                HairlineDivider()
                HStack {
                    Spacer()
                    if facts.isBlockedByDownload {
                        Button("Close", action: finish).buttonStyle(.designQuiet)
                    } else {
                        Button(facts.finishTitle, action: finish)
                            .buttonStyle(.setupPrimary)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .frame(minHeight: 32)
            }
        }
    }

    /// The page's main button only when nothing works without the model.
    @ViewBuilder
    private func retryButton(reason: String) -> some View {
        let button = Button("Retry", action: retry)
            .help(reason)
            .accessibilityLabel("Retry the download")
            .accessibilityHint(reason)
        if facts.isBlockedByDownload {
            button.buttonStyle(.setupPrimary).keyboardShortcut(.defaultAction)
        } else {
            button.buttonStyle(.designPlain)
        }
    }

    private var hasModelRow: Bool { facts.hasFailedDownload || facts.downloadStatus != nil }

    private var modelRow: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.tight) {
            SetupRow(title: facts.hasFailedDownload ? facts.modelName : "Your model") {
                if let status = facts.downloadStatus {
                    Text(status)
                        .foregroundStyle(facts.hasFailedDownload ? DesignColor.attentionText : DesignColor.textSecondary)
                        .monospacedDigit()
                }
                if case .failed(let reason) = facts.download {
                    retryButton(reason: reason)
                } else if case .paused = facts.download {
                    Button("Resume", action: retry)
                        .buttonStyle(.designPlain)
                        .accessibilityLabel("Resume the download")
                }
            }
            if let fraction = facts.downloadFraction { SetupDownloadBar(progress: fraction) }
        }
    }
}

private struct SetupDoneFeatureRow: View {
    let feature: SetupDoneFeature

    var body: some View {
        switch feature {
        case .typo(let key):
            SetupRow(title: "Fix a typo, like recieve") {
                Text("receive").foregroundStyle(DesignColor.positive)
                if let key { DesignKeycap(label: key, isDimmed: true).accessibilityLabel("Press \(key)") }
            }
        case .emoji(let key):
            SetupRow(title: "Insert an emoji") {
                example(
                    key == nil ? ":smile:" : ":smile", key: key, gives: "😄",
                    spoken: "Type colon smile\(key.map { ", then press \($0)," } ?? " colon") for a smiling face"
                )
            }
        case .math(let key):
            SetupRow(title: "Do quick math") {
                example("/5+5=", key: key, gives: "10", spoken: "Type slash 5 plus 5 equals, then press \(key), for 10")
            }
        }
    }

    /// What to type, the key that inserts the result if one is needed, and the result.
    private func example(_ typed: String, key: String?, gives result: String, spoken: String) -> some View {
        HStack(spacing: DesignSpacing.small) {
            Text(typed)
            if let key { DesignKeycap(label: key, isDimmed: true) }
            Text("→ \(result)")
        }
        .foregroundStyle(DesignColor.textSecondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}
