import AppKit
import SwiftUI

/// A real text field that Cotabby suggests in, just as in any other app, so a change on this page can be
/// felt at once. `ContextLivePreviewField` explains how one field in Cotabby's own window is let through.
struct TryItField: View {
    let note: String

    @State private var isEmpty = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ContextLivePreviewField()
                // Room for a suggestion that wraps or goes on to a new line.
                .frame(height: 62)
                .overlay(alignment: .topLeading) {
                    if isEmpty {
                        Text("Type here. Tab accepts, Esc dismisses")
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
}

/// Where the text typed into the try-it field goes. It runs the real suggestions, so this has to match
/// the chosen engine, and typing history when that is recording.
enum TryItPrivacyNote {
    static func text(engine: SuggestionEngineKind, isRecorded: Bool) -> String {
        switch engine {
        case .appleIntelligence, .llamaOpenSource:
            return isRecorded
                ? "Nothing here is sent. Typing history is on, so it's saved there, on this Mac."
                : "Nothing here is saved or sent."
        case .openAICompatible:
            // Cotabby can only speak for itself: what an endpoint keeps is up to that server.
            let sent = "Sent to your endpoint, which may keep it."
            return isRecorded
                ? "\(sent) Typing history is on, so it's also saved on this Mac."
                : "\(sent) Cotabby doesn't save it."
        }
    }
}

extension TypingHistoryStore {
    /// Typing history treats the try-it field like any other app's, under Cotabby's own identifier.
    var recordsTryItField: Bool {
        guard preferences.isRecording else { return false }
        return !preferences.excludedBundleIdentifiers.contains(Bundle.main.bundleIdentifier ?? "")
    }
}
