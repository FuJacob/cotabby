import SwiftUI

/// File overview:
/// "Get more models": what is on this Mac, what Cotabby recommends, files the user already has, and a
/// search of Hugging Face. Nothing is downloaded or searched until a button here is pressed. Downloads
/// belong to `ModelDownloadManager`, so they go on after this is closed.
struct ModelBrowserSheet: View {
    let services: SettingsServices
    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var runtime: RuntimeBootstrapModel
    @ObservedObject private var downloads: ModelDownloadManager
    let diskUse: EngineDiskUse

    @State private var modelToDelete: RuntimeModelOption?

    init(services: SettingsServices, diskUse: EngineDiskUse) {
        self.services = services
        self.diskUse = diskUse
        settings = services.settings
        runtime = services.runtime
        downloads = services.modelDownloadManager
    }

    var body: some View {
        SettingsSheet(title: "Models", contentHeight: 440) {
            installedGroup
            recommendedGroup
            filesGroup
            HuggingFaceSearchGroup(service: services.huggingFaceSearchService, downloads: downloads)
        }
        .alert(
            "Delete \(modelToDelete?.displayName ?? "model")?",
            isPresented: Binding(get: { modelToDelete != nil }, set: { if !$0 { modelToDelete = nil } }),
            presenting: modelToDelete
        ) { model in
            Button("Delete", role: .destructive) { EngineModelActions.delete(model, services: services) }
            Button("Cancel", role: .cancel) {}
        } message: { model in
            Text(deleteMessage(model))
        }
    }

    // MARK: - On this Mac

    private var installedGroup: some View {
        SettingsGroup(title: "On this Mac", isFirst: true) {
            if runtime.availableModels.isEmpty {
                EngineNote(text: "No models yet. Download one below to use Open Source.")
            }
            ForEach(runtime.availableModels) { model in installedRow(model) }
            if settings.isPowerBasedModelSwitchingEnabled, !runtime.availableModels.isEmpty {
                EngineNote(text: "Your battery settings choose which model is used.")
            }
            if let free = diskUse.freeLabel { EngineNote(text: free) }
        }
    }

    private func installedRow(_ model: RuntimeModelOption) -> some View {
        EngineRow(title: model.displayName, note: installedNote(model)) {
            if model.filename == runtime.selectedModelFilename {
                EngineCheckLabel(text: "In use")
            } else {
                if !settings.isPowerBasedModelSwitchingEnabled {
                    Button("Use") { EngineModelActions.use(model.filename, services: services) }
                        .buttonStyle(.designPlain)
                        .accessibilityLabel("Use \(model.displayName)")
                }
                // Cotabby deletes only from its own folder, never from LM Studio's.
                if downloads.canDeleteModel(filename: model.filename) {
                    Button("Delete…") { modelToDelete = model }
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("Delete \(model.displayName)")
                }
            }
        }
    }

    private func installedNote(_ model: RuntimeModelOption) -> String {
        // The list has a model's real place, so a model folder that is a link has to be followed too.
        let folder = URL(fileURLWithPath: downloads.modelsDirectoryPath).resolvingSymlinksInPath().path
        let isOwn = model.url.resolvingSymlinksInPath().path.hasPrefix(folder + "/")
        return EngineModelText.note(
            isOwn ? EngineModelText.tagline(model.filename) : "From LM Studio",
            diskUse.size(model.filename),
            // The real file behind Cotabby's own name for it.
            model.displayName == model.filename ? nil : model.filename
        )
    }

    private func deleteMessage(_ model: RuntimeModelOption) -> String {
        let freed = diskUse.size(model.filename).map { "This frees \($0). " } ?? ""
        let isBuiltIn = downloads.models.contains { $0.filename == model.filename }
        return freed + (isBuiltIn ? "You can download it again." : "This can't be undone.")
    }

    // MARK: - More

    private var recommendedGroup: some View {
        let offered = downloads.models.filter { downloads.state(for: $0) != .downloaded }
        return SettingsGroup(title: "Recommended") {
            if offered.isEmpty { EngineNote(text: "You have every recommended model.") }
            ForEach(offered) { model in
                ModelDownloadRow(
                    title: model.displayName,
                    note: EngineModelText.note(
                        EngineModelText.tagline(model.filename), EngineModelText.approximateSize(model), model.filename
                    ),
                    model: model, downloads: downloads
                )
            }
        }
    }

    private var filesGroup: some View {
        SettingsGroup(title: "Your own files") {
            EngineRow(title: "Add model files from this Mac", note: "Copies .gguf files into the model folder") {
                Button("Choose files…") {
                    downloads.importModel()
                    EngineModelActions.refresh(services)
                }
                .buttonStyle(.designPlain)
            }
            EngineRow(title: SettingsItem.modelsFolder.row.title) {
                Button("Refresh") { EngineModelActions.refresh(services) }
                    .buttonStyle(.designQuiet)
                    .accessibilityLabel("Look for models again")
                Button("Open", action: downloads.openModelsDirectory)
                    .buttonStyle(.designQuiet)
                    .accessibilityLabel("Open model folder")
            }
        }
    }
}
