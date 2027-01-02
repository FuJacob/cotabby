import Combine
import Foundation

/// File overview:
/// The words and small rules for models on this Mac: what each is good at, how much space they take, and
/// what a download is doing. Shared by the Engine page and its model browser.
enum EngineModelText {
    /// What a built-in model is good at. Nil for a file the user added.
    static func tagline(_ filename: String) -> String? {
        switch RuntimeModelCatalog.displayName(for: filename) {
        case "tabby-2-nano": return "Fast and light"
        case "tabby-2-mini": return "Balanced for daily writing"
        case "tabby-2-base": return "Writes better"
        case "tabby-2-pro": return "Writes best"
        default: return nil
        }
    }

    /// "Fast and light, 0.8 GB"
    static func note(_ parts: String?...) -> String {
        parts.compactMap { $0 }.joined(separator: ", ")
    }

    static func approximateSize(_ model: DownloadableRuntimeModel) -> String {
        String(format: "%.1f GB", model.approximateSizeInGigabytes)
    }

    /// "Writes best, 5.0 GB, model.gguf", and how it suits this Mac's memory when it may not run well.
    /// Setup's own rules decide, so a model gets the same warning in both places. A model setup doesn't offer
    /// (tabby-2-mini) has no rule, and gets no warning.
    static func offerNote(_ model: DownloadableRuntimeModel, hardware: HardwareCapability) -> String {
        let about = note(tagline(model.filename), approximateSize(model), model.filename)
        let tier = OnboardingTemplate.allCases.first { $0.openSourceModelFilename == model.filename }
        let memory = tier.flatMap {
            SetupCopy.memoryNote(OnboardingTemplateRecommender.availability(
                for: $0, hardware: hardware, engine: .llamaOpenSource
            ))
        }
        return memory.map { "\(about). \($0)" } ?? about
    }

    /// The runtime's own sentences name a model the row above already names, so the row says less.
    static func status(_ state: RuntimeBootstrapState) -> String {
        switch state {
        case .idle: return "Loads when needed"
        case .loading: return "Loading…"
        case .ready: return "Loaded"
        case .failed: return "Couldn't load"
        }
    }

    /// "1.2M", as Hugging Face itself writes it.
    static func compactCount(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1_000 { return String(format: "%.1fK", Double(count) / 1_000) }
        return "\(count)"
    }

    static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }
}

/// Room taken by models, and room left. Only looks up sizes; it never opens a model.
struct EngineDiskUse: Equatable {
    /// Bytes for each model file, by filename.
    private(set) var sizes: [String: Int64] = [:]
    private(set) var free: Int64?

    static func measure(_ models: [RuntimeModelOption], directoryPath: String) -> Self {
        var use = Self()
        for model in models {
            // A model can be a link to a file elsewhere, whose own size would be a few bytes.
            let file = model.url.resolvingSymlinksInPath()
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { continue }
            use.sizes[model.filename] = Int64(size)
        }
        use.free = freeSpace(directoryPath)
        return use
    }

    /// The folder is made with the first download, so until then its nearest existing parent answers.
    private static func freeSpace(_ path: String) -> Int64? {
        var folder = URL(fileURLWithPath: path, isDirectory: true)
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" {
            folder.deleteLastPathComponent()
        }
        let key = URLResourceKey.volumeAvailableCapacityForImportantUsageKey
        return (try? folder.resourceValues(forKeys: [key]))?.volumeAvailableCapacityForImportantUsage
    }

    func size(_ filename: String) -> String? { sizes[filename].map(Self.label) }

    /// "3 models, 5.1 GB"
    var downloaded: String {
        guard !sizes.isEmpty else { return "None yet" }
        let count = sizes.count == 1 ? "1 model" : "\(sizes.count) models"
        return "\(count), \(Self.label(sizes.values.reduce(0, +)))"
    }

    var freeLabel: String? { free.map { "\(Self.label($0)) free on this Mac" } }

    static func label(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

/// Measures after every look for models, not only when the list changes: a file can be replaced under
/// the same name, and other files come and go on the disk. The Engine page owns one.
@MainActor
final class EngineDiskUseMonitor: ObservableObject {
    @Published private(set) var use = EngineDiskUse()
    private var modelScans: AnyCancellable?

    init(runtime: RuntimeBootstrapModel, directoryPath: String) {
        // Published on every look, also when it finds the same models, and once right away.
        modelScans = runtime.$availableModels.sink { [weak self] models in
            self?.use = .measure(models, directoryPath: directoryPath)
        }
    }

    /// Avoids the isolated-deinit crash on macOS 14, like the app's other main-actor models.
    nonisolated deinit {}
}

/// Choosing a model on this Mac, the same way wherever it is offered.
@MainActor
enum EngineModelActions {
    /// Loads the model when Cotabby keeps one loaded. Otherwise only remembers the choice, since loading it
    /// would take the memory the user asked not to use ("Keep it loaded" off).
    static func use(_ filename: String, services: SettingsServices) {
        let runtime = services.runtime
        if services.settings.keepsLocalRuntimeLoaded {
            Task { await runtime.selectModel(filename) }
        } else {
            runtime.selectModelWithoutLoading(filename)
        }
    }

    static func refresh(_ services: SettingsServices) {
        services.modelDownloadManager.refreshModelStates()
        services.runtime.refreshAvailableModels()
    }

    static func delete(_ model: RuntimeModelOption, services: SettingsServices) {
        services.modelDownloadManager.deleteModel(filename: model.filename)
        services.runtime.refreshAvailableModels()
    }
}

/// What can be chosen for one power source.
struct PowerProfileOption: Identifiable, Equatable {
    let profile: PowerProfile
    let title: String

    var id: PowerProfile { profile }

    /// Apple Intelligence only where it works, then every model on this Mac, then the endpoint's.
    static func all(
        appleIsAvailable: Bool, models: [RuntimeModelOption], endpointModels: [String], configuredEndpointModel: String
    ) -> [Self] {
        var endpointNames = endpointModels
        if !configuredEndpointModel.isEmpty, !endpointNames.contains(configuredEndpointModel) {
            endpointNames.append(configuredEndpointModel)
        }
        var profiles: [PowerProfile] = appleIsAvailable ? [.appleIntelligence] : []
        profiles += models.map { PowerProfile.llama(filename: $0.filename) }
        profiles += endpointNames.map { PowerProfile.openAICompatible(modelName: $0) }
        return profiles.map { Self(profile: $0, title: title($0)) }
    }

    static func title(_ profile: PowerProfile) -> String {
        let engine = profile.engine.displayLabel
        switch profile {
        case .appleIntelligence:
            return engine
        case .llama(let filename):
            return filename.isEmpty ? "\(engine), no model yet" : "\(engine) · \(RuntimeModelCatalog.displayName(for: filename))"
        case .openAICompatible(let name):
            return name.isEmpty ? "\(engine), no model yet" : "\(engine) · \(name)"
        }
    }

    /// A profile saved without a model means whichever one is chosen now, so that is what is shown.
    static func shown(_ profile: PowerProfile, selectedModel: String?, endpointModel: String) -> PowerProfile {
        switch profile {
        case .llama(let filename) where filename.isEmpty: return .llama(filename: selectedModel ?? "")
        case .openAICompatible(let name) where name.isEmpty: return .openAICompatible(modelName: endpointModel)
        default: return profile
        }
    }
}
