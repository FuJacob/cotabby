import SwiftUI

// File overview:
// The frame and small parts of the screens that open from the pages: a title, one line under it, a
// button to leave, and rows. Rows on a page use `SettingsRow`, which takes its words from the settings
// catalog; a screen behind a button holds details the catalog does not list.

struct SettingsSheet<Content: View>: View {
    let title: String
    var subtitle: String?
    var closeTitle = "Done"
    /// For screens whose content comes and goes, such as search results, so they do not change size.
    /// Without it a screen is as tall as its content, until that has to scroll.
    var contentHeight: CGFloat?
    @ViewBuilder let content: () -> Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                    .font(DesignFont.pageTitle)
                    .foregroundStyle(DesignColor.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: DesignSpacing.medium)
                Button(closeTitle) { dismiss() }
                    .buttonStyle(.designQuiet)
                    .keyboardShortcut(.cancelAction)
            }
            if let subtitle {
                Text(subtitle)
                    .font(DesignFont.body)
                    .foregroundStyle(DesignColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SettingsSheetMetrics.inset)
            }
            .frame(minHeight: contentHeight, maxHeight: contentHeight ?? SettingsSheetMetrics.maximumContentHeight)
            .fixedSize(horizontal: false, vertical: contentHeight == nil)
            .padding(.horizontal, -SettingsSheetMetrics.inset)
            .padding(.top, 14)
        }
        .padding(.horizontal, SettingsSheetMetrics.inset)
        .padding(.vertical, 20)
        .frame(width: SettingsSheetMetrics.width)
        .background(DesignColor.background)
    }
}

private enum SettingsSheetMetrics {
    static let width: CGFloat = 620
    static let inset: CGFloat = 28
    static let maximumContentHeight: CGFloat = 440
}

/// A line in one of these screens: a name, perhaps a note, and a control.
struct SettingsSheetRow<Control: View>: View {
    let name: String
    var note: String?
    var noteNeedsAttention = false
    var help: String?
    @ViewBuilder let control: () -> Control

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: DesignSpacing.edge) {
            SettingsSheetRowName(
                name: name, note: note, noteNeedsAttention: noteNeedsAttention, help: help, isHovering: isHovering
            )
            Spacer(minLength: 0)
            control().font(DesignFont.body)
        }
        .frame(minHeight: SettingsRowMetrics.height)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

/// The same line for something that is on or off. The name is the switch's label, so clicking it works.
struct SettingsSheetSwitchRow: View {
    let name: String
    let note: String
    let help: String
    @Binding var isOn: Bool

    @State private var isHovering = false

    var body: some View {
        Toggle(isOn: $isOn) {
            SettingsSheetRowName(name: name, note: note, noteNeedsAttention: false, help: help, isHovering: isHovering)
                .frame(minHeight: SettingsRowMetrics.height)
        }
        .toggleStyle(.design)
        .onHover { isHovering = $0 }
    }
}

private struct SettingsSheetRowName: View {
    let name: String
    let note: String?
    let noteNeedsAttention: Bool
    let help: String?
    let isHovering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(name).font(DesignFont.body).foregroundStyle(DesignColor.text)
                if let help { DesignHelpTip(text: help, isRevealed: isHovering) }
            }
            if let note {
                Text(note)
                    .font(DesignFont.caption)
                    .foregroundStyle(noteNeedsAttention ? DesignColor.attentionText : DesignColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
    }
}

/// Small print under a group or a list.
struct SettingsSheetNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DesignFont.caption)
            .foregroundStyle(DesignColor.textSecondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, DesignSpacing.small)
    }
}

/// A switch without a visible name, for places where the name is already beside or above it.
struct UnnamedSwitch: View {
    let accessibilityName: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { EmptyView() }
            .toggleStyle(.design)
            .fixedSize()
            // The style leaves a gap for a name. Lining up the trailing edge drops that gap.
            .frame(width: 30, alignment: .trailing)
            .accessibilityLabel(accessibilityName)
    }
}
