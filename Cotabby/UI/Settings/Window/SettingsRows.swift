import SwiftUI

// File overview:
// One setting on a page of the redesigned window. The words come from `SettingsItem.row`; a page only
// supplies the control, so a row cannot be missing from search or named differently there.

/// A setting with any control on its right.
struct SettingsRow<Control: View>: View {
    let item: SettingsItem
    /// For a row that shows part of an item, such as "Bold" of "Bold and italic".
    var title: String?
    /// Replaces the catalog's note when it depends on the current state.
    var note: String?
    /// A row that belongs to the switch above it.
    var isNested = false
    @ViewBuilder let control: () -> Control

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: DesignSpacing.edge) {
            SettingsRowName(item: item, title: title, note: note, isHovering: isHovering)
            Spacer(minLength: 0)
            control().font(DesignFont.body)
        }
        .settingsRowFrame(item, isNested: isNested, isHovering: $isHovering)
    }
}

/// A setting that is on or off. The name is the switch's own label, so clicking it works too.
struct SettingsSwitchRow: View {
    let item: SettingsItem
    var title: String?
    var note: String?
    var isNested = false
    @Binding var isOn: Bool

    @State private var isHovering = false

    var body: some View {
        Toggle(isOn: $isOn) {
            SettingsRowName(item: item, title: title, note: note, isHovering: isHovering)
                .frame(minHeight: SettingsRowMetrics.height)
        }
        .toggleStyle(.design)
        .settingsRowFrame(item, isNested: isNested, isHovering: $isHovering)
    }
}

enum SettingsRowMetrics {
    static let height: CGFloat = 38
    static let nestedInset: CGFloat = 18
}

private struct SettingsRowName: View {
    let item: SettingsItem
    let title: String?
    let note: String?
    let isHovering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(title ?? item.row.title).font(DesignFont.body).foregroundStyle(DesignColor.text)
                if let help = item.row.help {
                    DesignHelpTip(text: help, isRevealed: isHovering)
                }
            }
            if let note = note ?? item.row.note, !note.isEmpty {
                Text(note).font(DesignFont.caption).foregroundStyle(DesignColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
        .layoutPriority(1)
    }
}

// MARK: - Finding a row

/// Which settings a page has on screen. Tests compare it with the catalog, so a setting cannot be left
/// out of the redesign unnoticed.
struct SettingsShownItemsKey: PreferenceKey {
    static let defaultValue: Set<SettingsItem> = []

    static func reduce(value: inout Set<SettingsItem>, nextValue: () -> Set<SettingsItem>) {
        value.formUnion(nextValue())
    }
}

extension View {
    /// Makes this view the place search scrolls to for `item`, and lights it up briefly on arrival. Rows
    /// do this themselves; use it for anything else that stands for a setting, such as the try-it field.
    func settingsAnchor(_ item: SettingsItem) -> some View { modifier(SettingsAnchor(item: item)) }

    fileprivate func settingsRowFrame(_ item: SettingsItem, isNested: Bool, isHovering: Binding<Bool>) -> some View {
        frame(minHeight: SettingsRowMetrics.height)
            .contentShape(Rectangle())
            .onHover { isHovering.wrappedValue = $0 }
            .settingsAnchor(item)
            .padding(.leading, isNested ? SettingsRowMetrics.nestedInset : 0)
    }
}

private struct SettingsAnchor: ViewModifier {
    let item: SettingsItem
    @Environment(\.settingsHighlightedItem) private var highlightedItem

    func body(content: Content) -> some View {
        let isHighlighted = highlightedItem == item
        content
            .id(item)
            // Always there and faded out, so the highlight can fade instead of vanishing. A background
            // takes no space, so nothing moves.
            .background(
                RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
                    .fill(DesignColor.selection)
                    .padding(.horizontal, -10)
                    .opacity(isHighlighted ? 1 : 0)
                    .animation(.easeInOut(duration: 0.5), value: isHighlighted)
            )
            .preference(key: SettingsShownItemsKey.self, value: [item])
    }
}
