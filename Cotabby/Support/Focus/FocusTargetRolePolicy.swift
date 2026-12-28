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

/// Chooses which descendant of a focused row or cell is the editor.
///
/// A selected row can expose several editable controls. The first fully capable descendant
/// is not necessarily the one with keyboard focus, so a focused descendant wins. When no
/// descendant reports focus, a single capable editor is still accepted: some hosts leave
/// AXFocused unset on the field inside the row. Several capable descendants and no focused
/// one is ambiguous, and guessing would suggest into the wrong field.
enum FocusDescendantEditorSelection {
    struct Candidate: Equatable {
        var isFocused: Bool
        var hasFullCapabilities: Bool
    }

    static func selectedIndex(_ candidates: [Candidate]) -> Int? {
        let focused = candidates.indices.filter { candidates[$0].isFocused }
        if focused.count == 1 {
            return candidates[focused[0]].hasFullCapabilities ? focused[0] : nil
        }
        if focused.count > 1 {
            let focusedCapable = focused.filter { candidates[$0].hasFullCapabilities }
            return focusedCapable.count == 1 ? focusedCapable[0] : nil
        }
        let capable = candidates.indices.filter { candidates[$0].hasFullCapabilities }
        return capable.count == 1 ? capable[0] : nil
    }
}
