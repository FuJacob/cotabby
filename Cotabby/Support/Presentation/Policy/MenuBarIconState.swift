import Foundation

/// File overview:
/// What the menu bar icon shows before the menu is opened: normal, faded, or with an amber dot.
nonisolated enum MenuBarIconState: Equatable {
    case normal
    case resting
    case needsAttention

    init(status: MenuBarStatus, input: MenuBarStatusInput) {
        switch status.tone {
        case .needsAttention:
            self = .needsAttention
        case .working:
            self = .normal
        case .resting:
            // Fades for a choice that lasts. Loading ends by itself, and a search field comes and goes as
            // the user moves around, which would make the icon flicker. Password fields fade it too: they
            // never reveal their site, so on one the user turned off the icon would light up instead.
            let isResting = !input.isGloballyEnabled || input.pauseState?.isActive() == true
                || input.isPausedForLowPowerMode || input.disabledAppName != nil || input.isTerminalApp
                || input.disabledSiteHost != nil || input.isDisabledIntegratedTerminal
                || input.field == .password
            self = isResting ? .resting : .normal
        }
    }

    /// What VoiceOver reads: the menu's own sentence, unless there is nothing to report.
    ///
    /// The menu puts a model that is loading, or an endpoint being reached, before "Off in Slack". The
    /// icon faded because of the latter, which still holds once loading ends, so that is what it says.
    func accessibilityLabel(for status: MenuBarStatus, input: MenuBarStatusInput) -> String {
        guard self != .normal else { return "Cotabby" }
        let isOff = !input.isGloballyEnabled || input.pauseState?.isActive() == true
        let local = self == .resting && !isOff ? MenuBarStatusResolver.localStatus(input) : nil
        let status = local ?? status
        let sentence = [status.lead, status.completion].compactMap { $0 }.joined(separator: " ")
        return "Cotabby, \(sentence)"
    }
}
