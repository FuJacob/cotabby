import SwiftUI

/// Chooses what writes suggestions. Nothing is saved until Continue, and an engine that needs a model or a
/// connection is saved only on the next page.
struct SetupEnginePage: View {
    @ObservedObject var model: SetupModel
    @ObservedObject private var appleIntelligence: FoundationModelAvailabilityService

    init(model: SetupModel) {
        self.model = model
        appleIntelligence = model.services.appleIntelligence
    }

    var body: some View {
        SetupPageLayout(
            title: "Next, pick what writes for you", message: Text("You can change this anytime in Settings.")
        ) {
            SetupSection {
                Text("Suggestions come from")
                    .font(DesignFont.caption.weight(.medium))
                    .foregroundStyle(DesignColor.textSecondary)
                    .padding(.bottom, 5)
                    .accessibilityAddTraits(.isHeader)
                choice(.appleIntelligence, note: SetupCopy.appleIntelligenceNote(appleIntelligence.state))
                choice(.llamaOpenSource, note: "A model you download. Works offline")
                choice(.openAICompatible, note: "Ollama, LM Studio, OpenAI and more")
            }
        } footer: {
            SetupFooter(
                model: model, canContinue: isAvailable(model.engine),
                setUpLater: model.setUpLater, onContinue: model.confirmEngine
            )
        }
        // It may have been turned on in System Settings since the app last looked.
        .onAppear { appleIntelligence.refresh() }
    }

    private func choice(_ engine: SuggestionEngineKind, note: String) -> some View {
        SetupChoiceRow(
            title: engine.displayLabel, note: note,
            isSelected: engine == model.engine, isAvailable: isAvailable(engine),
            choose: { model.chooseEngine(engine) }, accessory: { EmptyView() }
        )
    }

    private func isAvailable(_ engine: SuggestionEngineKind) -> Bool {
        SuggestionEngineSelectionPolicy.isSelectable(engine, foundationModelAvailable: appleIntelligence.isAvailable)
    }
}

/// One of a few choices on a page: a check, a name with a note, and sometimes a status or button on the right.
struct SetupChoiceRow<Accessory: View>: View {
    /// How far the background reaches past the page's text on both sides.
    static var outset: CGFloat { 12 }

    let title: String
    let note: String
    /// The note says what went wrong.
    var isNoteProblem = false
    /// The whole problem, when the note has room for only some of it.
    var help = ""
    let isSelected: Bool
    var isAvailable = true
    let choose: () -> Void
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(spacing: DesignSpacing.medium) {
            // The accessory can be a button itself, so it sits beside this one and not in its label.
            Button(action: choose) { label }
                .buttonStyle(.plain)
                .disabled(!isAvailable)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            accessory().font(DesignFont.body).padding(.trailing, Self.outset)
        }
        .background(
            isSelected ? DesignColor.selection : .clear,
            in: RoundedRectangle(cornerRadius: DesignRadius.box, style: .continuous)
        )
        .padding(.horizontal, -Self.outset)
        .help(help)
    }

    private var label: some View {
        HStack(spacing: 0) {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DesignColor.text)
                .opacity(isSelected ? 1 : 0)
                .frame(width: 28, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(DesignFont.body).foregroundStyle(DesignColor.text)
                Text(note)
                    .font(DesignFont.caption)
                    .foregroundStyle(isNoteProblem ? DesignColor.attentionText : DesignColor.textSecondary)
                    .lineLimit(1)
            }
            .opacity(isAvailable ? 1 : 0.5)
            Spacer(minLength: 0)
        }
        .padding(.leading, Self.outset)
        .frame(maxWidth: .infinity, minHeight: 54)
        .contentShape(Rectangle())
    }
}
