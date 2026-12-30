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
        .settingsRowFrame(item, title: title, isNested: isNested, isHovering: $isHovering)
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
        .settingsRowFrame(item, title: title, isNested: isNested, isHovering: $isHovering)
    }
}

/// A setting whose choices open below it on the page, for a list too long to show all the time. It starts
/// closed, and opens by itself when search leads to it.
struct SettingsExpandableRow<Details: View>: View {
    let item: SettingsItem
    var title: String?
    var note: String?
    /// The current choice in a few words, such as "English" or "3 words".
    let summary: String
    var isNested = false
    @ViewBuilder let details: () -> Details

    @State private var isExpanded = false
    @State private var isHovering = false
    @Environment(\.settingsHighlightedItem) private var highlightedItem
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignSpacing.edge) {
                SettingsRowName(item: item, title: title, note: note, isHovering: isHovering)
                Spacer(minLength: 0)
                expandButton
            }
            .settingsRowFrame(item, title: title, isNested: isNested, isHovering: $isHovering)
            // The whole row can be clicked, like a switch's. The button is what the keyboard and VoiceOver use.
            .onTapGesture(perform: toggle)
            if isExpanded {
                VStack(alignment: .leading, spacing: 0) { details() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, SettingsRowMetrics.nestedInset * (isNested ? 2 : 1))
                    .padding(.bottom, DesignSpacing.small)
            }
        }
        .onChange(of: highlightedItem, initial: true) { _, highlighted in
            if highlighted == item { isExpanded = true }
        }
    }

    private var expandButton: some View {
        Button(action: toggle) {
            HStack(spacing: 7) {
                Text(summary).lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
        }
        .buttonStyle(.designQuiet)
        .accessibilityLabel(title ?? item.row.title)
        .accessibilityValue("\(summary), \(isExpanded ? "expanded" : "collapsed")")
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { isExpanded.toggle() }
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
                // The help is about the whole item, so a row for part of it leaves it to the main row.
                if title == nil, let help = item.row.help {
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

    fileprivate func settingsRowFrame(
        _ item: SettingsItem, title: String?, isNested: Bool, isHovering: Binding<Bool>
    ) -> some View {
        let row = frame(minHeight: SettingsRowMetrics.height)
            .contentShape(Rectangle())
            .onHover { isHovering.wrappedValue = $0 }
        return Group {
            // Nested under a title of its own, it is a part of the setting above it. That row already stands
            // for the setting, and search can only lead to one place.
            if isNested, title != nil { row } else { row.settingsAnchor(item) }
        }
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
