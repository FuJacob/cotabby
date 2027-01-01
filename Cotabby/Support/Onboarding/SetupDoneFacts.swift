import Foundation

/// File overview:
/// What setup's last page shows, as a plain value, so every ending can be tested and drawn without a real
/// download. `SetupDonePage` fills it in from the services.
struct SetupDoneFacts: Equatable {
    var readiness: SetupReadiness
    /// Nil when setup has nothing to download.
    var download: ModelDownloadState?
    var modelName: String
    /// How far a failed download got, if that is known.
    var stoppedAt: Double?
    var isMenuBarIconVisible = true
    var features: [SetupDoneFeature] = []

    var hasFailedDownload: Bool {
        if case .failed = download { return true }
        return false
    }

    /// A failed download matters less while another model or engine already works.
    var isBlockedByDownload: Bool { hasFailedDownload && readiness != .ready }

    var title: String {
        if isBlockedByDownload { return "One thing left. Your model didn't download" }
        return switch readiness {
        case .ready, .turnedOffHere: "You're ready. Start typing anywhere"
        case .downloading, .loadingModel, .connecting: "You're set up. Suggestions start soon"
        case .downloadPaused, .downloadFailed: "One thing left. Your download is paused"
        case .turnedOff: "You're set up, but Cotabby is off"
        case .paused, .lowPower: "You're set up, but Cotabby is paused"
        case .needsAccessibility: "One thing left. Allow Accessibility"
        case .notSetUp: "One thing left. Set up an engine"
        case .trouble: "One thing left. Check your engine"
        }
    }

    /// Promises suggestions only when they are here or on their way.
    var finishTitle: String {
        switch readiness {
        case .ready, .turnedOffHere, .downloading, .loadingModel, .connecting: "Start using Cotabby"
        default: "Done"
        }
    }

    var line: String {
        if isBlockedByDownload, case .failed(let reason) = download { return Self.shortReason(reason) }
        return switch readiness {
        case .ready, .turnedOffHere, .downloading, .loadingModel, .connecting:
            isMenuBarIconVisible
                ? "Cotabby lives in your menu bar. Click the cat to pause it or open Settings."
                : "Cotabby's menu bar icon is hidden. To get to Settings, open Cotabby again."
        case .downloadPaused, .downloadFailed: "Suggestions start when your model is downloaded."
        case .turnedOff: "Turn it on when you want suggestions. \(wayIn)"
        case .paused: "Suggestions come back when the pause ends. \(wayIn)"
        case .lowPower: "Suggestions come back when Low Power Mode ends. \(wayIn)"
        case .needsAccessibility: "Without it, Cotabby can't see what you type. \(wayIn)"
        case .notSetUp: "Suggestions need one. Choose it in Settings, under Engine. \(wayIn)"
        case .trouble(let message, _): "\(message). You can fix it in Settings, under Engine. \(wayIn)"
        }
    }

    /// Where to act on what the line says.
    private var wayIn: String {
        isMenuBarIconVisible ? "Click the cat in your menu bar." : "Open Cotabby again to get to Settings."
    }

    /// Examples only where they would work right away.
    var visibleFeatures: [SetupDoneFeature] {
        guard !isBlockedByDownload else { return [] }
        return switch readiness {
        case .ready, .turnedOffHere, .downloading, .loadingModel, .connecting: features
        default: []
        }
    }

    var downloadStatus: String? {
        switch download {
        case .downloading: download?.percent.map { "Downloading \($0)%" } ?? "Starting download"
        case .paused: download?.percent.map { "Paused at \($0)%" } ?? "Paused"
        case .failed:
            stoppedAt.map { "Stopped at \(SetupPercent.rounded($0))%" } ?? (isBlockedByDownload ? nil : "Didn't download")
        case .downloaded:
            switch readiness {
            case .ready: "Ready"
            case .loadingModel: "Loading"
            default: "Downloaded"
            }
        case .idle, nil: nil
        }
    }

    /// Nil when there is no bar to draw.
    var downloadFraction: Double? {
        switch download {
        case .downloading, .paused: download?.progressFraction ?? 0
        case .failed: stoppedAt
        case .downloaded, .idle, nil: nil
        }
    }

    /// The first sentence of the system's explanation. Anything longer would push the page's buttons down,
    /// so it stays in the tooltip.
    static func shortReason(_ reason: String) -> String {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = trimmed.range(of: ". ").map { String(trimmed[..<$0.lowerBound]) + "." } ?? trimmed
        guard !first.isEmpty, first.count <= 120, !first.contains("\n") else {
            return "The download stopped before it finished."
        }
        return first
    }
}

/// One example on the last page.
enum SetupDoneFeature: Equatable {
    /// - Parameter key: nil when the fix needs no key.
    case typo(key: String?)
    /// - Parameter key: inserts the emoji. Nil without an accept key, when a second colon does it.
    case emoji(key: String?)
    /// - Parameter key: inserts the result.
    case math(key: String)

    /// Only what is turned on and works exactly as the example shows with the keys the user has.
    static func available(
        typos: TypoGate.Settings, checksEnglish: Bool, hasEmoji: Bool, hasMacros: Bool, keys: SetupTryItKeys
    ) -> [SetupDoneFeature] {
        var features: [SetupDoneFeature] = []
        // Fixing comes after noticing, so nothing is offered while misspelled words are not checked.
        if typos.suppressCompletionsOnTypo, checksEnglish {
            if typos.automaticallyFixTypos {
                features.append(.typo(key: nil))
            } else if typos.offerTypoCorrections, let key = keys.hintLabel {
                features.append(.typo(key: key))
            }
        }
        if hasEmoji { features.append(.emoji(key: keys.acceptLabel)) }
        // Only the accept key inserts a result.
        if hasMacros, let key = keys.acceptLabel { features.append(.math(key: key)) }
        return features
    }
}
