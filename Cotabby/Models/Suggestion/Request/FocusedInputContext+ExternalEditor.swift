import CoreGraphics
import Foundation

/// File overview:
/// A synthetic `FocusedInputContext` for editors the app can see only through the bridge
/// (`ExternalEditorBridgeCoordinator`), not through Accessibility.
///
/// Why this exists:
/// `SuggestionRequestFactory` and every generation engine already speak `FocusedInputContext`. The
/// AX-authored initializer fills caret geometry, host text metrics, field style, and security
/// flags because the normal pipeline needs them to *render* a ghost overlay. The bridge needs none
/// of that: Neovim renders the ghost, and Cotabby only needs the two text windows (prefix/suffix)
/// plus enough surface identity to classify the app. Rather than fork the request factory or teach
/// the engines about a second context type, this initializer builds the same value with neutral
/// geometry and the real text.
///
/// Ownership and lifetime:
/// The value is created per request by the bridge coordinator and is immutable afterwards, exactly
/// like the AX path. It is never stored beyond one generation, so there is no stale-geometry
/// hazard. Every field that would describe pixels or AX identity is left empty or estimated, which
/// is honest: the bridge must not pretend to know a caret rectangle it never read.
extension FocusedInputContext {
    nonisolated init(
        externalEditorPrefix prefix: String,
        trailingText: String,
        applicationName: String,
        bundleIdentifier: String,
        windowTitle: String?,
        generation: UInt64
    ) {
        self.applicationName = applicationName
        self.bundleIdentifier = bundleIdentifier
        // No AX process/element identifies a buffer. The real identity lives in the plugin's
        // `sequence`, which the coordinator compares explicitly; these fields only satisfy the
        // value's shape.
        self.processIdentifier = 0
        self.elementIdentifier = "cotabby.external-editor"
        self.role = "AXTextArea"
        self.subrole = nil
        self.caretRect = .zero
        self.inputFrameRect = nil
        // Estimated, not exact: there is no measurement behind this value.
        self.caretQuality = .estimated
        self.caretSource = "external-editor"
        self.observedCharWidth = nil
        self.observedContentEdges = nil
        self.precedingText = prefix
        self.trailingText = trailingText
        // A collapsed selection at the caret. Located in UTF-16 units to match `NSRange`, which is
        // what the acceptance path expects even though the bridge does its own chunking.
        self.selection = NSRange(location: (prefix as NSString).length, length: 0)
        // Bridge contexts are always ordinary text; the plugin must never forward a secure field.
        self.isSecure = false
        self.isWebContentField = false
        self.resolvedFieldStyle = nil
        self.hostTextMetrics = nil
        self.elementFrameRect = nil
        self.hostMarkedTextRange = nil
        self.windowTitle = windowTitle
        self.fieldPlaceholder = nil
        self.focusedURLString = nil
        self.isIntegratedTerminal = false
        self.focusChangeSequence = generation
        self.generation = generation
    }
}
