import SwiftUI

/// Chooses the model Open Source downloads. Choosing one starts the download, which goes on while the user
/// finishes setup, so Continue does not wait for it.
struct SetupModelPage: View {
    @ObservedObject var model: SetupModel
    @ObservedObject private var downloads: ModelDownloadManager
    private let stateOverride: ((OnboardingTemplate) -> ModelDownloadState)?

    /// `stateOverride` draws a download's state without one running, for tests.
    init(model: SetupModel, stateOverride: ((OnboardingTemplate) -> ModelDownloadState)? = nil) {
        self.model = model
        self.stateOverride = stateOverride
        downloads = model.services.downloads
    }

    var body: some View {
        SetupPageLayout(title: "Pick a model", message: Text("It downloads while you finish setting up.")) {
            SetupSection {
                ForEach(OnboardingTemplate.curatedTiers, id: \.self, content: row)
            }
        } footer: {
            SetupFooter(
                model: model, canContinue: canContinue,
                // Once a model is on its way there is nothing left to put off.
                setUpLater: setUpLater, onContinue: goOn
            )
        }
    }

    // MARK: - State

    /// Also recognizes a download that was already going when the window opened.
    private var selectedTier: OnboardingTemplate? {
        if let tier = model.modelTier { return tier }
        return OnboardingTemplate.curatedTiers.first {
            switch state(of: $0) {
            case .downloading, .paused, .failed: true
            case .idle, .downloaded: false
            }
        }
    }

    private var canContinue: Bool {
        guard let selectedTier else { return false }
        switch state(of: selectedTier) {
        case .downloading, .paused, .downloaded: return true
        case .idle, .failed: return false
        }
    }

    /// Not offered once the page can be finished.
    private var setUpLater: (() -> Void)? {
        if canContinue { return nil }
        return { model.setUpLater() }
    }

    private func state(of tier: OnboardingTemplate) -> ModelDownloadState {
        if let stateOverride { return stateOverride(tier) }
        return model.model(for: tier).map(downloads.state(for:)) ?? .idle
    }

    private func goOn() {
        // Going on with a download that was already running chooses it, so it is used once it is here.
        if model.modelTier == nil, let selectedTier, state(of: selectedTier).isDownloading {
            model.chooseModel(selectedTier)
        }
        model.goForward()
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(_ tier: OnboardingTemplate) -> some View {
        let isSelected = tier == selectedTier
        let state = state(of: tier)
        let availability = OnboardingTemplateRecommender.availability(
            for: tier, hardware: model.hardware, engine: .llamaOpenSource
        )
        let failure: String? = if isSelected, case .failed(let message) = state { message } else { nil }
        SetupChoiceRow(
            title: tier.title,
            note: failure.map { "Didn't download. \($0)" }
                ?? SetupCopy.modelNote(tier, model: model.model(for: tier), availability: availability),
            isNoteProblem: failure != nil, help: failure ?? "",
            isSelected: isSelected, isAvailable: !availability.isDisabled,
            choose: {
                // The chosen row has a button for whatever can be done, so a stray click does not resume it.
                if !isSelected { model.chooseModel(tier) }
            },
            accessory: { status(state, of: tier, isSelected: isSelected) }
        )
        if isSelected, state.isDownloading || state.isPaused {
            SetupDownloadBar(progress: state.progressFraction ?? 0)
        }
    }

    @ViewBuilder
    private func status(_ state: ModelDownloadState, of tier: OnboardingTemplate, isSelected: Bool) -> some View {
        switch state {
        case .downloaded:
            word("Downloaded")
        case .downloading(let progress) where isSelected:
            word(progress == nil ? "Starting download" : state.statusText)
        case .paused where isSelected:
            HStack(spacing: DesignSpacing.medium) {
                word("Paused")
                button("Resume", tier)
            }
        case .failed where isSelected:
            button("Retry", tier)
        case .idle where isSelected:
            // Its download was cancelled in Settings.
            button("Download", tier)
        case .idle, .downloading, .paused, .failed:
            EmptyView()
        }
    }

    private func word(_ text: String) -> some View {
        Text(text).monospacedDigit().foregroundStyle(DesignColor.textSecondary).fixedSize()
    }

    private func button(_ title: String, _ tier: OnboardingTemplate) -> some View {
        Button(title) { model.chooseModel(tier) }
            .buttonStyle(.designPlain)
            .fixedSize()
            .accessibilityLabel("\(title) \(tier.title)")
    }
}

/// How far a download is, here and on the last page. The row above says the same in words, so VoiceOver skips it.
struct SetupDownloadBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Capsule().fill(DesignColor.controlDisabled)
                Capsule().fill(DesignColor.brand).frame(width: area.size.width * min(max(progress, 0), 1))
            }
        }
        .frame(height: 3)
        .padding(.top, 6)
        .padding(.bottom, 5)
        .accessibilityHidden(true)
    }
}
