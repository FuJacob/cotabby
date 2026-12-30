import SwiftUI

/// Searchable HuggingFace GGUF model browser embedded in the Engine & Model pane's Open Source
/// section. Users search for repos, drill into one to see available GGUF quantizations, and
/// download directly into Cotabby's model directory via the existing ModelDownloadManager.
struct HuggingFaceModelBrowserView: View {
    @ObservedObject var searchService: HuggingFaceSearchService
    @ObservedObject var modelDownloadManager: ModelDownloadManager

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup("Browse HuggingFace", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                searchBar
                searchResultsContent
            }
            .padding(.top, 4)
        }
        .onChange(of: isExpanded) { _, expanded in
            if !expanded {
                searchService.reset()
            }
        }
    }

    @ViewBuilder
    private var searchBar: some View {
        HStack(spacing: 8) {
            TextField("Search GGUF models…", text: $searchService.searchQuery)
                .textFieldStyle(.roundedBorder)
                .onSubmit { searchService.search() }

            Button("Search") { searchService.search() }
                .disabled(searchService.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @ViewBuilder
    private var searchResultsContent: some View {
        switch searchService.searchState {
        case .idle:
            EmptyView()

        case .searching:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Searching…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .noResults:
            Text("No GGUF models found.")
                .font(.caption)
                .foregroundStyle(.secondary)

        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)

        case .results(let models, _):
            ForEach(models) { model in
                VStack(alignment: .leading, spacing: 0) {
                    HFSearchResultRow(
                        model: model,
                        isSelected: isRepoSelected(model.id),
                        onSelect: {
                            if isRepoSelected(model.id) {
                                searchService.collapseDetail()
                            } else {
                                searchService.fetchFiles(for: model.id)
                            }
                        }
                    )
                    inlineDetailContent(for: model.id)
                }
            }

            if searchService.hasMoreResults {
                Button {
                    searchService.loadMore()
                } label: {
                    if searchService.isLoadingMore {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading…")
                                .font(.caption)
                        }
                    } else {
                        Text("Load More")
                            .font(.caption)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(searchService.isLoadingMore)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private func inlineDetailContent(for repoId: String) -> some View {
        if isRepoSelected(repoId) {
            switch searchService.detailState {
            case .loading:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading files…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 16)
                .padding(.top, 4)

            case .failed(_, let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.leading, 16)
                    .padding(.top, 4)

            case .loaded(let loadedRepoId, let ggufFiles) where loadedRepoId == repoId:
                VStack(alignment: .leading, spacing: 6) {
                    if ggufFiles.isEmpty {
                        Text("No GGUF files found in this repository.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(ggufFiles) { file in
                        switch HuggingFaceSearchService.downloadOffer(for: file, repoId: repoId) {
                        case .available(let model):
                            HFFileRow(
                                file: file,
                                state: modelDownloadManager.state(for: model),
                                isInstalled: modelDownloadManager.isModelInstalled(model),
                                onDownload: {
                                    modelDownloadManager.download(model)
                                },
                                onPause: {
                                    modelDownloadManager.pause(model)
                                },
                                onCancel: {
                                    modelDownloadManager.cancel(model)
                                }
                            )
                        case .unavailable(let reason):
                            HFUnavailableFileRow(file: file, reason: reason)
                        }
                    }
                }
                .padding(.leading, 16)
                .padding(.top, 4)

            default:
                EmptyView()
            }
        }
    }

    private func isRepoSelected(_ repoId: String) -> Bool {
        searchService.selectedRepoId == repoId
    }
}

private struct HFSearchResultRow: View {
    let model: HFModelSearchResult
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.id)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Label(formattedDownloads, systemImage: "arrow.down.circle")
                        Label("\(model.likes)", systemImage: "heart")
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Image(systemName: isSelected ? "chevron.down" : "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.08) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var formattedDownloads: String {
        if model.downloads >= 1_000_000 {
            return String(format: "%.1fM", Double(model.downloads) / 1_000_000)
        } else if model.downloads >= 1_000 {
            return String(format: "%.1fK", Double(model.downloads) / 1_000)
        }
        return "\(model.downloads)"
    }
}

/// A listed GGUF that Cotabby refuses to download: it has no checksum to verify against, or its
/// filename would put third-party bytes under a built-in model's name. It has no action, only the
/// reason, so the refusal is visible rather than a silently missing row.
private struct HFUnavailableFileRow: View {
    let file: HFRepoFile
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(file.path)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text(detailText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.quaternary.opacity(0.3))
        )
    }

    private var detailText: String {
        "\(file.sizeLabel) • \(reason)"
    }
}

private struct HFFileRow: View {
    let file: HFRepoFile
    let state: ModelDownloadState
    let isInstalled: Bool
    let onDownload: () -> Void
    let onPause: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.path)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)

                    Text(fileDetailText)
                        .font(.system(size: 11))
                        .foregroundStyle(fileDetailColor)
                }

                Spacer(minLength: 0)

                ModelDownloadActionButton(
                    state: state,
                    isInstalled: isInstalled,
                    onDownload: onDownload,
                    onPause: onPause,
                    onCancel: onCancel
                )
            }

            if state.isDownloading || state.isPaused {
                ModelDownloadProgressBar(state: state)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.quaternary.opacity(0.3))
        )
    }

    private var fileDetailText: String {
        switch state {
        case .downloading, .paused, .failed:
            return "\(file.sizeLabel) • \(state.statusText)"
        case .idle, .downloaded:
            return file.sizeLabel
        }
    }

    private var fileDetailColor: Color {
        if case .failed = state {
            return .red
        }
        return .secondary
    }
}
