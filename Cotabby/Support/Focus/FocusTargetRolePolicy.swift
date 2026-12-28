import Foundation

/// Distinguishes focused Accessibility roles that can wrap a real text field from chrome that
/// never will.
///
/// Chromium and Electron often focus an `AXGroup` or `AXWebArea` wrapper several levels above
/// the editor, so those roles still go through the nearby/descendant candidate search.
/// Buttons, links, checkboxes, the application itself, windows, and similar chrome do not:
/// walking their descendants just spends AX traffic and, on a lock screen, never finds a field.
enum FocusTargetRolePolicy {
    private static let nonTextRoles: Set<String> = [
        "AXApplication",
        "AXWindow",
        "AXSheet",
        "AXDrawer",
        "AXButton",
        "AXPopUpButton",
        "AXCheckBox",
        "AXRadioButton",
        "AXLink",
        "AXImage",
        "AXStaticText",
        "AXMenu",
        "AXMenuBar",
        "AXMenuItem",
        "AXToolbar",
        "AXOutline",
        "AXRow",
        "AXCell",
        "AXTab",
        "AXTabGroup",
        "AXSlider",
        "AXIncrementor",
        "AXScrollBar",
        "AXSplitter",
        "AXProgressIndicator",
        "AXBusyIndicator",
        "AXValueIndicator",
        "AXColorWell",
        "AXDisclosureTriangle"
    ]

    /// True when the resolver should still search nearby and descendant nodes for an editor.
    static func shouldSearchNearbyTextTarget(role: String) -> Bool {
        !nonTextRoles.contains(role)
    }

    /// Roles that are chrome when merely selected, but can host the field editor while a row
    /// or cell is being renamed or edited (Finder, Mail, outline and table views). The nearby
    /// search stays off for them because it also walks ancestors and siblings, which can pick
    /// up an editor in a different row. Only descendants of the focused row or cell qualify.
    private static let descendantEditorRoles: Set<String> = [
        "AXRow",
        "AXCell"
    ]

    /// True when an excluded role may still contain the editor as a descendant.
    static func shouldSearchDescendantEditor(role: String) -> Bool {
        descendantEditorRoles.contains(role)
    }

    static func nonTextInputReason(role: String) -> String {
        "Focused \(role) is not a text input."
    }
}
