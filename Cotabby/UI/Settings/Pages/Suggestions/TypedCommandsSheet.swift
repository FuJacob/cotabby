import SwiftUI

// File overview:
// Everything that can be typed after a slash, with what it gives. The results come from the real
// `MacroEngine`, so this list cannot promise something Cotabby would not insert.

struct TypedCommandGroup: Identifiable, Equatable {
    struct Example: Identifiable, Equatable {
        /// Without the slash.
        let input: String
        let result: String

        var id: String { input }
    }

    let title: String
    let note: String
    let examples: [Example]

    var id: String { title }

    static func all(engine: MacroEngine) -> [TypedCommandGroup] {
        /// An example the engine does not understand is left out rather than shown with a made-up result.
        func examples(_ inputs: [String]) -> [Example] {
            inputs.compactMap { input in
                engine.evaluate(input).map { Example(input: input, result: $0.insertionText) }
            }
        }
        /// Random ones say what they pick from, since any one result would look like the answer.
        func described(_ inputs: [(input: String, result: String)]) -> [Example] {
            inputs.filter { engine.evaluate($0.input) != nil }.map { Example(input: $0.input, result: $0.result) }
        }
        return [
            TypedCommandGroup(
                title: "Math", note: "Works with + - * / ^, parentheses, decimals and percent.",
                examples: examples(["5+5=", "2^10=", "(3+4)*5=", "100*15%=", "12/4="])
            ),
            TypedCommandGroup(
                title: "Units", note: "Length, weight, temperature and volume.",
                examples: examples(["10km to mi", "100f to c", "5ft to m", "2lb to kg", "3cup to ml"])
            ),
            TypedCommandGroup(
                title: "Currency", note: "Uses rough rates built into Cotabby, so it works offline but isn't exact.",
                examples: examples(["$100 to eur", "50gbp to jpy", "100 dollars to yen", "$25 to cad"])
            ),
            TypedCommandGroup(
                title: "Dates and times", note: "Add (iso), (long), (short) or (24h) to change how it's written.",
                examples: examples([
                    "today", "now", "tmrw", "next-fri", "+3d", "+1week", "today(iso)", "today(long)", "now(24h)"
                ])
            ),
            TypedCommandGroup(
                title: "Random", note: "A new pick every time.",
                examples: described([
                    ("dice", "1 to 6"), ("d20", "1 to 20"), ("random", "0 to 100"), ("random(100)", "1 to 100"),
                    ("random(1,6)", "Any number in that range"), ("coin", "Heads or Tails"), ("uuid", "A new unique ID")
                ])
            )
        ]
    }

    static func howTo(acceptKey: String?) -> String {
        guard let acceptKey else {
            return "Type one in any text field. To insert the result, first set an accept key in Apps & Keys."
        }
        return "Type one in any text field, then press \(acceptKey)."
    }
}

struct TypedCommandsSheet: View {
    let acceptKey: String?

    @State private var groups: [TypedCommandGroup] = []

    var body: some View {
        SettingsSheet(
            title: "Dates, math and units", subtitle: TypedCommandGroup.howTo(acceptKey: acceptKey),
            contentHeight: 400
        ) {
            ForEach(groups) { group in
                SettingsGroup(title: group.title, isFirst: group.id == groups.first?.id) {
                    Text(group.note)
                        .font(DesignFont.caption)
                        .foregroundStyle(DesignColor.textSecondary)
                        .padding(.bottom, DesignSpacing.tight)
                    ForEach(group.examples, content: exampleRow)
                }
            }
        }
        // Once per opening, so the examples do not change while someone reads them.
        .onAppear { groups = TypedCommandGroup.all(engine: .standard()) }
    }

    private func exampleRow(_ example: TypedCommandGroup.Example) -> some View {
        HStack(spacing: DesignSpacing.edge) {
            Text("/\(example.input)").font(DesignFont.caption.monospaced()).foregroundStyle(DesignColor.text)
            Spacer(minLength: 0)
            Text(example.result).font(DesignFont.body).foregroundStyle(DesignColor.textSecondary)
        }
        .frame(minHeight: DesignSpacing.rowHeight)
        .accessibilityElement(children: .combine)
    }
}
