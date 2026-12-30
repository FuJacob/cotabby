import AppKit
import SwiftUI

/// A real text field that Cotabby suggests in, just as in any other app, so a change on this page can be
/// felt at once. `ContextLivePreviewField` explains how one field in Cotabby's own window is let through.
struct TryItField: View {
    /// The key that accepts a suggestion here, or nil when none is set.
    let acceptKey: String?
    let note: String

    @State private var isEmpty = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ContextLivePreviewField()
                // Room for a suggestion that wraps or goes on to a new line.
                .frame(height: 62)
                .overlay(alignment: .topLeading) {
                    if isEmpty {
                        Text(Self.prompt(acceptKey: acceptKey))
                            .font(DesignFont.body)
                            .foregroundStyle(DesignColor.textSecondary)
                            // Where the text view starts its own text: its inset, plus AppKit's 5 points.
                            .padding(.leading, 13)
                            .padding(.top, DesignSpacing.small)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
                        .strokeBorder(DesignColor.edge)
                        .allowsHitTesting(false)
                )
                .accessibilityLabel("Try typing here")
            Text(note)
                .font(DesignFont.caption)
                .foregroundStyle(DesignColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 5)
        // The text view keeps its text to itself on purpose, so this only listens for whether it has any.
        .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { change in
            // Setup's practice field borrows the same identifier, and both windows can be open.
            guard let textView = change.object as? NSTextView, !(textView is SetupTryItTextView),
                  textView.accessibilityIdentifier() == ContextLivePreview.accessibilityIdentifier else { return }
            isEmpty = textView.string.isEmpty
        }
    }

    static func prompt(acceptKey: String?) -> String {
        guard let acceptKey else { return "Type here. Esc dismisses" }
        return "Type here. \(acceptKey) accepts, Esc dismisses"
    }
}

extension SuggestionSettingsModel {
    /// What accepts a suggestion in Cotabby's own field: the key for a word, or the one for all of it when
    /// only that is set.
    var tryItAcceptKey: String? {
        let app = Bundle.main.bundleIdentifier
        let bindings = [resolvedAcceptBinding(forBundleIdentifier: app), resolvedFullAcceptBinding(forBundleIdentifier: app)]
        return bindings.first(where: \.isBound)?.label
    }
}

/// Where the text typed into the try-it field goes. It runs the real suggestions, so this has to match
/// whether Cotabby is following along at all, the chosen engine, and everything that keeps typed text.
enum TryItPrivacyNote {
    /// Whether Cotabby reacts to typing in the field, and if not, what is in the way.
    enum State { case following, paused, lacksAccess }

    /// `isLogged` is debug logging, which writes each request with its text to a file.
    static func text(engine: SuggestionEngineKind, state: State, isRecorded: Bool, isLogged: Bool) -> String {
        // Then there is no request and typing history does not record either. Only for that long, though: text
        // left in the field counts again afterwards. Debug logs also cover things that keep working, such as
        // commands typed after a slash, so they get no promise.
        let promise = "this text isn't \(isLogged ? "sent" : "saved or sent")."
        switch state {
        case .following: break
        case .paused: return "While Cotabby is off or paused, \(promise)"
        // Home names the permission, which is called something else on newer versions of macOS, and says how to
        // give it.
        case .lacksAccess: return "Cotabby needs a permission to work here, see Home. Until then, \(promise)"
        }
        let keeper = keeper(isRecorded: isRecorded, isLogged: isLogged)
        switch engine {
        case .appleIntelligence, .llamaOpenSource:
            guard let keeper else { return "This text isn't saved or sent." }
            return "This text isn't sent. \(keeper), so it's saved on this Mac."
        case .openAICompatible:
            // Cotabby can only speak for itself: what an endpoint keeps is up to that server.
            let sent = "Sent to your endpoint, which may keep it."
            guard let keeper else { return "\(sent) Cotabby doesn't save it." }
            return "\(sent) \(keeper), so it's also saved on this Mac."
        }
    }

    private static func keeper(isRecorded: Bool, isLogged: Bool) -> String? {
        switch (isRecorded, isLogged) {
        case (true, true): return "Typing history and debug logging are on"
        case (true, false): return "Typing history is on"
        case (false, true): return "Debug logging is on"
        case (false, false): return nil
        }
    }
}

extension CotabbyStatusServices {
    /// Suggestions and typing history stop together: both ask `SuggestionAvailabilityEvaluator` for these
    /// same reasons.
    var tryItState: TryItPrivacyNote.State {
        guard permissionManager.accessibilityGranted else { return .lacksAccess }
        let isOn = suggestionSettings.isGloballyEnabled && !suggestionSettings.isTemporarilyPaused
        return isOn && !everywhereInput.isPausedForLowPowerMode ? .following : .paused
    }
}

extension TypingHistoryStore {
    /// Typing history treats the try-it field like any other app's, under Cotabby's own identifier.
    var recordsTryItField: Bool {
        // An archive that cannot be opened is never written to either.
        if case .unavailable = status { return false }
        guard preferences.isRecording else { return false }
        return !preferences.excludedBundleIdentifiers.contains(Bundle.main.bundleIdentifier ?? "")
    }
}
