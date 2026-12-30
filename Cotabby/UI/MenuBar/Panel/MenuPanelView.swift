import SwiftUI

/// File overview:
/// The redesigned menu. It draws a `MenuPanelContent` and reports clicks as `MenuPanelIntent`s; it holds
/// no state and knows no services.
struct MenuPanelView: View {
    static let width: CGFloat = 300

    let content: MenuPanelContent
    /// False while the menu is closed, which stops the cursor's blink.
    var isPresented = true
    /// The screen frame lets the permission helper start its animation from the button that was clicked.
    let send: (MenuPanelIntent, _ sourceFrameInScreen: CGRect?) -> Void

    @State private var primaryButtonFrame = CGRect.zero
    @State private var allowButtonFrame = CGRect.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, DesignSpacing.edge).padding(.top, 14)
            status.padding(DesignSpacing.edge)
            HairlineDivider()
            controls.padding(.horizontal, DesignSpacing.edge).padding(.vertical, 7)
            if content.showsPredictionTip {
                HairlineDivider()
                predictionTip.padding(.horizontal, DesignSpacing.edge).padding(.vertical, 11)
            }
            HairlineDivider()
            footer.padding(.horizontal, DesignSpacing.edge).padding(.vertical, 6)
        }
        .font(DesignFont.body)
        .frame(width: Self.width)
        .background(DesignColor.background)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: DesignSpacing.small) {
            logo
            HStack(alignment: .firstTextBaseline, spacing: DesignSpacing.small) {
                Text("Cotabby").font(DesignFont.brand).foregroundStyle(DesignColor.text)
                if let version = content.version {
                    Text(version)
                        .font(DesignFont.footnote)
                        .foregroundStyle(DesignColor.textSecondary)
                        .accessibilityLabel("Version \(version)")
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if let action = action(in: .header) {
                Button(action.title) { send(.perform(action), nil) }.buttonStyle(.designPlain)
            } else {
                DesignDropdown(accessibilityName: "Pause Cotabby", value: "Pause") {
                    ForEach(SuggestionPauseDuration.allCases) { duration in
                        Button(duration.shortMenuLabel) { send(.pause(duration), nil) }
                    }
                }
                .fixedSize()
            }
        }
        // One height whichever control is there, so nothing moves when Cotabby is paused.
        .frame(height: 28)
    }

    private var logo: some View {
        Image("CotabbyLogo")
            .resizable()
            .interpolation(.high)
            // The artwork has a wide blue margin; at this size the cat needs that room.
            .scaleEffect(1.3)
            .offset(x: -1)
            .frame(width: 22, height: 22)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)
    }

    // MARK: - Status

    private var status: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatusSentence(
                tone: StatusSentence.Tone(content.status.tone),
                lead: content.status.lead,
                completion: content.status.completion,
                isAnimating: isPresented
            )
            if let detail = content.status.detail {
                Text(detail)
                    .foregroundStyle(DesignColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3)
                    // An endpoint's own error can run to paragraphs. Hovering shows the rest.
                    .lineLimit(4)
                    .help(detail)
            }
            if let primary = action(in: .primary) {
                HStack(spacing: 14) {
                    Button(primary.title) { send(.perform(primary), primaryButtonFrame.nonEmpty) }
                        .buttonStyle(.designPrimary)
                        .background(ScreenFrameReader(frameInScreen: $primaryButtonFrame))
                    if let secondary = content.status.secondaryAction {
                        Button(secondary.title) { send(.perform(secondary), nil) }.buttonStyle(.designQuiet)
                    }
                }
                .padding(.top, DesignSpacing.medium)
            }
            if let link = action(in: .link) {
                Button(link.title) { send(.perform(link), nil) }.buttonStyle(.designPlain).padding(.top, 3)
            }
            if content.showsDebugNotice {
                Text("Debug logging is on. Quit to stop it.")
                    .foregroundStyle(DesignColor.textSecondary)
                    .padding(.top, 3)
                    .help("Cotabby is saving prompts, screen captures, and logs in ~/Library/Logs.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func action(in placement: MenuActionPlacement) -> MenuBarStatus.Action? {
        guard let action = content.status.primaryAction,
              MenuActionPlacement.placement(of: action, tone: content.status.tone) == placement else { return nil }
        return action
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 0) {
            pickerRow("Engine", content.engine) { .selectEngine($0) }
            if let model = content.model {
                pickerRow("Model", model) { .selectModel($0) }
            }
            pickerRow("Length", content.length) { .selectLength($0) }
            if content.screenReading == .needsPermission {
                SettingRow(title: "Read the screen") {
                    Button("Allow…") { send(.allowScreenRecording, allowButtonFrame.nonEmpty) }
                        .buttonStyle(PlainTextButtonStyle(isEmphasized: true, font: DesignFont.body))
                        .background(ScreenFrameReader(frameInScreen: $allowButtonFrame))
                        .accessibilityLabel("Allow Screen Recording")
                }
            } else {
                switchRow("Read the screen", content.screenReading == .on) { .setScreenReading($0) }
            }
            switchRow("Read the clipboard", content.readsClipboard) { .setClipboardReading($0) }
            if let app = content.app {
                switchRow("Suggest in \(app.name)", app.isOn) { .setAppEnabled($0) }
            }
        }
    }

    private func switchRow(_ title: String, _ isOn: Bool, intent: @escaping (Bool) -> MenuPanelIntent) -> some View {
        SwitchRow(title: title, isOn: Binding(get: { isOn }, set: { send(intent($0), nil) }))
    }

    private func pickerRow(
        _ title: String, _ picker: MenuPanelContent.Picker, intent: @escaping (String) -> MenuPanelIntent
    ) -> some View {
        SettingRow(title: title) {
            DesignDropdown(accessibilityName: title, value: picker.value) {
                // An inline picker inside a menu is what gives the selected item its checkmark.
                Picker(title, selection: Binding(
                    get: { picker.selectedID ?? "" }, set: { send(intent($0), nil) }
                )) {
                    ForEach(picker.choices) { choice in
                        Text(choice.title).tag(choice.id).selectionDisabled(!choice.isAvailable)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .disabled(!picker.isEnabled)
        }
    }

    // MARK: - Tip and footer

    private var predictionTip: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("macOS predictions also use Tab.").foregroundStyle(DesignColor.textSecondary)
            HStack(spacing: 14) {
                Button("Turn them off…") { send(.openKeyboardSettings, nil) }
                    .buttonStyle(.designPlain)
                    .help(SystemKeyboardSettingsLabels.current.briefTurnOffInstruction)
                Button("Dismiss") { send(.dismissPredictionTip, nil) }.buttonStyle(.designQuiet)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button("Settings") { send(.openSettings, nil) }.keyboardShortcut(",")
            Button("Updates") { send(.checkForUpdates, nil) }.accessibilityLabel("Check for Updates")
            Button("Report a bug") { send(.reportBug, nil) }
            Spacer(minLength: 0)
            Button("Quit") { send(.quit, nil) }.keyboardShortcut("q")
        }
        .buttonStyle(.designFooter)
    }
}

private extension StatusSentence.Tone {
    init(_ tone: MenuBarStatus.Tone) {
        switch tone {
        case .working: self = .working
        case .resting: self = .resting
        case .needsAttention: self = .attention
        }
    }
}

private extension CGRect {
    var nonEmpty: CGRect? { isEmpty ? nil : self }
}
