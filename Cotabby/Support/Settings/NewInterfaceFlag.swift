import Foundation

/// File overview:
/// The one switch for the redesigned interface. Every redesigned surface asks this, so the pieces can
/// merge to `main` one at a time while the shipped app keeps the current interface, and the whole
/// redesign turns on (and the old views get deleted) in one place.
///
/// Off in the released app and on in `Cotabby Dev`. Either build can be overridden, which takes effect
/// at the next launch:
///
///     defaults write com.jacobfu.tabby.dev cotabbyNewInterfaceEnabled -bool NO
///
/// It is read once per launch because the menu bar scene is built once: a value that changed midway
/// could leave both menus, or neither, on screen.
nonisolated enum NewInterfaceFlag {
    static let defaultsKey = "cotabbyNewInterfaceEnabled"

    static let isEnabled = isEnabled(in: .standard)

    static var defaultValue: Bool {
        #if COTABBY_DEV
        true
        #else
        false
        #endif
    }

    /// `object(forKey:)` first, because `bool(forKey:)` cannot tell "never set" from "set to NO".
    static func isEnabled(in defaults: UserDefaults, defaultValue: Bool = defaultValue) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultValue }
        return defaults.bool(forKey: defaultsKey)
    }
}
