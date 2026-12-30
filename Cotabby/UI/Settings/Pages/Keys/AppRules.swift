import Foundation

// File overview:
// The table of apps on Apps & Keys. Being turned off in an app and having its own keys are stored as two
// lists; people think of them as one app with its settings, so they are joined here.

struct AppRule: Identifiable, Equatable {
    let bundleIdentifier: String
    let name: String
    var isOff = false
    /// Nil keys inherit the ones used everywhere.
    var acceptKey: SuggestionShortcutBindingSettings?
    var acceptAllKey: SuggestionShortcutBindingSettings?

    var id: String { bundleIdentifier }

    static func joined(disabled: [DisabledApplicationRule], overrides: [PerAppShortcutOverride]) -> [AppRule] {
        let off = Set(disabled.map(\.bundleIdentifier))
        let withKeys = overrides.map {
            AppRule(
                bundleIdentifier: $0.bundleIdentifier, name: $0.displayName, isOff: off.contains($0.bundleIdentifier),
                acceptKey: $0.acceptance, acceptAllKey: $0.fullAcceptance
            )
        }
        let known = Set(overrides.map(\.bundleIdentifier))
        let onlyOff = disabled.filter { !known.contains($0.bundleIdentifier) }.map {
            AppRule(bundleIdentifier: $0.bundleIdentifier, name: $0.displayName, isOff: true)
        }
        return (withKeys + onlyOff).sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.bundleIdentifier < $1.bundleIdentifier : order == .orderedAscending
        }
    }

    /// The apps that can still be added.
    static func unlisted(
        _ apps: [ApplicationBundleMetadata], in rules: [AppRule]
    ) -> [ApplicationBundleMetadata] {
        let listed = Set(rules.map(\.bundleIdentifier))
        return apps.filter { !listed.contains($0.bundleIdentifier) }
    }
}

/// What one key is set to in one app.
enum AppKeyChoice: Equatable {
    case same
    case noKey
    case key(String)

    init(_ binding: SuggestionShortcutBindingSettings?) {
        guard let binding else {
            self = .same
            return
        }
        self = binding.isBound ? .key(binding.label) : .noKey
    }

    var label: String {
        switch self {
        case .same: return "Same"
        case .noKey: return "None"
        case .key(let label): return label
        }
    }
}

/// The two keys an app can have of its own.
enum AppKeySlot: Hashable {
    case accept
    case acceptAll

    var action: ShortcutAction {
        switch self {
        case .accept: return .acceptWord
        case .acceptAll: return .acceptEntireSuggestion
        }
    }
}

extension SuggestionSettingsModel {
    var appRules: [AppRule] { AppRule.joined(disabled: disabledAppRules, overrides: perAppShortcutOverrides) }

    /// Turning an app back on keeps it in the table, so a switch never makes its own row disappear.
    func setSuggests(_ isOn: Bool, in app: AppRule) {
        guard isOn else {
            disableApplication(bundleIdentifier: app.bundleIdentifier, displayName: app.name)
            return
        }
        addPerAppShortcutApp(bundleIdentifier: app.bundleIdentifier, displayName: app.name)
        removeDisabledApplication(bundleIdentifier: app.bundleIdentifier)
    }

    func removeAppRule(_ app: AppRule) {
        removePerAppOverride(bundleIdentifier: app.bundleIdentifier)
        removeDisabledApplication(bundleIdentifier: app.bundleIdentifier)
    }

    /// Nil goes back to the key used everywhere; `.unbound` means no key in this app.
    func setKey(_ binding: SuggestionShortcutBindingSettings?, for slot: AppKeySlot, in app: AppRule) {
        switch (slot, binding) {
        case (.accept, nil): clearPerAppAcceptKey(bundleIdentifier: app.bundleIdentifier)
        case (.acceptAll, nil): clearPerAppFullAcceptKey(bundleIdentifier: app.bundleIdentifier)
        case (.accept, let binding?):
            setPerAppAcceptKey(
                bundleIdentifier: app.bundleIdentifier, displayName: app.name,
                keyCode: binding.keyCode, modifiers: binding.modifiers, label: binding.label
            )
        case (.acceptAll, let binding?):
            setPerAppFullAcceptKey(
                bundleIdentifier: app.bundleIdentifier, displayName: app.name,
                keyCode: binding.keyCode, modifiers: binding.modifiers, label: binding.label
            )
        }
    }
}
