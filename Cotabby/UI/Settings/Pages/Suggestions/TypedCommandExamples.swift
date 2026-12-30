import SwiftUI

// File overview:
// A few things to type after a slash, with what each gives. The results come from the real `MacroEngine`,
// and a test types each one a key at a time, so the page cannot show something that does not work.

struct TypedCommandExample: Identifiable, Equatable {
    /// Without the slash.
    let input: String
    let result: String

    var id: String { input }

    /// One or two of each kind. A space or a "$" ends a command, so conversions are written with an arrow.
    static let inputs = ["tmrw", "next-fri", "5+5=", "10km->mi", "100usd->eur", "dice"]

    static func all(engine: MacroEngine) -> [TypedCommandExample] {
        inputs.compactMap { input in
            engine.evaluate(input).map {
                // One roll would look like the answer, so this one says what it picks from.
                TypedCommandExample(input: input, result: input == "dice" ? "1 to 6" : $0.insertionText)
            }
        }
    }

    static func howTo(acceptKey: String?) -> String {
        guard let acceptKey else {
            return "Type one in any text field. To insert the result, first set an accept key in Apps & Keys."
        }
        return "Type one in any text field, then press \(acceptKey). Currency uses rough rates."
    }
}

struct TypedCommandExampleRows: View {
    let acceptKey: String?

    var body: some View {
        ForEach(TypedCommandExample.all(engine: .standard())) { example in
            HStack(spacing: DesignSpacing.edge) {
                Text("/\(example.input)").font(DesignFont.caption.monospaced()).foregroundStyle(DesignColor.text)
                Spacer(minLength: 0)
                Text(example.result).font(DesignFont.body).foregroundStyle(DesignColor.textSecondary)
            }
            .frame(minHeight: DesignSpacing.rowHeight)
            .accessibilityElement(children: .combine)
        }
        SettingsSheetNote(text: TypedCommandExample.howTo(acceptKey: acceptKey))
    }
}
