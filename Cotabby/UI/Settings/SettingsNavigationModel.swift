import Combine
import SwiftUI

/// File overview:
/// Navigation state for the Settings window: the page that is open and the setting, if any, that search or
/// a link wants pointed out. Owned by `SettingsCoordinator`, so a setting can be asked for before the window
/// exists, and shared with the sidebar and the pages so a search hit lands on the exact row: open its page,
/// scroll to the row, and pulse it briefly.
///
/// The highlight is deliberately transient. It exists to answer "where did search drop me?",
/// not to become persistent selection state, so `reveal` schedules its own clear and opening a page by
/// hand cancels it immediately.
@MainActor
final class SettingsNavigationModel: ObservableObject {
    @Published private(set) var page: SettingsPage = .home
    /// The setting search navigated to, while its arrival pulse is active. Distributed to rows
    /// through the `settingsHighlightedItem` environment value.
    @Published private(set) var highlightedItem: SettingsItem?

    private var highlightClearTask: Task<Void, Never>?

    /// How long the arrival pulse stays before fading. Long enough to catch the eye after the
    /// page switch and scroll settle, short enough to never read as a stuck selection.
    private static let highlightDuration: Duration = .seconds(2.4)
    /// Long enough for SwiftUI to draw once without the highlight, too short to notice.
    private static let repeatGap: Duration = .milliseconds(50)

    /// Opens a page from the sidebar or a link. Cancels any in-flight highlight, so a stale pulse cannot
    /// replay when the user later returns to the page it was on.
    func show(_ page: SettingsPage) {
        cancelHighlight()
        self.page = page
    }

    /// Search navigation: opens the item's page and pulses the row. The page's layout watches
    /// `highlightedItem` to perform the scroll.
    ///
    /// SwiftUI reacts only to a changed value, so asking again for the item already highlighted clears
    /// it for a moment first. Otherwise the page would neither scroll back nor reopen its group.
    func reveal(_ item: SettingsItem) {
        page = item.row.page
        let isRepeat = highlightedItem == item
        highlightedItem = isRepeat ? nil : item

        highlightClearTask?.cancel()
        highlightClearTask = Task { [weak self] in
            if isRepeat {
                try? await Task.sleep(for: Self.repeatGap)
                guard !Task.isCancelled else { return }
                self?.highlightedItem = item
            }
            try? await Task.sleep(for: Self.highlightDuration)
            guard !Task.isCancelled else { return }
            self?.highlightedItem = nil
        }
    }

    /// The window closed. Whatever it was pointing out must not replay when it opens again.
    func windowDidClose() {
        cancelHighlight()
    }

    private func cancelHighlight() {
        highlightClearTask?.cancel()
        highlightClearTask = nil
        highlightedItem = nil
    }
}

// MARK: - Highlight environment

/// The item whose arrival pulse is active, distributed as a plain environment value (rather than
/// the model object) so rows re-render only when the value actually changes.
private struct SettingsHighlightedItemKey: EnvironmentKey {
    static let defaultValue: SettingsItem? = nil
}

extension EnvironmentValues {
    var settingsHighlightedItem: SettingsItem? {
        get { self[SettingsHighlightedItemKey.self] }
        set { self[SettingsHighlightedItemKey.self] = newValue }
    }
}

private struct ShowSettingsPageKey: EnvironmentKey {
    static let defaultValue: (SettingsPage) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Opens another page of the window.
    var showSettingsPage: (SettingsPage) -> Void {
        get { self[ShowSettingsPageKey.self] }
        set { self[ShowSettingsPageKey.self] = newValue }
    }
}

private struct IsSearchingSettingsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the window's search field has the keyboard or its results cover the page.
    var isSearchingSettings: Bool {
        get { self[IsSearchingSettingsKey.self] }
        set { self[IsSearchingSettingsKey.self] = newValue }
    }
}
