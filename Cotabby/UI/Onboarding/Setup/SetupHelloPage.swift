import SwiftUI

/// The first page: a suggestion, shown the way the user will see them, before Cotabby asks for anything.
struct SetupHelloPage: View {
    @ObservedObject var model: SetupModel
    @ObservedObject private var settings: SuggestionSettingsModel

    init(model: SetupModel) {
        self.model = model
        settings = model.services.settings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Image("CotabbyLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                Text("Cotabby").font(DesignFont.setupTitle).foregroundStyle(DesignColor.text)
            }
            .padding(.top, 26)
            Spacer(minLength: 0)
            example
            Text(
                "Cotabby finishes your sentences in any app. Press \(acceptKey) to accept. "
                    + "It's free, open source, and runs on your Mac unless you choose otherwise."
            )
            .font(DesignFont.setupMessage)
            .foregroundStyle(DesignColor.textSecondary)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
            Spacer(minLength: 0)
            HairlineDivider()
            HStack {
                Spacer()
                Button("Get started") { model.goForward() }
                    .buttonStyle(.setupPrimary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 16)
        }
        .setupPagePadding()
    }

    /// Tab when no key is set: this page shows how Cotabby works, and a later one is for setting the key.
    private var acceptKey: String { settings.setupTryItKeys.hintLabel ?? "Tab" }

    private var example: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            (Text("Thanks for ").fontWeight(.medium).foregroundColor(DesignColor.text)
                + Text("the quick reply!").foregroundColor(DesignColor.suggestion))
                .font(DesignFont.setupExample)
            DesignKeycap(label: acceptKey)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("You type: Thanks for. Cotabby suggests: the quick reply!")
    }
}
