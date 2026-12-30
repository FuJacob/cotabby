import Foundation

/// What Cotabby does about a misspelled word, as the one choice the page shows.
///
/// It is stored as separate switches (see `TypoGate`): one makes Cotabby notice misspelled words at all,
/// and the other two do nothing without it. As switches they allow combinations that mean the same, so the
/// page offers the four outcomes instead. The stored settings stay as they are, because the current
/// Settings window and the suggestion pipeline still use them.
enum MisspellingChoice: String, CaseIterable, Hashable {
    case ignore
    case stayQuiet
    case offerFix
    case fix

    var title: String {
        switch self {
        case .ignore: return "Ignore it"
        case .stayQuiet: return "Stay quiet"
        case .offerFix: return "Offer a fix"
        case .fix: return "Fix it"
        }
    }

    init(noticesTypos: Bool, offersFixes: Bool, fixesAutomatically: Bool) {
        if !noticesTypos {
            self = .ignore
        } else if fixesAutomatically {
            // Fixing on Space comes before offering, so with both on this is what people see.
            self = .fix
        } else {
            self = offersFixes ? .offerFix : .stayQuiet
        }
    }
}

extension SuggestionSettingsModel {
    var misspellingChoice: MisspellingChoice {
        MisspellingChoice(
            noticesTypos: suppressCompletionsOnTypo, offersFixes: offerTypoCorrections,
            fixesAutomatically: automaticallyFixTypos
        )
    }

    func setMisspellingChoice(_ choice: MisspellingChoice) {
        // Choosing what is already chosen must not rewrite a combination made in the current window.
        guard choice != misspellingChoice else { return }
        // "Ignore it" leaves the other two alone: they do nothing until typos are noticed again.
        if choice != .ignore {
            // A word ended by a comma is never fixed by Space, so "Fix it" still offers that one.
            setOfferTypoCorrections(choice == .offerFix || choice == .fix)
            setAutomaticallyFixTypos(choice == .fix)
        }
        setSuppressCompletionsOnTypo(choice != .ignore)
    }
}
