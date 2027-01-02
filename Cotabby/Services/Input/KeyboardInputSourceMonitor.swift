import Carbon.HIToolbox
import Foundation
import Logging

/// File overview:
/// Tracks whether the active keyboard input source is a *composing* IME (Japanese kana, Chinese,
/// Korean, Vietnamese, ...). `SuggestionInserter` reads this to pick an IME-safe way to commit an
/// accepted suggestion: a synthetic Unicode keystroke gets re-absorbed into composition by an active
/// IME (the keycode-0 event re-enters the input method instead of landing as literal text), so when
/// this is true the inserter writes through Accessibility / paste instead. The classification rule is
/// the pure `CompositionInputModeClassifier`; this type owns the live read and the change subscription.
/// The suggestion card reads it too, to look for a candidate list only when there can be one
/// (`InputMethodWindowLocator`).
///
/// Out-of-process, Cotabby cannot inspect another app's `NSTextInputContext` or marked range, so the
/// only robust signal is which input source is selected. We read it via Text Input Sources (TIS) and
/// refresh on the distributed `kTISNotifySelectedKeyboardInputSourceChanged` notification, which fires
/// on every input-source AND mode switch (each IME mode is its own selectable source). Caching there
/// keeps `isComposingIMEActive` a synchronous, allocation-free read on the accept path.
@MainActor
final class KeyboardInputSourceMonitor {
    /// True while a composing input method is selected. Cached; refreshed on the input-source change
    /// notification, so reads at accept time are cheap and (since switching sources fires the
    /// notification first) current.
    private(set) var isComposingIMEActive = false
    /// Primary language of the selected input source (for example "uk" for the Ukrainian layout),
    /// or nil when it reports none. The spelling-dictionary resolver uses it only as a tie-breaker
    /// when the surrounding text cannot decide the language.
    private(set) var primaryLanguageTag: String?

    private var observer: NSObjectProtocol?

    init() {
        refresh()
        // Mirror `PowerSourceMonitor`'s observer pattern: delivered on the main queue, so the
        // MainActor-isolated callback runs without an extra hop under the project's main-actor
        // default isolation.
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.selectedInputSourceChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Same main-queue delivery contract as above; assumeIsolated makes it checkable.
            MainActor.assumeIsolated {
                self?.handleInputSourceChanged()
            }
        }
    }

    deinit {
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    /// `kTISNotifySelectedKeyboardInputSourceChanged` bridged to a `Notification.Name`.
    private static let selectedInputSourceChangedNotification = Notification.Name(
        kTISNotifySelectedKeyboardInputSourceChanged as String
    )

    private func handleInputSourceChanged() {
        let wasComposing = isComposingIMEActive
        refresh()
        if wasComposing != isComposingIMEActive {
            CotabbyLogger.app.info("Composing IME active changed to \(self.isComposingIMEActive)")
        }
    }

    /// Reads the current keyboard input source via TIS and recomputes `isComposingIMEActive`.
    private func refresh() {
        guard let unmanagedSource = TISCopyCurrentKeyboardInputSource() else {
            isComposingIMEActive = false
            primaryLanguageTag = nil
            return
        }
        let source = unmanagedSource.takeRetainedValue()
        primaryLanguageTag = Self.firstLanguage(source)

        let isKeyboardLayout = Self.stringProperty(source, kTISPropertyInputSourceType)
            == (kTISTypeKeyboardLayout as String)
        let inputModeID = Self.stringProperty(source, kTISPropertyInputModeID)

        isComposingIMEActive = CompositionInputModeClassifier.isComposingInputMode(
            isKeyboardLayout: isKeyboardLayout,
            inputModeID: inputModeID
        )
    }

    /// The first entry of `kTISPropertyInputSourceLanguages`, a CFArray of BCP 47 tags ordered by
    /// how well the source supports each language; the first is the one it is made for.
    private static func firstLanguage(_ source: TISInputSource) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else {
            return nil
        }
        let languages = Unmanaged<CFArray>.fromOpaque(pointer).takeUnretainedValue() as? [String]
        return languages?.first
    }

    /// Reads a CFString-valued TIS property as a Swift `String`. `TISGetInputSourceProperty` returns a
    /// non-owning `void *` into the source, so the value is bridged with `takeUnretainedValue()`.
    private static func stringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, key) else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }
}
