import CoreGraphics
import Foundation

/// File overview:
/// Pure data models for focused-input state, AX capability support, and stale-result signatures.
/// These types let the rest of Cotabby reason about focus without depending on raw Accessibility values.

/// Immutable identity for one focused input observation.
///
/// `elementIdentifier` is still useful because it describes the AX node we resolved, but it is not
/// globally unique over time: macOS can recycle `CFHash` values after AX elements are destroyed.
/// Pairing it with `focusChangeSequence` gives async consumers a stable "same focus event" key.
nonisolated struct FocusedInputIdentity: Equatable, Sendable {
    let elementIdentifier: String
    let focusChangeSequence: UInt64
}

/// Identity of the writing session, independent of volatile AX wrapper tokens. FocusTracker
/// advances the sequence when it observes navigation; the surface facts also protect consumers
/// during a direct snapshot refresh. Requests and caches carry this immutable value only in
/// memory. The full URL distinguishes conversations on one host and is never a prompt field.
///
/// The field placeholder is deliberately absent. Hosts show it only while the field is empty, so
/// its live value flips with the text inside one session; FocusTracker's polling signature
/// already folds a genuinely different placeholder into a new `focusChangeSequence`.
nonisolated struct FocusedInputSessionIdentity: Hashable, Sendable {
    let processIdentifier: Int32
    let bundleIdentifier: String
    let focusChangeSequence: UInt64
    let focusedURLString: String?
    let windowTitle: String?

    init(
        processIdentifier: Int32,
        bundleIdentifier: String,
        focusChangeSequence: UInt64,
        focusedURLString: String?,
        windowTitle: String?
    ) {
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.focusChangeSequence = focusChangeSequence
        self.focusedURLString = focusedURLString
        self.windowTitle = Self.identifyingWindowTitle(
            windowTitle, focusedURLString: focusedURLString, bundleIdentifier: bundleIdentifier
        )
    }

    /// The window title only when it is the best conversation signal available. In a browser the
    /// title is just the tab title, which web apps rewrite on their own: Google Chat alternates it
    /// with "X messaged you" every ~2s while a notification is unread, and Gmail prefixes unread
    /// counts. Counting those flashes as navigation tore the suggestion down and restarted screen
    /// capture every time. A browser field's URL names the conversation when Accessibility exposes
    /// one (Google Chat's composer sits too deep for the bounded URL climb, so the browser check is
    /// needed too), and a host that keeps one URL across conversations is still caught by the
    /// changed-screen-text signal. Native fields outside browsers keep the title as their signal.
    static func identifyingWindowTitle(
        _ windowTitle: String?, focusedURLString: String?, bundleIdentifier: String
    ) -> String? {
        guard focusedURLString == nil, !BrowserAppDetector.isBrowser(bundleIdentifier: bundleIdentifier) else {
            return nil
        }
        return windowTitle
    }

    /// True when this identity, read from a live poll, still describes the writing session
    /// `previous` was captured in.
    ///
    /// This is the comparison every consumer of a *live* snapshot must use instead of `==`. The
    /// process, bundle and focus sequence are Cotabby's own bookkeeping and always known, so they
    /// must match exactly. The two surface facts are bounded AX reads repeated on every poll,
    /// each under `AXHelper`'s 50 ms messaging timeout. A host busy processing a burst of synthetic
    /// keystrokes (Chromium during rapid Tab accepts) times one out, and the fact arrives as nil.
    /// Nil is an unreadable fact, not a navigation: navigation is one known value replaced by a
    /// different known value. Reading nil as "changed" tore the active suggestion down mid-burst as
    /// a "focused field" change, and the next Tab reached the page as a real Tab.
    func continues(_ previous: FocusedInputSessionIdentity) -> Bool {
        processIdentifier == previous.processIdentifier
            && bundleIdentifier == previous.bundleIdentifier
            && focusChangeSequence == previous.focusChangeSequence
            && Self.surfaceFactsAgree(focusedURLString, previous.focusedURLString)
            && Self.surfaceFactsAgree(windowTitle, previous.windowTitle)
    }

    /// Two reads of one surface fact agree unless both are known and differ. Shared with
    /// `FocusedInputPollingSignature` so the tracker's navigation signal and the session identity
    /// consumers rely on cannot drift apart on what an unreadable fact means.
    static func surfaceFactsAgree(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return true }
        return lhs == rhs
    }

    /// This identity with each unreadable surface fact filled from `observed`, a read of the same
    /// session. A session that starts while a fact times out would otherwise keep that nil for its
    /// whole life, and every exact comparison against a later readable poll would fail. Known facts
    /// are never overwritten: `continues(_:)` already rejects a known value replaced by another.
    func filled(from observed: FocusedInputSessionIdentity) -> FocusedInputSessionIdentity {
        FocusedInputSessionIdentity(
            processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier,
            focusChangeSequence: focusChangeSequence,
            focusedURLString: focusedURLString ?? observed.focusedURLString,
            windowTitle: windowTitle ?? observed.windowTitle
        )
    }
}

/// Describes how trustworthy the resolved caret rect is.
///
/// This distinction matters because not every downstream feature should treat all caret geometry
/// the same way. Exact and derived rects are safe to anchor UI to aggressively. Estimated rects
/// are useful for "there is a field here" signaling, but should be handled conservatively to avoid
/// visibly marching away from the real insertion point.
nonisolated enum CaretGeometryQuality: Equatable, Sendable {
    case exact
    case derived
    case estimated

    /// Produced only at presentation time by `TextLayoutCaretEstimator`, never by the AX
    /// resolvers: the caret was recomputed from a hidden text layout of the prefix anchored to
    /// the field frame, after the resolver could offer nothing better than `.estimated`. Kept as
    /// its own case (instead of reusing `.derived`, which means "measured from real AX child
    /// frames") so caret-placement debugging in the logs stays honest about the source. Trusted
    /// enough to render inline ghost text.
    case layoutEstimated

    var label: String {
        switch self {
        case .exact:
            return "exact"
        case .derived:
            return "derived"
        case .estimated:
            return "estimated"
        case .layoutEstimated:
            return "layout-estimated"
        }
    }
}

/// These are the concrete Accessibility capabilities Cotabby needs before it can safely assist a field.
/// The key lesson is that "editable role" is not enough; we care about operational capability.
enum FocusCapabilityRequirement: String, CaseIterable, Equatable {
    case textValue
    case selectionRange
    case caretBounds
    case editableTarget

    var summary: String {
        switch self {
        case .textValue:
            return "Text value"
        case .selectionRange:
            return "Selection range"
        case .caretBounds:
            return "Caret bounds"
        case .editableTarget:
            return "Editable target"
        }
    }

    var unsupportedReason: String {
        "Missing \(summary.lowercased())."
    }
}

/// Distinguishes "unsupported" from "blocked".
/// Unsupported means the host does not expose enough AX data.
/// Blocked means Cotabby intentionally refuses to operate, for example in secure fields.
enum FocusCapability: Equatable {
    case supported
    case blocked(String)
    case unsupported(String)

    /// Short labels are better for menu bar UI than long diagnostic sentences.
    var shortLabel: String {
        switch self {
        case .supported:
            return "Supported"
        case .blocked:
            return "Blocked"
        case .unsupported:
            return "Unsupported"
        }
    }

    var summary: String {
        switch self {
        case .supported:
            return "Supported"
        case let .blocked(reason), let .unsupported(reason):
            return reason
        }
    }
}

/// Visual style of the focused field's own text, resolved from Accessibility so ghost text can be
/// rendered to match it instead of always using the system font and a fixed gray.
///
/// Every field is optional: any attribute the host does not expose stays nil and the overlay falls
/// back to its default styling. Stored as plain value types (no `NSFont`/`NSColor`) so the snapshot
/// stays `Equatable`/`Sendable` and is cheap to carry across async boundaries.
nonisolated struct ResolvedFieldStyle: Equatable, Sendable {
    /// PostScript font name suitable for `NSFont(name:size:)`. Native AppKit hosts report it
    /// (`Menlo-Regular`, `Helvetica`, `.AppleSystemUIFont`); web engines usually omit it.
    let fontName: String?
    /// Family name (`AXFontFamily`), kept separately because a host can report the family without
    /// a PostScript face, and the family alone still selects the right typeface.
    let fontFamily: String?
    /// Host-reported point size. This is the ghost font's rendered size whenever it is plausible:
    /// matching the host's size exactly is what makes ghost glyphs line up with the host's text.
    /// Chromium reports only this field, so a size-only style is a real, useful style.
    let fontPointSize: CGFloat?
    /// Foreground text color as a 6-digit hex string (see `SuggestionTextColorCodec`).
    let colorHex: String?

    init(fontName: String?, fontFamily: String? = nil, fontPointSize: CGFloat?, colorHex: String?) {
        self.fontName = fontName
        self.fontFamily = fontFamily
        self.fontPointSize = fontPointSize
        self.colorHex = colorHex
    }

    /// True when the host exposed nothing usable at all. A size-only style is NOT empty: the point
    /// size is the single most important fact for matching the host's rendering.
    var isEmpty: Bool {
        fontName == nil && fontFamily == nil && fontPointSize == nil && colorHex == nil
    }
}

/// Facts about how the host actually renders the text next to the caret, measured from the host's
/// own Accessibility geometry rather than guessed from font tables. `GhostFontResolver` uses the
/// width sample to pick (or scale) a typeface when the host names no family, and the line pitch
/// lets a wrapped ghost place its second row exactly where the host would place the next line.
///
/// Every field is optional: a host that exposes no line or range bounds simply contributes nothing
/// and the ghost falls back to font-table metrics. Plain value type so it rides along in the
/// `Equatable`/`Sendable` snapshot.
nonisolated struct HostTextMetrics: Equatable, Sendable {
    /// Text immediately before the caret on the caret's line whose rendered width was measured.
    let sampleText: String?
    /// Rendered width of `sampleText` in points, from the host's own bounds-for-range answer.
    let sampleWidth: CGFloat?
    /// The host's rendered box for the caret's whole visual line, in global Cocoa coordinates.
    /// Its `minX` is the real content left edge (where a wrapped ghost row starts).
    let lineRect: CGRect?
    /// Vertical distance between consecutive visual lines, when the host exposes line geometry.
    let linePitch: CGFloat?
    /// True when `lineRect` came from the text-marker API (a Chromium contenteditable, which answers
    /// no index-based line query). Its left edge places wrapped rows, but the typographic caret
    /// refinement that trusts an index-based line box is not verified against it.
    let lineRectIsFromTextMarkers: Bool
    /// True when `linePitch` is the height of the caret's one-line paragraph rather than a distance
    /// measured between two lines (see `HostTextMetricsProbe.paragraphLinePitch`). Chromium rounds
    /// that box out to whole points, 24 for a 23.1pt line at 110% (2026-09-11), so a pitch the host
    /// style measured between lines outranks it, and it is never remembered in that one's place.
    let linePitchIsFromParagraphBox: Bool

    init(
        sampleText: String? = nil,
        sampleWidth: CGFloat? = nil,
        lineRect: CGRect? = nil,
        linePitch: CGFloat? = nil,
        lineRectIsFromTextMarkers: Bool = false,
        linePitchIsFromParagraphBox: Bool = false
    ) {
        self.sampleText = sampleText
        self.sampleWidth = sampleWidth
        self.lineRect = lineRect
        self.linePitch = linePitch
        self.lineRectIsFromTextMarkers = lineRectIsFromTextMarkers
        self.linePitchIsFromParagraphBox = linePitchIsFromParagraphBox
    }

    var isEmpty: Bool {
        sampleText == nil && lineRect == nil && linePitch == nil
    }
}

/// Where the host really starts drawing text, measured live rather than guessed from the field's
/// `AXFrame` (which includes padding AX never reports directly). These are per-field measurements,
/// not per-app knowledge, and they come from two sources with different reach:
///
/// - **Child text runs** (Gmail/Outlook-class editors): the leftmost and topmost rendered runs reveal
///   both the left padding and where the text block starts vertically.
/// - **The host's line-query attributes** (Word, native text views): one visual line's box reveals
///   the text margin, but nothing about where the text block starts — so `topY` stays nil.
///
/// Consumers: the caret layout estimator uses them instead of guessed insets, and ghost-text layout
/// aligns wrapped lines to `leftX`.
nonisolated struct ObservedContentEdges: Equatable, Sendable {
    /// Global Cocoa-coordinate X where content starts: the leftmost text run's leading edge, or the
    /// measured line's left edge for a line-query margin.
    let leftX: CGFloat
    /// Global Cocoa-coordinate top edge (maxY) of the topmost text run — the top of the *text block*.
    ///
    /// Nil when only a single line was measured. That line's own top is not the block's top, and the
    /// layout estimator subtracts `topY` from the frame's top to get the field's top inset, so a
    /// caret line's top in this slot shifted every estimate down by the caret's line index. Keeping it
    /// optional makes that mistake unrepresentable rather than merely documented.
    let topY: CGFloat?
    /// True only when these edges came from walking the host's child text-run frames. Those frames
    /// carry the host's real line positions, which is why `layoutRepairedAnchor` lets them outrank
    /// its own layout estimate for a web field. Edges obtained any other way — the host's line-query
    /// attributes, for instance — describe a margin but say nothing about which visual line the
    /// caret is on, so they must not buy that same trust. Defaults to `false` so a future source has
    /// to opt in deliberately rather than inherit an exemption it did not earn.
    let isRunMeasured: Bool
    /// Vertical distance between consecutive single-line runs, when at least two were seen: the
    /// host's line pitch for editors whose line APIs give none (CodeMirror in Obsidian).
    var linePitch: CGFloat?
    /// Height of a single-line run's box (the rendered line box, which can be shorter than the
    /// pitch when the host adds leading between lines).
    var lineBoxHeight: CGFloat?
    /// Set when the caret sits inside one run whose frame is the union of several wrapped lines;
    /// the caret's line inside it is found by laying the paragraph out (see `WrappedRunAnchor`).
    var wrappedRun: WrappedRunAnchor?

    init(
        leftX: CGFloat,
        topY: CGFloat?,
        isRunMeasured: Bool = false,
        linePitch: CGFloat? = nil,
        lineBoxHeight: CGFloat? = nil,
        wrappedRun: WrappedRunAnchor? = nil
    ) {
        self.leftX = leftX
        self.topY = topY
        self.isRunMeasured = isRunMeasured
        self.linePitch = linePitch
        self.lineBoxHeight = lineBoxHeight
        self.wrappedRun = wrappedRun
    }

    /// A text margin read from one visual line through the host's line-query attributes: a left edge
    /// only, with no text-block top and no run-measured trust.
    static func lineQueryMargin(leftX: CGFloat) -> ObservedContentEdges {
        ObservedContentEdges(leftX: leftX, topY: nil, isRunMeasured: false)
    }
}

/// A caret inside a static-text run that spans several wrapped visual lines as one frame.
/// CodeMirror (Obsidian) exposes each paragraph as one `AXStaticText` whose frame is the union of
/// its wrapped lines, with no per-character bounds; proportional placement inside that union is
/// meaningless, but laying the paragraph out in the union's width with the host's font recovers
/// the caret's visual line, and the union's top plus the sibling runs' pitch gives that line's
/// exact position. Measured live: the alternative (mapping the caret against neighbouring runs)
/// put the ghost two lines away and flapped between lines while typing.
nonisolated struct WrappedRunAnchor: Equatable, Sendable {
    /// The run's frame in global Cocoa coordinates.
    let frame: CGRect
    /// The caret's run up to the caret, taken from the live parent value (from where the run's
    /// text was anchored in it) rather than from the run's own text, which lags while typing.
    let paragraphTextBeforeCaret: String
    /// True for a run that is one visual line (a short paragraph): its frame is already the
    /// caret's line box, so the pixel read treats it as a single line and nothing lays its text
    /// out to find the line. False for a union run whose frame spans wrapped lines.
    var spansOneLine: Bool = false
}

/// What one line-margin lookup found, as the per-paragraph cache in `FocusSnapshotResolver`
/// remembers it. Produced by `AXTextGeometryResolver.resolveLineContentEdges`.
///
/// Failures come in two kinds with different retry rules. An *empty line* — the caret's line right
/// after Return, which has no box to measure yet — fixes itself as soon as the user types, so it is
/// retried once the caret moves, and the measurement that follows replaces it. Any *other* failure
/// (an unsupported host, a line box outside the field) would fail again, so it is not retried within
/// the paragraph and focus session: retrying it would put AX calls on every poll tick.
nonisolated enum LineContentEdgesOutcome: Equatable, Sendable {
    case measured(LineContentEdgesMeasurement)
    /// The caret's line had nothing to measure; `caretLocation` is the document offset the lookup
    /// ran at, so the caller retries only once the caret has moved.
    case emptyLine(caretLocation: Int)
    case unavailable

    /// The margin to publish, when one was measured.
    var edges: ObservedContentEdges? {
        if case .measured(let measurement) = self {
            return measurement.edges
        }
        return nil
    }
}

/// One successful line-margin lookup, with the provenance needed to decide whether it can stand for
/// the caret's whole paragraph.
///
/// The margin a host wraps a paragraph to is the left edge of its *continuation* lines. The first
/// visual line can start elsewhere — a first-line indent starts it further right, a hanging indent
/// further left — so a first-line measurement is only provisional: the caller re-measures once the
/// caret moves onto another visual line, and a continuation-line measurement then stands for the
/// rest of the paragraph.
nonisolated struct LineContentEdgesMeasurement: Equatable, Sendable {
    /// The margin to publish, as a line-query margin (left edge only).
    let edges: ObservedContentEdges
    /// The measured line's box in global Cocoa coordinates, so the caller can tell when a precise
    /// caret has left it without another AX round trip.
    let lineRect: CGRect
    /// True when the measured line is the first visual line of its paragraph, whose left edge
    /// includes any first-line indent and therefore may not be the paragraph's wrap margin.
    let isParagraphFirstLine: Bool
    /// Document offset the lookup ran at. A caret that has not moved never triggers a re-measure,
    /// which bounds lookups to one per caret move even when the vertical check keeps disagreeing.
    let caretLocation: Int
}

/// This snapshot is the future handoff point into suggestion generation.
/// We store enough information to understand text context and caret placement without generating yet.
nonisolated struct FocusedInputSnapshot: Equatable {
    let applicationName: String
    let bundleIdentifier: String
    let processIdentifier: Int32
    let elementIdentifier: String
    let role: String
    let subrole: String?
    let caretRect: CGRect
    let inputFrameRect: CGRect?
    /// The focused element's own `AXFrame` in global Cocoa coordinates, read fresh on every poll and
    /// never widened. `inputFrameRect` is grown to a parent container or a 500pt minimum for card
    /// placement, so it cannot say where the host actually wraps; this can.
    let elementFrameRect: CGRect?
    /// The host's uncommitted (marked) text range in its own document coordinates, when it has one:
    /// macOS inline predictive text shown after the caret, or an IME composition before it. The
    /// host owns that span of the field until the user commits or dismisses it, so Cotabby must
    /// neither generate against it nor paint a ghost over it (see `HostMarkedTextPolicy`). Marked
    /// text after the caret is already excluded from `trailingText`.
    let hostMarkedTextRange: NSRange?
    let caretSource: String
    let caretQuality: CaretGeometryQuality
    /// Average character width in points observed from AX child frame measurements.
    /// Nil when the caret was resolved via BoundsForRange (no child walk needed).
    let observedCharWidth: CGFloat?
    /// Content edges measured from the same child text-run walk that produces
    /// `observedCharWidth`. Nil when no child runs were available.
    let observedContentEdges: ObservedContentEdges?
    let precedingText: String
    let trailingText: String
    /// True when Accessibility answered nothing for the text after the caret, so `trailingText` is
    /// empty without the field ending at the caret. A Chromium contenteditable answers nothing
    /// whenever its range text is shorter than the length it reports (see `BlockBreakAlignment`).
    /// The resolver recovers that text from the value where the two align; otherwise it keeps the
    /// text empty and sets this, rather than pairing the whole `AXValue` with a caret counted in
    /// the range space.
    let trailingTextUnavailable: Bool
    let selection: NSRange
    let isSecure: Bool

    /// True when the resolved field is an xterm.js integrated-terminal surface (VS Code / Cursor /
    /// Windsurf terminal, or a browser-hosted web terminal). Set by `FocusSnapshotResolver` from the
    /// focused element's `AXDOMClassList`. Lets the availability gate suppress ghost text in the
    /// terminal without disabling the editor or Copilot chat, which share the same bundle id and so
    /// can't be separated by the app-level terminal blocklist.
    let isIntegratedTerminal: Bool

    /// True when the resolved field's text is rendered by a web engine rather than a native text
    /// view (see `WebContentFieldDetector`). The caret layout repair keys its trust policy on
    /// this: web-engine caret bounds have known wrong-line pathologies the hidden-layout estimate
    /// may repair, while native AX bounds are ground truth the estimate must never override.
    let isWebContentField: Bool

    /// True when the text in this snapshot is only what the user typed at a terminal's cursor, or nothing
    /// while that cursor is not certain (see `TerminalCaretLineSnapshot`). The field on screen holds far
    /// more, so whatever would read the rest of it another way (a screenshot, the window's title)
    /// must stay out, and the text is only as new as the last measurement, not as the last key.
    let isTerminalCaretLine: Bool

    /// Monotonic counter that increments every time polling observes a focused-input identity
    /// change.
    ///
    /// `elementIdentifier` is built from `CFHash`, which macOS can recycle when AX nodes are
    /// destroyed and recreated. That makes `elementIdentifier` unreliable for detecting field
    /// switches — two genuinely different text fields can produce the same identifier.
    ///
    /// This counter gives downstream consumers (especially `VisualContextCoordinator`) a
    /// guaranteed-unique signal that focus actually changed, independent of hash collisions.
    let focusChangeSequence: UInt64

    /// The page URL, when exposed by a browser/web field or requested by per-site rules. The full
    /// value distinguishes conversations locally; prompt conditioning receives only its host.
    let focusedURLString: String?

    /// The host field's own text font/color, resolved once per focused element so ghost text can
    /// match it. Nil when the host exposes no usable style.
    let resolvedFieldStyle: ResolvedFieldStyle?

    /// The focused window's title, refreshed with the snapshot to detect navigation even when
    /// prompt surface conditioning is disabled. It can identify a subject, document or channel.
    /// Nil when unavailable or the field is secure.
    let windowTitle: String?

    /// The focused field's placeholder text (`AXPlaceholderValue`), read with the window title and
    /// under the same gating. Nil when absent.
    let fieldPlaceholder: String?

    /// How the host renders text near the caret (measured widths, line box, line pitch), resolved
    /// once per field so the ghost can match the host's typeface and wrap geometry. Nil when the
    /// host exposes no measurable text geometry.
    let hostTextMetrics: HostTextMetrics?

    /// Written out because a synthesized memberwise initializer gives `let` properties no defaults:
    /// the defaults here let tests and fixtures that do not care about focus identity, styling or
    /// host metrics leave them out, while every property stays immutable.
    init(
        applicationName: String,
        bundleIdentifier: String,
        processIdentifier: Int32,
        elementIdentifier: String,
        role: String,
        subrole: String?,
        caretRect: CGRect,
        inputFrameRect: CGRect?,
        caretSource: String,
        caretQuality: CaretGeometryQuality,
        observedCharWidth: CGFloat?,
        observedContentEdges: ObservedContentEdges? = nil,
        precedingText: String,
        trailingText: String,
        trailingTextUnavailable: Bool = false,
        selection: NSRange,
        isSecure: Bool,
        isIntegratedTerminal: Bool = false,
        isWebContentField: Bool = false,
        isTerminalCaretLine: Bool = false,
        focusChangeSequence: UInt64 = 0,
        focusedURLString: String? = nil,
        resolvedFieldStyle: ResolvedFieldStyle? = nil,
        windowTitle: String? = nil,
        fieldPlaceholder: String? = nil,
        hostTextMetrics: HostTextMetrics? = nil,
        elementFrameRect: CGRect? = nil,
        hostMarkedTextRange: NSRange? = nil
    ) {
        self.applicationName = applicationName
        self.bundleIdentifier = bundleIdentifier
        self.processIdentifier = processIdentifier
        self.elementIdentifier = elementIdentifier
        self.role = role
        self.subrole = subrole
        self.caretRect = caretRect
        self.inputFrameRect = inputFrameRect
        self.caretSource = caretSource
        self.caretQuality = caretQuality
        self.observedCharWidth = observedCharWidth
        self.observedContentEdges = observedContentEdges
        self.precedingText = precedingText
        self.trailingText = trailingText
        self.trailingTextUnavailable = trailingTextUnavailable
        self.selection = selection
        self.isSecure = isSecure
        self.isIntegratedTerminal = isIntegratedTerminal
        self.isWebContentField = isWebContentField
        self.isTerminalCaretLine = isTerminalCaretLine
        self.focusChangeSequence = focusChangeSequence
        self.focusedURLString = focusedURLString
        self.resolvedFieldStyle = resolvedFieldStyle
        self.windowTitle = windowTitle
        self.fieldPlaceholder = fieldPlaceholder
        self.hostTextMetrics = hostTextMetrics
        self.elementFrameRect = elementFrameRect
        self.hostMarkedTextRange = hostMarkedTextRange
    }

    var identity: FocusedInputIdentity {
        FocusedInputIdentity(
            elementIdentifier: elementIdentifier,
            focusChangeSequence: focusChangeSequence
        )
    }

    /// True while the host shows uncommitted text of its own (see `hostMarkedTextRange`).
    var hasHostMarkedText: Bool {
        (hostMarkedTextRange?.length ?? 0) > 0
    }

    nonisolated var sessionIdentity: FocusedInputSessionIdentity {
        FocusedInputSessionIdentity(
            processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
            focusChangeSequence: focusChangeSequence, focusedURLString: focusedURLString,
            windowTitle: windowTitle
        )
    }

    /// Focus capture keeps about this many UTF-16 units on each side of the caret. Longer text
    /// before the caret arrives as a window whose front moves in steps (see `capturedTextStart`),
    /// so it holds at least this many units and less than one more step.
    ///
    /// Autocomplete only needs a short trailing window for normalization. Keeping the snapshot
    /// bounded prevents a large editor buffer from flowing through equality checks, Combine
    /// publishes, and stale-result signatures on every AX refresh.
    nonisolated static let textWindowUTF16 = 4096

    /// How far the captured window's front moves at a time, in UTF-16 units.
    nonisolated static let textWindowStepUTF16 = textWindowUTF16 / 8

    /// The document offset where captured text before a caret at `caretOffset` starts.
    ///
    /// The window becomes the caret text of the llama prompt, and the runtime keeps its KV cache only
    /// up to the first changed token; on hybrid models (Qwen3.5, LFM2) any change before the
    /// near-caret checkpoint re-decodes the entire prompt. A front that tracked the caret exactly
    /// would change the start of that text on every keystroke in a long document, so it moves in
    /// whole steps of an eighth of the window, counted from the document start. While the user
    /// types, the front then holds for a step's worth of text. Rounding down only ever adds text, so
    /// a cut window still holds at least `window` units and `precedingTextMayBeTruncated` keeps its
    /// meaning.
    nonisolated static func capturedTextStart(caretOffset: Int, window: Int = textWindowUTF16) -> Int {
        let overflow = caretOffset - window
        guard overflow > 0 else { return 0 }
        let step = max(1, window / 8)
        return (overflow / step) * step
    }

    /// True when capture may have cut the start of `precedingText` to fit that window.
    nonisolated var precedingTextMayBeTruncated: Bool {
        precedingText.utf16.count >= Self.textWindowUTF16
    }

    /// True when capture may have cut the end of `trailingText` to fit that window, or could not
    /// read it at all.
    nonisolated var trailingTextMayBeTruncated: Bool {
        trailingTextUnavailable || trailingText.utf16.count >= Self.textWindowUTF16
    }

    /// Content-only fingerprint that lets later pipeline stages detect a stale completion. Deliberately excludes `elementIdentifier`
    /// because Chrome recycles AX node tokens between observations, making `CFHash`-based identity unstable.
    /// Session identity is checked separately; text and selection detect edits within that session.
    var contentSignature: String {
        [
            String(selection.location),
            String(selection.length),
            precedingText,
            trailingText,
            isSecure ? "secure" : "plain"
        ].joined(separator: "::")
    }
}

/// Top-level focus state that the menu can render directly.
struct FocusSnapshot: Equatable {
    let applicationName: String
    let bundleIdentifier: String?
    let capability: FocusCapability
    let context: FocusedInputSnapshot?
    /// A text field has focus but could not be read, so there is no `context`. Without this, that looks
    /// the same as no field having focus at all.
    var isFieldUnreadable = false
    /// The focused element is or surrounds a text field that could not be read, for example a web
    /// wrapper around a password box. Kept apart from `isFieldUnreadable`, which the menu shows to the
    /// user: a field merely near the focus must not change that, but earlier text must not stay loaded.
    var hasUnreadableFieldNearby = false

    static let inactive = FocusSnapshot(
        applicationName: "No active application",
        bundleIdentifier: nil,
        capability: .unsupported("No focused text input"),
        context: nil
    )
}

/// Debug-only signal that one focus polling pass completed.
///
/// This intentionally stays separate from `FocusSnapshot`: a poll can be useful diagnostic
/// information even when the resolved focus snapshot does not change. The sequence number gives
/// Combine/SwiftUI consumers an always-unique value for repeated identical polls.
struct FocusPollingEvent: Equatable {
    let sequence: Int
    let focusChangeSequence: UInt64
    let didChangeFocusedInput: Bool
    let applicationName: String
    let capabilitySummary: String

    var changeSummary: String {
        didChangeFocusedInput ? "changed" : "unchanged"
    }
}

/// Names the app a per-app control acts on, published by `ExternalApplicationMonitor`.
///
/// The two fields are what `SuggestionSettingsModel.disableApplication` stores in a rule. This is a
/// value rather than an `NSRunningApplication` so it stays valid after the app quits.
struct ExternalApplicationIdentity: Equatable {
    let bundleIdentifier: String
    let displayName: String
}
