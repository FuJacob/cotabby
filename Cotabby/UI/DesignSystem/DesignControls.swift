import SwiftUI

// File overview:
// The controls the redesigned interface is built from. Each is a style or a small view that owns its
// look only; what it does stays with the view using it.

// MARK: - Buttons

/// Filled. At most one per view, for the thing that gets Cotabby working again.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DesignFont.bodyEmphasized)
            .foregroundStyle(isEnabled ? DesignColor.onControl : DesignColor.textSecondary)
            .padding(.horizontal, DesignSpacing.medium)
            .padding(.vertical, 5)
            .background(
                isEnabled ? DesignColor.controlOn : DesignColor.controlDisabled,
                in: RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

/// Text only. `emphasized` is for an action worth noticing, the default for one that is just available.
struct PlainTextButtonStyle: ButtonStyle {
    var isEmphasized = false
    var font: Font?

    func makeBody(configuration: Configuration) -> some View {
        HoverReader { isHovering in
            configuration.label
                .font(font ?? (isEmphasized ? DesignFont.bodyEmphasized : DesignFont.body))
                .foregroundStyle(isEmphasized || isHovering ? DesignColor.text : DesignColor.textSecondary)
                .opacity(configuration.isPressed ? 0.6 : 1)
                // The clickable area is taller than the words, which are a small target on their own.
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var designPrimary: Self { Self() }
}

extension ButtonStyle where Self == PlainTextButtonStyle {
    static var designPlain: Self { Self(isEmphasized: true) }
    static var designQuiet: Self { Self() }
    static var designFooter: Self { Self(font: DesignFont.caption) }
}

/// Styles cannot hold `@State` themselves, so hover tracking lives in this small wrapper.
private struct HoverReader<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var isHovering = false

    var body: some View {
        content(isHovering).onHover { isHovering = $0 }
    }
}

// MARK: - Switch

/// A monochrome switch. SwiftUI's own takes the accent color, which here is reserved for the cursor.
struct DesignSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        // The whole row is the button, so the name is as good a target as the small switch beside it.
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                configuration.isOn.toggle()
            }
        } label: {
            HStack(spacing: DesignSpacing.small) {
                configuration.label
                Spacer(minLength: DesignSpacing.small)
                Capsule()
                    .fill(configuration.isOn ? DesignColor.controlOn : DesignColor.controlOff)
                    .frame(width: 30, height: 18)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? DesignColor.onControl : DesignColor.knobOff)
                            .padding(2)
                    }
                    // Only the switch fades: the name says what is unavailable, so it stays readable.
                    .opacity(isEnabled ? 1 : 0.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SwitchRowButtonStyle())
        // VoiceOver is told about a real switch, so it reads "on" and "off" and knows how to flip it.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

/// SwiftUI's plain style may fade a disabled label by itself. This one leaves that to the switch.
private struct SwitchRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}

extension ToggleStyle where Self == DesignSwitchStyle {
    static var design: Self { Self() }
}

// MARK: - Dropdown

/// The current value with a small chevron. Clicking opens a standard macOS menu, so checkmarks, type
/// to select and keyboard navigation all come from the system.
struct DesignDropdown<MenuItems: View>: View {
    /// What VoiceOver calls the control, since the visible text is only its value.
    let accessibilityName: String
    let value: String
    @ViewBuilder let menuItems: () -> MenuItems

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu(content: menuItems) {
            HStack(spacing: 7) {
                Text(value).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(DesignFont.body)
            .foregroundStyle(DesignColor.textSecondary)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        // The borderless style redraws the label in its own font and color; `.button` with a plain
        // button style leaves ours alone.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(value)
    }
}

// MARK: - Layout

/// One setting: its name on the left, its control on the right.
struct SettingRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: DesignSpacing.medium) {
            Text(title)
                .font(DesignFont.body)
                .foregroundStyle(DesignColor.text)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: DesignSpacing.rowHeight)
    }
}

/// A setting that is on or off. Separate from `SettingRow` so the title is the switch's own label.
struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
                .font(DesignFont.body)
                .foregroundStyle(DesignColor.text)
                .lineLimit(1)
                // On the label, not around the toggle, so the full height of the row is clickable.
                .frame(minHeight: DesignSpacing.rowHeight)
        }
        .toggleStyle(.design)
    }
}

/// A one point line between groups.
struct HairlineDivider: View {
    var body: some View {
        DesignColor.divider.frame(height: 1).accessibilityHidden(true)
    }
}
