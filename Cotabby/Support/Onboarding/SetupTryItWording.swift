import Foundation

/// What setup's "Try it" page says, as plain functions so every combination can be tested. Each line has to
/// fit on two lines of the page at most.
enum SetupTryItWording {
    static func title(_ script: SetupTryItScript, keys: SetupTryItKeys, readiness: SetupReadiness) -> String {
        if script.hasAccepted { return "That's all there is to it" }
        if !script.isRunning, readiness != .ready { return "Now it's your turn" }
        guard let key = keys.hintLabel else { return "Try it. Set a key first" }
        return "Try it. Press \(key)"
    }

    /// - Parameter usesEndpoint: typed text leaves this Mac once real suggestions start.
    static func line(
        _ script: SetupTryItScript, keys: SetupTryItKeys, readiness: SetupReadiness, usesEndpoint: Bool
    ) -> String {
        // Typing sends text whether or not a key accepts the result, and even while the endpoint has trouble.
        let sent = usesEndpoint && sendsText(readiness) ? " What you type here goes to your endpoint." : ""
        // Once a word is accepted, the other key matters more than when real suggestions start.
        if script.isRunning, script.hasAccepted { return otherKey(keys) + sent }
        if keys.hintLabel == nil { return "No key accepts suggestions yet. Set one below." + sent }
        if readiness != .ready {
            return (script.isRunning ? "This one is a sample. " : "That was a sample. ") + wait(readiness) + sent
        }
        let start = script.isRunning ? "" : "Type anything. "
        if !sent.isEmpty { return start + firstKey(keys) + sent }
        return start + firstKey(keys) + (script.isRunning ? " You can also type your own." : "")
    }

    /// Whether an endpoint would be asked. Nothing is sent while Cotabby is off, paused or not set up.
    private static func sendsText(_ readiness: SetupReadiness) -> Bool {
        switch readiness {
        case .ready, .connecting: true
        case .trouble(_, let isAsked): isAsked
        default: false
        }
    }

    /// Read out by VoiceOver, which cannot show gray text after the caret.
    static func spokenSuggestion(_ script: SetupTryItScript, keys: SetupTryItKeys) -> String {
        var parts = ["Cotabby suggests: \(script.remaining.trimmingCharacters(in: .whitespaces))."]
        if let accept = keys.acceptLabel { parts.append("Press \(accept) for the next \(unit(keys)).") }
        if keys.isDoubleTap, let accept = keys.acceptLabel {
            parts.append("Press \(accept) twice quickly for all of it.")
        } else if let all = keys.acceptAllLabel {
            parts.append("Press \(all) for all of it.")
        }
        return parts.joined(separator: " ")
    }

    static func acceptTitle(_ keys: SetupTryItKeys) -> String { "Accept a \(unit(keys))" }

    private static func unit(_ keys: SetupTryItKeys) -> String { keys.granularity == .phrase ? "phrase" : "word" }

    private static func firstKey(_ keys: SetupTryItKeys) -> String {
        if let accept = keys.acceptLabel { return "\(accept) takes the next \(unit(keys))." }
        return "\(keys.acceptAllLabel ?? "") takes all of it."
    }

    private static func otherKey(_ keys: SetupTryItKeys) -> String {
        guard let accept = keys.acceptLabel else {
            guard let all = keys.acceptAllLabel else { return "Set a key below to keep going." }
            return "Press \(all) to take the rest at once."
        }
        if keys.isDoubleTap { return "Keep pressing \(accept), or press it twice quickly to take the rest." }
        guard let all = keys.acceptAllLabel else { return "Keep pressing \(accept) to take the rest." }
        return "Keep pressing \(accept), or press \(all) to take the rest at once."
    }

    /// Why the user's own text gets no suggestions yet. "Yours" follows "This one is a sample."
    private static func wait(_ readiness: SetupReadiness) -> String {
        switch readiness {
        case .downloading(let percent):
            "Yours start when your model finishes downloading\(percent.map { " (\($0)%)" } ?? "")."
        case .downloadPaused: "Yours start when your paused download finishes."
        case .downloadFailed: "Your model didn't download, so yours can't start yet."
        case .loadingModel: "Yours start when your model finishes loading."
        case .connecting: "Yours start when your endpoint connects."
        case .notSetUp: "Yours start once you set up an engine in Settings."
        case .trouble: "Your engine has a problem. You can fix it in Settings."
        case .ready, .turnedOff, .turnedOffHere, .paused, .lowPower, .needsAccessibility: stopped(readiness)
        }
    }

    /// The reasons that have nothing to do with the engine.
    private static func stopped(_ readiness: SetupReadiness) -> String {
        switch readiness {
        case .turnedOff: "Cotabby is off, so yours won't show yet."
        case .turnedOffHere: "Cotabby is off in its own windows, so yours only show in other apps."
        case .paused: "Cotabby is paused, so yours won't show yet."
        case .lowPower: "Cotabby is paused for Low Power Mode."
        case .needsAccessibility: "Yours need the Accessibility permission."
        default: ""
        }
    }
}
