import Foundation

/// File overview:
/// Recognizes web text the user can select but not type in, where a suggestion could never be
/// inserted. The reported case is GitHub's file view: a `<textarea aria-readonly="true">` laid over
/// the code so the reader gets a caret, which Accessibility reports as an ordinary focused text area.
///
/// Calling a field read-only that is not takes the writer's completions away, so this judges only
/// fields where Accessibility states the restriction outright, and that is Chromium alone (browsers
/// and Electron apps). Its source, checked from version 100 to 2027-01, says:
///
///   - `AXValue` is settable on a text field exactly when the page puts no restriction on it. Both
///     `readonly` and `aria-readonly="true"` are restrictions. Chromium answers through two methods,
///     an old and a new one, and AppKit reports "settable" when either says so.
///   - A `contenteditable` without a text box role also reports `AXTextArea`, but the old method says
///     no for it although the user types in it. `AXOwns` keeps those out: Chromium lists it only for
///     its own text field roles, where the two methods agree.
///   - `aria-disabled` on a field or anything around it is a restriction too, and can sit around
///     fields that still take typing. `AXEnabled` is false for those, and for an element that has gone.
///   - The browser's own fields (the address bar) list the same attributes, but other code decides
///     what they answer, so only fields inside a page are judged.
///
/// Everywhere else the answers do not settle it, so those fields are left alone. WebKit ignores
/// `aria-readonly` on a text area and calls GitHub's settable. An AppKit view that overrides only its
/// role and value, as Ghostty's terminal does, reports a value that cannot be set while it takes typing.
///
/// Pure: `FocusSnapshotResolver` makes the Accessibility calls and asks here.
enum ReadOnlyFieldDetector {
    static let blockedReason = "This text is read-only."

    private static let ownsAttribute = "AXOwns"

    /// Whether the element is a Chromium text field, the only kind `isReadOnly` can judge. Reads the
    /// attribute list the resolver already has, so other fields cost no round trip.
    static func canJudge(attributes: Set<String>) -> Bool {
        attributes.contains(ownsAttribute) && WebContentFieldDetector.isChromiumElement(attributes)
    }

    /// Whether a field that `canJudge` accepted is read-only.
    ///
    /// Each closure is at least one round trip to the host and runs only while the answer is still
    /// open, so a field the user can type in costs the first one alone. Nil means the host did not
    /// answer, which is never evidence.
    static func isReadOnly(
        isValueSettable: () -> Bool?,
        isEnabled: () -> Bool?,
        isInWebPage: () -> Bool
    ) -> Bool {
        isValueSettable() == false && isEnabled() == true && isInWebPage()
    }
}
