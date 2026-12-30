import SwiftUI

/// File overview:
/// Choosing the endpoint's model: the ones known to suit suggestions first, then whatever else the server
/// has, then the ones that will not work well. A model the server does not list can be typed.
struct EndpointModelSheet: View {
    @ObservedObject var editor: EndpointEditor
    @ObservedObject var settings: SuggestionSettingsModel
    @ObservedObject var connection: OpenAICompatibleConnectionModel

    @State private var typedName = ""

    var body: some View {
        let choices = editor.modelChoices
        SettingsSheet(title: "Model", contentHeight: 380) {
            if editor.isDrafting { EngineNote(text: "Your choice is used once you press Connect.") }
            if !choices.recommended.isEmpty {
                SettingsGroup(title: "Recommended") {
                    rows(choices.recommended, note: "A good fit for suggestions")
                }
            }
            if !choices.others.isEmpty {
                SettingsGroup(title: choices.recommended.isEmpty ? "On this endpoint" : "Everything else on this endpoint") {
                    rows(choices.others)
                }
            }
            if !choices.reasoningOnly.isEmpty {
                SettingsGroup(title: "Won't work well") {
                    rows(
                        choices.reasoningOnly, note: "Always thinks first, so suggestions come back empty",
                        isDiscouraged: true
                    )
                }
            }
            listStatus
            typedModel
        }
    }

    private func rows(_ models: [String], note: String? = nil, isDiscouraged: Bool = false) -> some View {
        ForEach(models, id: \.self) { model in
            EngineRow(title: model, note: note, isDimmed: isDiscouraged) {
                if model == editor.modelName {
                    EngineCheckLabel(text: "In use")
                } else {
                    Button(isDiscouraged ? "Use anyway" : "Use") { editor.pickModel(model) }
                        .buttonStyle(.designPlain)
                        .accessibilityLabel("Use \(model)")
                }
            }
        }
    }

    /// Why the list is short or empty.
    @ViewBuilder
    private var listStatus: some View {
        if editor.isDrafting {
            EngineNote(text: "Connect to see the models on this endpoint.")
        } else if connection.state == .connecting {
            EngineNote(text: "Getting the list of models…")
        } else if connection.models.isEmpty {
            if connection.lacksModelList {
                EngineNote(text: "This endpoint doesn't list its models. Type a model ID below.")
            } else if let error = connection.state.failureDetail {
                EngineProblemText(text: error)
            } else {
                EngineNote(text: "No models found on this endpoint yet.")
            }
        }
    }

    private var typedModel: some View {
        SettingsGroup(title: "Another model") {
            if !editor.modelName.isEmpty, !isListed {
                EngineRow(title: editor.modelName, note: "Not in the list above") { EngineCheckLabel(text: "In use") }
            }
            EngineInputField(
                accessibilityName: "Model ID", prompt: "Type a model ID, like qwen3.5:2b",
                text: $typedName, actionTitle: "Use", onSubmit: useTypedName
            )
            if !editor.modelName.isEmpty {
                EngineRow(title: "Let Cotabby pick", note: "Clears your choice. Cotabby picks one the next time you connect") {
                    Button("Clear choice") { editor.pickModel("") }.buttonStyle(.designQuiet)
                }
            }
        }
    }

    private var isListed: Bool {
        let choices = editor.modelChoices
        return (choices.recommended + choices.others + choices.reasoningOnly).contains(editor.modelName)
    }

    private func useTypedName() {
        let name = typedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        editor.pickModel(name)
        typedName = ""
    }
}
