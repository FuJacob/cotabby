import SwiftUI

// File overview:
// Showing, recording and clearing one key. `KeyRecorderView` does the listening, for this window and the
// current one, so conflicts and double presses follow the same rules in both.

/// The one key being recorded. A single value for the whole page, because each recorder swallows every
/// key press: starting one has to end any other.
struct KeyRecordingTarget: Hashable {
    let action: ShortcutAction
    /// Nil for the key used everywhere.
    var bundleIdentifier: String?
}

/// The key itself, with what can be done to it.
struct KeyShortcutControl: View {
    let name: String
    /// Nil while no key is set.
    let label: String?
    let isRecording: Bool
    let recorder: KeyRecorderView
    let start: () -> Void
    let cancel: () -> Void
    let clear: () -> Void
    /// Nil while the key is the default, or has none.
    var reset: (() -> Void)?

    var body: some View {
        HStack(spacing: DesignSpacing.small) {
            if isRecording {
                KeyRecordingField(recorder: recorder, cancel: cancel)
            } else {
                if let reset {
                    Button("Reset", action: reset)
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("Reset the key for \(name)")
                }
                Button(action: start) { DesignKeycap(label: label ?? "Set key").contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .help("Click, then press a key")
                    .accessibilityLabel("\(name), \(label ?? "no key")")
                    .accessibilityHint("Press to set a key")
                RemoveButton(accessibilityName: "Remove the key for \(name)", action: clear)
                    // Its place is kept, so the keys stay in one column.
                    .opacity(label == nil ? 0 : 1)
                    .disabled(label == nil)
                    .accessibilityHidden(label == nil)
            }
        }
    }
}

/// The recorder while it listens. Escape cancels, and so does the button for people using a mouse.
struct KeyRecordingField: View {
    let recorder: KeyRecorderView
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: DesignSpacing.small) {
            recorder
                .font(DesignFont.caption)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .overlay(
                    RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
                        .strokeBorder(DesignColor.edge)
                )
            Button("Cancel", action: cancel).buttonStyle(.designQuiet)
        }
        // Gone for any reason, such as its app leaving the list from the menu bar. Otherwise it would start
        // listening by itself when the row comes back.
        .onDisappear(perform: cancel)
    }
}

struct RemoveButton: View {
    let accessibilityName: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(DesignFont.footnote).frame(width: 14)
        }
        .buttonStyle(.designQuiet)
        .help(accessibilityName)
        .accessibilityLabel(accessibilityName)
    }
}
