import SwiftUI

/// File overview:
/// What the endpoint's model menu offers: the models known to suit suggestions, then whatever else the
/// server has, then the ones that will not work well. Some services list hundreds of models, so a long
/// list is sorted into a submenu for each maker.

/// The menu's contents, apart from the view so long and odd lists are tested without drawing one.
struct EndpointModelMenu: Equatable {
    struct Section: Equatable, Identifiable {
        let title: String
        var models: [String] = []
        var makers: [Maker] = []

        var id: String { title }
    }

    /// The models named "maker/model" by the same maker.
    struct Maker: Equatable, Identifiable {
        let name: String
        let models: [String]

        var id: String { name }
    }

    /// The chosen model when no section has it. It leads the menu, so the choice in use is always there.
    let unlisted: String?
    let sections: [Section]

    /// About what fits on a screen without scrolling.
    static let longestFlatList = 30

    init(choices: OpenAICompatibleModelChoices, chosen: String) {
        var sections: [Section] = []
        if !choices.recommended.isEmpty {
            sections.append(Section(title: "Recommended", models: choices.recommended))
        }
        if !choices.others.isEmpty {
            let title = sections.isEmpty ? "On this endpoint" : "Also on this endpoint"
            sections.append(Self.section(title, models: choices.others))
        }
        if !choices.reasoningOnly.isEmpty {
            sections.append(Section(title: "Won't work well", models: choices.reasoningOnly))
        }
        self.sections = sections
        let listed = choices.recommended + choices.others + choices.reasoningOnly
        unlisted = chosen.isEmpty || listed.contains(chosen) ? nil : chosen
    }

    private static func section(_ title: String, models: [String]) -> Section {
        guard models.count > longestFlatList else { return Section(title: title, models: models) }
        let byMaker = Dictionary(grouping: models) { maker(of: $0) ?? "" }
        let makers = byMaker.keys.filter { !$0.isEmpty }.sorted()
        return Section(
            title: title,
            models: byMaker[""] ?? [],
            makers: makers.map { Maker(name: $0, models: byMaker[$0] ?? []) }
        )
    }

    /// "openai" of "openai/gpt-6-luna".
    private static func maker(of model: String) -> String? {
        guard let slash = model.firstIndex(of: "/"), slash != model.startIndex else { return nil }
        return String(model[..<slash])
    }
}

/// The items themselves, for inside a `DesignDropdown`.
struct EndpointModelMenuItems: View {
    let menu: EndpointModelMenu
    let chosen: String
    let choose: (String) -> Void
    /// Nil where a name cannot be typed: setup offers only what the endpoint lists.
    let typeName: (() -> Void)?

    var body: some View {
        if let unlisted = menu.unlisted { item(unlisted) }
        ForEach(menu.sections) { section in
            Section(section.title) {
                ForEach(section.models, id: \.self) { model in item(model) }
                ForEach(section.makers) { maker in
                    Menu(maker.name) {
                        ForEach(maker.models, id: \.self) { model in
                            item(model, title: String(model.dropFirst(maker.name.count + 1)))
                        }
                    }
                }
            }
        }
        if let typeName {
            Divider()
            Button("Type a name…", action: typeName)
        }
    }

    /// A toggle is what gives an item its checkmark, in a submenu too. Choosing the checked one again
    /// turns it off, which must not leave the endpoint without a model.
    private func item(_ model: String, title: String? = nil) -> some View {
        Toggle(title ?? model, isOn: Binding(get: { model == chosen }, set: { _ in choose(model) }))
    }
}
