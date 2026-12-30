import Foundation

/// File overview:
/// What the menu bar icon shows before the menu is opened: normal, faded, or with an amber dot.
nonisolated enum MenuBarIconState: Equatable {
    case normal
    case resting
    case needsAttention

    /// - Parameter followsDisabledSite: the field before this one, in the same app, was on a site the user
    ///   turned off. A password field never reveals its site, so without this the icon would light up
    ///   when the user moves to one on the same page.
    init(status: MenuBarStatus, input: MenuBarStatusInput, followsDisabledSite: Bool = false) {
        switch status.tone {
        case .needsAttention:
            self = .needsAttention
        case .working:
            self = .normal
        case .resting:
            // Fades only for a choice that lasts. Loading ends by itself, and a password or search field
            // comes and goes as the user moves around, which would make the icon flicker.
            let isResting = !input.isGloballyEnabled || input.pauseState?.isActive() == true
                || input.isPausedForLowPowerMode || input.disabledAppName != nil || input.isTerminalApp
                || input.disabledSiteHost != nil || input.isDisabledIntegratedTerminal
                || (followsDisabledSite && input.field == .password)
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
