import SwiftUI

// File overview:
// The controls the settings pages need beyond the menu's. Like those, each owns its look only.

// MARK: - A row of choices

/// A few short options side by side, for a choice worth seeing without opening a menu.
struct DesignChoices<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var isAvailable = true

        var id: Value { value }
    }

    let accessibilityName: String
    let options: [Option]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(DesignFont.body)
                        .foregroundStyle(isSelected ? DesignColor.text : DesignColor.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            isSelected ? DesignColor.selection : .clear,
                            in: RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!option.isAvailable)
                .opacity(option.isAvailable ? 1 : 0.5)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityName)
    }
}

// MARK: - Slider

/// A slider with its value beside it. `step` rounds the value without drawing tick marks.
struct DesignSlider: View {
    let accessibilityName: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    let format: (Double) -> String

    var body: some View {
        HStack(spacing: DesignSpacing.medium) {
            Slider(
                value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }),
                in: range
            )
            .controlSize(.small)
            .tint(DesignColor.controlOn)
            .frame(width: 170)
            .accessibilityLabel(accessibilityName)
            .accessibilityValue(format(value))
            Text(format(value))
                .font(DesignFont.body)
                .monospacedDigit()
                .foregroundStyle(DesignColor.textSecondary)
                .frame(width: 48, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Text

/// Text typed on the right of a row. The outline appears with focus, so a page is not a grid of boxes.
struct DesignTextField: View {
    let accessibilityName: String
    @Binding var text: String
    let prompt: String
    var isSecure = false
    var width: CGFloat = 280
    var onSubmit: () -> Void = {}

    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if isSecure {
                SecureField("", text: $text)
            } else {
                TextField("", text: $text)
            }
        }
        .textFieldStyle(.plain)
        .font(DesignFont.body)
        .foregroundStyle(DesignColor.text)
        // The same with and without focus. AppKit ends the edit when a field's alignment changes, so one that
        // changed as the field took focus would make it impossible to type in.
        .multilineTextAlignment(.trailing)
        .focused($isFocused)
        .onSubmit(onSubmit)
        .designPrompt(prompt, isShown: text.isEmpty, alignment: .trailing)
        .padding(.horizontal, DesignSpacing.small)
        .padding(.vertical, 5)
        .background(
            isFocused ? DesignColor.selection : .clear,
            in: RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
        )
        // Its text ends where the other controls do, though the field reaches a little further.
        .padding(.trailing, -DesignSpacing.small)
        .frame(width: width)
        .accessibilityLabel(accessibilityName)
    }
}

extension View {
    /// What an empty text field shows. SwiftUI's own prompt takes the color of typed text on macOS, so an
    /// empty field would look filled in.
    func designPrompt(_ prompt: String, isShown: Bool, alignment: Alignment = .leading) -> some View {
        overlay(alignment: alignment) {
            if isShown {
                Text(prompt)
                    .foregroundStyle(DesignColor.textSecondary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityHint(isShown ? prompt : "")
    }
}

// MARK: - Key

/// A key on the keyboard, as an outline.
struct DesignKeycap: View {
    let label: String
    var isDimmed = false

    var body: some View {
        Text(label)
            .font(DesignFont.caption)
            .foregroundStyle(isDimmed ? DesignColor.textSecondary : DesignColor.text)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .frame(minWidth: 22)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(DesignColor.edge))
            .fixedSize()
    }
}

// MARK: - Help

/// When a help tip is open. Apart from the view, so the order of resting on it, clicking and closing can be
/// tested.
struct HelpTipState: Equatable {
    /// The pointer came to rest on it, and it opens in a moment unless something else happens first.
    private(set) var isWaiting = false
    /// Opened by resting the pointer on it, and closes when the pointer leaves.
    private var isPeeking = false
    /// Opened with a click, and stays until another click.
    private var isPinned = false

    var isOpen: Bool { isPeeking || isPinned }

    mutating func hover(_ isOver: Bool) {
        isWaiting = isOver && !isPinned
        if !isOver { isPeeking = false }
    }

    mutating func waited() {
        guard isWaiting else { return }
        isWaiting = false
        isPeeking = true
    }

    mutating func click() {
        self = HelpTipState(isPinned: !isPinned)
    }

    /// Also ends the wait. Otherwise a tip clicked open and closed again within it would open by itself.
    mutating func close() {
        self = HelpTipState()
    }
}

/// The "?" beside a setting's name. It shows on hover or a click, and its text is also the row's
/// VoiceOver hint, so nobody depends on hovering.
struct DesignHelpTip: View {
    let text: String
    /// Rows show it only while the pointer is over them, which keeps a page of settings quiet.
    var isRevealed = true

    @State private var tip = HelpTipState()
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button { tip.click() } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(DesignColor.textSecondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .opacity(isRevealed || tip.isOpen || isFocused ? 1 : 0)
        .onHover { tip.hover($0) }
        // Search results cover a page and turn it off, but a popover is a window of its own and would stay.
        .onChange(of: isEnabled) { _, isEnabled in if !isEnabled { tip.close() } }
        .task(id: tip.isWaiting) {
            // A short wait, so moving the pointer across a page does not open one after another.
            guard tip.isWaiting else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { tip.waited() }
        }
        // Search results cover a page without removing it, and only disable it. The tip is a window of its
        // own, so it would stay up over the results.
        .onChange(of: isEnabled) { if !isEnabled { tip.close() } }
        .popover(isPresented: Binding(get: { tip.isOpen }, set: { isOpen in
            // SwiftUI only ever closes it here, after a click elsewhere or Escape.
            if !isOpen { tip.close() }
        }), arrowEdge: .bottom) {
            Text(text)
                .font(DesignFont.caption)
                .foregroundStyle(DesignColor.text)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 246, alignment: .leading)
                .padding(DesignSpacing.medium)
        }
        .accessibilityLabel("Help")
        .accessibilityHint(text)
    }
}
