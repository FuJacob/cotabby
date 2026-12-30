import SwiftUI

/// File overview:
/// The gray box that says how Cotabby is doing: one short message and at most one button. It is the
/// menu's status, and the same box is meant for the settings pages.
///
/// It takes no color for the kind of status. The words say what is wrong, and only a problem brings a
/// filled button, so the box itself stays quiet.
struct StatusBox<Action: View>: View {
    let message: String
    /// The full explanation, such as a server's own error. Shown on hover and read by VoiceOver, because
    /// it can run to paragraphs.
    var detail: String?
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: DesignSpacing.small) {
            Text(message)
                .font(DesignFont.bodyEmphasized)
                .foregroundStyle(DesignColor.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint(detail ?? "")
            action.fixedSize()
        }
        .padding(.leading, DesignSpacing.medium)
        .padding(.trailing, DesignSpacing.small)
        .padding(.vertical, 6)
        // One height with or without a button, so nothing below moves when the status changes.
        .frame(minHeight: 40)
        .background(DesignColor.surface, in: RoundedRectangle(cornerRadius: DesignRadius.box, style: .continuous))
        .help(detail ?? "")
    }
}

extension StatusBox where Action == EmptyView {
    init(message: String, detail: String? = nil) {
        self.init(message: message, detail: detail) { EmptyView() }
    }
}
