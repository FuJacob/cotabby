import SwiftUI

// File overview:
// The few pieces the Engine page and its sheets share: a row for things
// that are not settings (a model file, a counter), a problem spelled out under a row, and a search box.
// They own looks only; every action belongs to the view using them.

/// Looks like `SettingsRow`, for something that is not a setting and so has no entry in search.
struct EngineRow<Control: View>: View {
    let title: String
    var note: String?
    /// The note says what went wrong, so it takes the attention color.
    var isProblem = false
    /// The row is something that cannot be used.
    var isDimmed = false
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: DesignSpacing.edge) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(DesignFont.body)
                    .foregroundStyle(isDimmed ? DesignColor.textSecondary : DesignColor.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(title)
                if let note, !note.isEmpty {
                    Text(note)
                        .font(DesignFont.caption)
                        .foregroundStyle(isProblem ? DesignColor.attentionText : DesignColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 5)
            Spacer(minLength: 0)
            // The name gives way, never the buttons.
            HStack(spacing: DesignSpacing.medium) { control() }
                .font(DesignFont.body)
                .foregroundStyle(DesignColor.textSecondary)
                .fixedSize()
        }
        .frame(minHeight: SettingsRowMetrics.height)
    }
}

/// The full text of a problem, under the row it is about. It can be copied, for a bug report or a search.
struct EngineProblemText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DesignFont.caption)
            .foregroundStyle(DesignColor.attentionText)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, DesignSpacing.small)
    }
}

/// Quiet text in the flow of a page or sheet.
struct EngineNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DesignFont.caption)
            .foregroundStyle(DesignColor.textSecondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
    }
}

/// A checkmark with words, so it does not depend on the symbol alone.
struct EngineCheckLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark").accessibilityHidden(true)
            Text(text)
        }
        .foregroundStyle(DesignColor.text)
    }
}

/// An outlined field across a sheet, for searching or typing a name.
struct EngineInputField: View {
    let accessibilityName: String
    let prompt: String
    @Binding var text: String
    let actionTitle: String
    var onClear: (() -> Void)?
    let onSubmit: () -> Void

    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: DesignSpacing.medium) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(DesignFont.body)
                .foregroundStyle(DesignColor.text)
                .onSubmit(onSubmit)
                .designPrompt(prompt, isShown: text.isEmpty)
                .accessibilityLabel(accessibilityName)
            if !isBlank {
                if let onClear {
                    Button("Clear", action: onClear).buttonStyle(.designQuiet)
                }
                Button(actionTitle, action: onSubmit).buttonStyle(.designPlain)
            }
        }
        .padding(.horizontal, DesignSpacing.medium)
        .frame(minHeight: 36)
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(DesignColor.edge)
        )
        .padding(.vertical, 6)
    }
}
