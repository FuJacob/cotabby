import Foundation

/// File overview:
/// Value types for the "Icon & Menu Bar" settings: which picture the app shows in the Dock and
/// app switcher, which glyph sits in the menu bar, and which period the menu bar word count covers.
///
/// They live together because each is a small, closed choice that the settings store persists by
/// `rawValue`, the settings pane lists through `CaseIterable`, and a presentation surface reads.
/// The raw values are persisted strings, so renaming a case is a settings migration; add new cases
/// instead of renaming old ones.

/// The picture Cotabby shows as its application icon while it is running.
///
/// `standard` leaves the bundle's own icon untouched, so a user who never opens this setting keeps
/// whatever icon the build ships with (including the red one the Dev build carries). The bundled
/// alternatives are asset-catalog images, and `custom` reads an image the user imported, which
/// `AppIconController` keeps in Application Support.
enum AppIconChoice: String, CaseIterable, Identifiable, Sendable {
    case standard
    case classic
    case blue
    case red
    case custom

    var id: String { rawValue }

    var displayLabel: String {
        switch self {
        case .standard: return "Default"
        case .classic: return "Classic"
        case .blue: return "Blue"
        case .red: return "Red"
        case .custom: return "Custom"
        }
    }

    /// Asset-catalog image for the bundled alternatives. `standard` and `custom` have none:
    /// the first uses the bundle icon, the second a file on disk.
    var assetName: String? {
        switch self {
        case .standard, .custom: return nil
        case .classic: return "AppIconChoiceClassic"
        case .blue: return "AppIconChoiceBlue"
        case .red: return "AppIconChoiceRed"
        }
    }
}

/// The template glyph drawn in the menu bar status item.
///
/// Every asset is an 18-point template image (black on transparent), so macOS tints it for light
/// and dark menu bars the same way it tints the original cat.
enum MenuBarGlyph: String, CaseIterable, Identifiable, Sendable {
    case classic
    case headPole
    case peek
    case outline
    case head
    case paw
    case pawTilted
    case pawPole
    case pawHeart

    var id: String { rawValue }

    var displayLabel: String {
        switch self {
        case .classic: return "Classic Cat"
        case .headPole: return "Cat on Pole"
        case .peek: return "Peeking Cat"
        case .outline: return "Outline"
        case .head: return "Cat Head"
        case .paw: return "Paw"
        case .pawTilted: return "Tilted Paw"
        case .pawPole: return "Paw on Pole"
        case .pawHeart: return "Heart Paw"
        }
    }

    var assetName: String {
        switch self {
        case .classic: return "MenuBarCatIcon"
        case .headPole: return "MenuBarGlyphHeadPole"
        case .peek: return "MenuBarGlyphPeek"
        case .outline: return "MenuBarGlyphOutline"
        case .head: return "MenuBarGlyphHead"
        case .paw: return "MenuBarGlyphPaw"
        case .pawTilted: return "MenuBarGlyphPawTilted"
        case .pawPole: return "MenuBarGlyphPawPole"
        case .pawHeart: return "MenuBarGlyphPawHeart"
        }
    }
}

/// Which stretch of time the menu bar word count covers.
///
/// Hiding the count is a separate stored flag (`isMenuBarWordCountVisible`), which predates this
/// type. Keeping the two apart means existing installs keep their visibility choice and default to
/// `allTime`, the number they already see; the settings pane folds both into one picker.
enum MenuBarWordCountPeriod: String, CaseIterable, Identifiable, Sendable {
    case today
    case thisWeek
    case allTime

    var id: String { rawValue }

    var displayLabel: String {
        switch self {
        case .today: return "Today"
        case .thisWeek: return "This Week"
        case .allTime: return "All Time"
        }
    }
}

/// The single picker row the settings pane shows for the word count: hidden, or one period.
/// It is only a view of the two stored values above, never persisted itself.
enum MenuBarWordCountDisplay: Hashable, Identifiable {
    case hidden
    case period(MenuBarWordCountPeriod)

    static var allCases: [MenuBarWordCountDisplay] {
        MenuBarWordCountPeriod.allCases.map(MenuBarWordCountDisplay.period) + [.hidden]
    }

    var id: String {
        switch self {
        case .hidden: return "hidden"
        case .period(let period): return period.rawValue
        }
    }

    var displayLabel: String {
        switch self {
        case .hidden: return "Don't Show"
        case .period(let period): return period.displayLabel
        }
    }
}
