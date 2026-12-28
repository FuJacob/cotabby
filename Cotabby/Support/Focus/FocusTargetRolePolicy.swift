import Foundation

/// Names the focused Accessibility roles that are controls or containers rather than text fields, so
/// an unsupported focus can say "Focused AXButton is not a text input." instead of describing a
/// broken text field.
///
/// This words the reason and nothing else. `FocusSnapshotResolver` still searches around every focused
/// element, because some hosts report focus on a window, group or row while the user types in an editor
/// inside it, and the role alone cannot rule that out.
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

    /// True when the role itself explains why nothing could be typed there.
    static func isNonTextRole(_ role: String) -> Bool {
        nonTextRoles.contains(role)
    }

    static func nonTextInputReason(role: String) -> String {
        "Focused \(role) is not a text input."
    }
}
