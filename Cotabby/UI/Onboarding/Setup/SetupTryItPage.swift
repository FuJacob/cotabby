import SwiftUI

/// Lets the user accept a suggestion before setup ends. The first sentence is a script, so it works while a
/// model is still downloading, and after it the field is a real one (`SetupTryItField`).
struct SetupTryItPage: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        SetupReadinessReader(model: model) { readiness in
            SetupTryItView(model: model, readiness: readiness)
        }
    }
}

/// The page itself, given how ready Cotabby is, so tests can draw it in every state.
struct SetupTryItView: View {
    @ObservedObject var model: SetupModel
    let readiness: SetupReadiness
    @ObservedObject private var settings: SuggestionSettingsModel
    @StateObject private var inlinePrediction: SystemInlinePredictionMonitor
    @State private var script: SetupTryItScript
    @State private var isFieldFocused = true
    /// One value for both rows, because a recorder swallows every key: starting one has to end the other.
    @State private var recording: ShortcutAction?

    init(
        model: SetupModel,
        readiness: SetupReadiness,
        script: SetupTryItScript = SetupTryItScript(),
        inlinePrediction: SystemInlinePredictionMonitor? = nil
    ) {
        self.model = model
        // The field on this page is in Cotabby itself, which the user may have turned suggestions off in.
        self.readiness = model.services.settings.isApplicationDisabled(bundleIdentifier: Bundle.main.bundleIdentifier)
            ? readiness.whereTurnedOff : readiness
        settings = model.services.settings
        _script = State(initialValue: script)
        _inlinePrediction = StateObject(wrappedValue: inlinePrediction ?? SystemInlinePredictionMonitor())
    }

    var body: some View {
        let keys = settings.setupTryItKeys
        SetupPageLayout(
            title: SetupTryItWording.title(script, keys: keys, readiness: readiness),
            message: Text(SetupTryItWording.line(
                script, keys: keys, readiness: readiness, usesEndpoint: settings.sendsTextToEndpoint
            ))
        ) {
            field(keys)
            SetupSection {
                acceptRow(keys)
                acceptAllRow(keys)
                if inlinePrediction.isEnabled { applePredictionsRow }
            }
        } footer: {
            SetupFooter(model: model)
        }
        .onDisappear { recording = nil }
        // A recorder takes keys from the whole app. Without this, a key typed in Settings, opened from the menu
        // bar meanwhile, would become the accept key. Only this window can be the one that was in front.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            recording = nil
        }
    }

    private func field(_ keys: SetupTryItKeys) -> some View {
        SetupTryItField(
            initialScript: script, keys: keys, isRecordingKey: recording != nil,
            onScriptChange: { script = $0 }, onFocusChange: { isFieldFocused = $0 }
        )
        .frame(height: SetupTryItField.height)
        .clipShape(RoundedRectangle(cornerRadius: DesignRadius.box, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DesignRadius.box, style: .continuous)
                .strokeBorder(isFieldFocused ? DesignColor.textSecondary : DesignColor.edge, lineWidth: 1.5)
                .allowsHitTesting(false)
        )
        // Closer to the rows when there are three, so a message of two lines still fits above them.
        .padding(.bottom, inlinePrediction.isEnabled ? DesignSpacing.medium : 24)
    }

    // MARK: - Rows

    private func acceptRow(_ keys: SetupTryItKeys) -> some View {
        SetupKeyRow(
            title: SetupTryItWording.acceptTitle(keys), label: keys.acceptLabel,
            isRecording: recording == .acceptWord, recorder: recorder(for: .acceptWord),
            start: { recording = .acceptWord }, cancel: { stopRecording(.acceptWord) },
            clear: { settings.clearAcceptanceKey() },
            reset: !settings.canResetAcceptWordInSetup ? nil : { settings.resetAcceptanceKey() }
        )
    }

    private func acceptAllRow(_ keys: SetupTryItKeys) -> some View {
        SetupKeyRow(
            title: "Accept all of it", label: keys.acceptAllLabel,
            isRecording: recording == .acceptEntireSuggestion, recorder: recorder(for: .acceptEntireSuggestion),
            start: { recording = .acceptEntireSuggestion }, cancel: { stopRecording(.acceptEntireSuggestion) },
            clear: { settings.clearFullAcceptanceKey() },
            reset: !settings.canResetAcceptAllInSetup ? nil : { settings.resetFullAcceptanceKey() }
        )
    }

    private var applePredictionsRow: some View {
        SetupRow(title: "Turn off Apple's own predictions", note: "They also use Tab, so the two can clash") {
            Button("Open Keyboard Settings") { inlinePrediction.openKeyboardSettings() }
                .buttonStyle(.designPlain)
        }
    }

    // MARK: - Recording

    /// Only ends the recording it is called for, not one that has since replaced it.
    private func stopRecording(_ action: ShortcutAction) {
        if recording == action { recording = nil }
    }

    private func recorder(for action: ShortcutAction) -> KeyRecorderView {
        let isAcceptAll = action == .acceptEntireSuggestion
        return KeyRecorderView(
            onKeyRecorded: { keyCode, modifiers, label in
                if isAcceptAll {
                    settings.setFullAcceptanceKey(keyCode: keyCode, modifiers: modifiers, label: label)
                } else {
                    settings.setAcceptanceKey(keyCode: keyCode, modifiers: modifiers, label: label)
                }
                stopRecording(action)
            },
            onCancelled: { stopRecording(action) },
            conflictChecker: { keyCode, modifiers in
                settings.conflictingShortcutName(keyCode: keyCode, modifiers: modifiers, excluding: action)
                    .map(rowName(forConflict:))
            },
            // Accepting everything may also be two quick presses of the accept key.
            doubleTapKey: isAcceptAll ? settings.doubleTapRecordingKey : nil,
            onDoubleTapRecorded: isAcceptAll ? {
                settings.setDoubleTapFullAcceptance()
                stopRecording(action)
            } : nil
        )
    }

    /// The settings model names a conflicting key by its old name. This is the name on the row.
    private func rowName(forConflict name: String) -> String {
        guard name == ShortcutAction.acceptWord.displayName else { return KeysWording.rowName(forConflict: name) }
        return "\"\(SetupTryItWording.acceptTitle(settings.setupTryItKeys))\""
    }
}

/// A key and what it does. Clicking the key records another one. Removing or resetting it shows while the
/// pointer is over the row, and is always there for VoiceOver.
private struct SetupKeyRow: View {
    let title: String
    /// Nil without a key.
    let label: String?
    let isRecording: Bool
    let recorder: KeyRecorderView
    let start: () -> Void
    let cancel: () -> Void
    let clear: () -> Void
    /// Nil while the key is the default.
    let reset: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        SetupRow(title: title) {
            if isRecording {
                KeyRecordingField(recorder: recorder, cancel: cancel)
            } else {
                if isHovering { hoverActions }
                keyButton
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var hoverActions: some View {
        if let reset {
            Button("Reset", action: reset)
                .buttonStyle(.designQuiet)
                .accessibilityLabel("Reset the key for \(title)")
        }
        if label != nil { RemoveButton(accessibilityName: "Remove the key for \(title)", action: clear) }
    }

    private var keyButton: some View {
        Button(action: start) { DesignKeycap(label: label ?? "Set key", isDimmed: label != nil).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help("Click, then press a key")
            .accessibilityLabel("\(title), \(label ?? "no key")")
            .accessibilityHint("Press to set a key")
            .accessibilityActions {
                if label != nil { Button("Remove key", action: clear) }
                if let reset { Button("Reset key", action: reset) }
            }
    }
}
