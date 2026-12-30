import Foundation

/// Whether real suggestions can appear yet, and if not, why. The last pages of setup must not promise what
/// is still downloading, turned off or not set up.
///
/// It follows the menu's own status, so setup and the menu agree, and adds the download setup started.
enum SetupReadiness: Equatable {
    case ready
    case downloading(percent: Int?)
    case downloadPaused
    case downloadFailed
    case loadingModel
    case connecting
    case turnedOff
    /// Turned off in Cotabby's own windows only, which concerns just the page with a field to try it in.
    case turnedOffHere
    case paused
    case lowPower
    case needsAccessibility
    /// No engine that could write suggestions has been set up.
    case notSetUp
    /// The engine is set up but failing. The message is the menu's. `isAsked` is false while Cotabby sends it
    /// nothing anyway: in Low Power Mode, or after an endpoint's repeated refusals.
    case trouble(String, isAsked: Bool = true)

    init(input: MenuBarStatusInput, download: ModelDownloadState?, now: Date = Date()) {
        guard input.isGloballyEnabled else { self = .turnedOff; return }
        guard input.pauseState?.activeState(at: now) == nil else { self = .paused; return }
        guard input.accessibility == .granted else { self = .needsAccessibility; return }
        let withoutLowPower = Self.engine(input, download: download, now: now)
        // Low Power Mode is why nothing appears only when nothing else is missing. Ending it cannot install a
        // model or set up an endpoint.
        switch withoutLowPower {
        case .ready, .downloading, .loadingModel, .connecting:
            self = input.isPausedForLowPowerMode ? .lowPower : withoutLowPower
        default: self = withoutLowPower
        }
    }

    /// The same, in an app the user turned Cotabby off in. Whatever keeps it from working anywhere comes first.
    var whereTurnedOff: SetupReadiness {
        switch self {
        // A connecting endpoint counts as well, because nothing typed here goes to it.
        case .ready, .connecting: .turnedOffHere
        case .trouble(let message, _): .trouble(message, isAsked: false)
        default: self
        }
    }

    private static func engine(_ input: MenuBarStatusInput, download: ModelDownloadState?, now: Date) -> SetupReadiness {
        if input.selectedEngine == .llamaOpenSource, !input.hasInstalledModel {
            return withoutModel(download)
        }

        let status = MenuBarStatusResolver.resolve(input, now: now)
        switch (status.tone, status.action) {
        case (.working, _): return .ready
        case (_, .chooseEngine), (_, .setUpEndpoint), (_, .getModel): return .notSetUp
        case (.needsAttention, _):
            var isAsked = !input.isPausedForLowPowerMode
            if input.selectedEngine == .openAICompatible, case .pausedAfterRefusals = input.endpoint { isAsked = false }
            return .trouble(status.message, isAsked: isAsked)
        case (.resting, .openBatterySettings): return .lowPower
        // Nothing else is resting outside an app or field, which setup does not look at.
        case (.resting, _): return input.selectedEngine == .openAICompatible ? .connecting : .loadingModel
        }
    }

    private static func withoutModel(_ download: ModelDownloadState?) -> SetupReadiness {
        switch download {
        case .downloading: .downloading(percent: download?.percent)
        case .paused: .downloadPaused
        case .failed: .downloadFailed
        // The file is there and is about to be noticed.
        case .downloaded: .loadingModel
        case .idle, nil: .notSetUp
        }
    }
}

extension ModelDownloadState {
    /// Nil until the size is known.
    var percent: Int? { progressFraction.map(SetupPercent.rounded) }
}

enum SetupPercent {
    static func rounded(_ fraction: Double) -> Int { Int((min(max(fraction, 0), 1) * 100).rounded()) }
}
