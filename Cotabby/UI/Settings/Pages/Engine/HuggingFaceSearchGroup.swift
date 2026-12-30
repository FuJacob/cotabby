import SwiftUI

/// File overview:
/// Searching Hugging Face inside the model browser: a field, the repositories found, and the files of the
/// one that is open. A search is sent only when the user presses Return or Search. The last group in its
/// sheet, so a long list of results pushes nothing else out of reach.
struct HuggingFaceSearchGroup: View {
    @ObservedObject var service: HuggingFaceSearchService
    @ObservedObject var downloads: ModelDownloadManager

    var body: some View {
        SettingsGroup(title: SettingsItem.huggingFaceBrowser.row.title) {
            EngineInputField(
                accessibilityName: "Search Hugging Face", prompt: "Search for a model, like gemma",
                text: $service.searchQuery, actionTitle: "Search", onClear: service.reset, onSubmit: service.search
            )
            EngineNote(text: "Your search is sent to huggingface.co.")
            results
        }
        // The service outlives this sheet, and an old search should not greet the next visit.
        .onDisappear(perform: service.reset)
    }

    @ViewBuilder
    private var results: some View {
        switch service.searchState {
        case .idle:
            EmptyView()
        case .searching:
            EngineNote(text: "Searching…")
        case .noResults:
            EngineNote(text: "No models found. Try a shorter name.")
        case .failed(let message):
            EngineRow(title: "Couldn't search", note: message, isProblem: true) {
                Button("Try again", action: service.search).buttonStyle(.designPlain)
            }
        case .results(let models, _):
            EngineNote(text: "Most downloaded first")
            ForEach(models) { model in
                repository(model)
                if service.selectedRepoId == model.id {
                    files(of: model.id).padding(.leading, SettingsRowMetrics.nestedInset)
                }
            }
            if service.hasMoreResults {
                Button(service.isLoadingMore ? "Loading…" : "Show more", action: service.loadMore)
                    .buttonStyle(.designQuiet)
                    .disabled(service.isLoadingMore)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func repository(_ model: HFModelSearchResult) -> some View {
        let isOpen = service.selectedRepoId == model.id
        let downloadCount = EngineModelText.compactCount(model.downloads)
        let likes = EngineModelText.compactCount(model.likes)
        return Button {
            if isOpen { service.collapseDetail() } else { service.fetchFiles(for: model.id) }
        } label: {
            EngineRow(title: model.id) {
                HStack(spacing: DesignSpacing.tight) {
                    Image(systemName: "arrow.down.to.line")
                    Text(downloadCount)
                }
                HStack(spacing: DesignSpacing.tight) {
                    Image(systemName: "heart")
                    Text(likes)
                }
                Image(systemName: isOpen ? "chevron.down" : "chevron.right").frame(width: 12)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(model.id), \(downloadCount) downloads, \(likes) likes")
        .accessibilityValue(isOpen ? "Open" : "Closed")
    }

    @ViewBuilder
    private func files(of repository: String) -> some View {
        switch service.detailState {
        case .loading:
            EngineNote(text: "Getting the files…")
        case .failed(_, let message):
            EngineRow(title: "Couldn't get the files", note: message, isProblem: true) {
                Button("Try again") { service.fetchFiles(for: repository) }.buttonStyle(.designPlain)
            }
        case .loaded(let loaded, let files) where loaded == repository:
            if files.isEmpty { EngineNote(text: "This one has no files Cotabby can use.") }
            ForEach(files) { file in fileRow(file, repository: repository) }
        case .idle, .loaded:
            EmptyView()
        }
    }

    /// A file that cannot be downloaded stays in the list with the reason, so nothing seems to be missing.
    @ViewBuilder
    private func fileRow(_ file: HFRepoFile, repository: String) -> some View {
        switch HuggingFaceSearchService.downloadOffer(for: file, repoId: repository) {
        case .available(let model):
            ModelDownloadRow(title: file.path, note: file.sizeLabel, model: model, downloads: downloads)
        case .unavailable(let reason):
            EngineRow(title: file.path, note: "\(file.sizeLabel). \(reason)", isDimmed: true) { EmptyView() }
        }
    }
}
