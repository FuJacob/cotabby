import SwiftUI

/// File overview:
/// One model that can be downloaded, in whatever state it is in. The recommended models and Hugging Face's
/// files both use it, so a download looks and works the same in either list.
struct ModelDownloadRow: View {
    let title: String
    /// What it is and how big, while nothing is wrong.
    let note: String
    let model: DownloadableRuntimeModel
    @ObservedObject var downloads: ModelDownloadManager

    var body: some View {
        let state = downloads.state(for: model)
        let words = ModelDownloadWords(title: title, note: note, state: state)
        VStack(alignment: .leading, spacing: 0) {
            EngineRow(title: words.title, note: words.note, isProblem: words.isProblem) { controls(state) }
            if state.isDownloading || state.isPaused { progress(state) }
        }
    }

    @ViewBuilder
    private func controls(_ state: ModelDownloadState) -> some View {
        if downloads.isModelInstalled(model), !state.isDownloading, !state.isPaused {
            EngineCheckLabel(text: "Downloaded")
        } else {
            switch state {
            case .idle:
                button("Download") { downloads.download(model) }
            case .downloading(let fraction):
                Text(fraction.map(EngineModelText.percent) ?? "Starting…").monospacedDigit()
                button("Pause", isQuiet: true) { downloads.pause(model) }
                cancelButton
            case .paused:
                button("Resume") { downloads.download(model) }
                cancelButton
            case .downloaded:
                EngineCheckLabel(text: "Downloaded")
            case .failed:
                button("Try again") { downloads.download(model) }
            }
        }
    }

    private var cancelButton: some View {
        button("Cancel", isQuiet: true) { downloads.cancel(model) }
    }

    @ViewBuilder
    private func button(_ name: String, isQuiet: Bool = false, action: @escaping () -> Void) -> some View {
        let button = Button(name, action: action).accessibilityLabel("\(name) \(title)")
        if isQuiet {
            button.buttonStyle(.designQuiet)
        } else {
            button.buttonStyle(.designPlain)
        }
    }

    @ViewBuilder
    private func progress(_ state: ModelDownloadState) -> some View {
        Group {
            if let fraction = state.progressFraction {
                ProgressView(value: fraction)
            } else if state.isPaused {
                // An empty bar that stands still, rather than one that looks busy.
                ProgressView(value: 0)
            } else {
                ProgressView()
            }
        }
        .progressViewStyle(.linear)
        .tint(state.isPaused ? DesignColor.controlOff : DesignColor.brand)
        .accessibilityLabel("Download of \(title)")
        .padding(.bottom, DesignSpacing.small)
    }
}

/// The words of a download row, apart from the view so each state is tested.
struct ModelDownloadWords: Equatable {
    let title: String
    let note: String
    let isProblem: Bool

    init(title: String, note: String, state: ModelDownloadState) {
        self.title = title
        switch state {
        case .failed(let message):
            self.note = "Download stopped. \(message)"
            isProblem = true
        case .paused(let fraction):
            let paused = fraction.map { "Paused at \(EngineModelText.percent($0))" } ?? "Paused"
            self.note = "\(paused), \(note)"
            isProblem = false
        case .idle, .downloading, .downloaded:
            self.note = note
            isProblem = false
        }
    }
}
