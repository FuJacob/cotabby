import Foundation

/// What Cotabby does about a misspelled word, as the one choice the page shows.
///
/// It is stored as separate switches (see `TypoGate`): one makes Cotabby notice misspelled words at all,
/// and the other two do nothing without it. As switches they allow combinations that mean the same, so the
/// page offers the four outcomes instead, and with "Fix it" a switch for the one thing left to decide: whether
/// a word Space does not fix is offered. The stored settings stay as they are, because the current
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
        switch choice {
        case .ignore:
            break
        case .stayQuiet, .offerFix:
            setOfferTypoCorrections(choice == .offerFix)
            setAutomaticallyFixTypos(false)
        case .fix:
            // Space never fixes a word ended by punctuation, so that one is offered, unless the user already had
            // fixing without offers before turning typos off. The page has a switch for it.
            if !automaticallyFixTypos { setOfferTypoCorrections(true) }
            setAutomaticallyFixTypos(true)
        }
        setSuppressCompletionsOnTypo(choice != .ignore)
    }
}
