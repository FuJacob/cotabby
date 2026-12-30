import Combine
import Foundation

/// File overview:
/// Remembers the last text field used outside Cotabby. Opening the menu can move focus to Cotabby
/// itself, so by the time the menu asks "can I suggest here?", the live snapshot already describes the
/// menu. `ExternalApplicationMonitor` does the same for the app in front.
///
/// `CotabbyAppEnvironment` owns the single instance for the life of the app.
@MainActor
final class ExternalFieldMonitor: ObservableObject {
    @Published private(set) var latestField: ExternalFieldSummary?

    private var subscription: AnyCancellable?

    init(snapshots: AnyPublisher<FocusSnapshot, Never>, ownBundleIdentifier: String?) {
        // The snapshot changes with every keystroke and its summary rarely does; comparing here keeps
        // an open menu from redrawing while someone types.
        subscription = snapshots
            .compactMap { ExternalFieldSummary($0, ownBundleIdentifier: ownBundleIdentifier) }
            .removeDuplicates()
            .sink { [weak self] in self?.latestField = $0 }
    }
}
