import AppKit
import ApplicationServices
import Foundation
import Logging

/// File overview:
/// Resolves the most usable editable candidate around the current AX focus and materializes a
/// stable `FocusSnapshot`. This keeps AX candidate search and snapshot assembly separate from the
/// polling shell in `FocusTracker`.
@MainActor
struct FocusSnapshotResolver {
    private let geometryResolver = AXTextGeometryResolver()

    /// The longest value `restoringBlockBreaks` reads to put a web field's paragraph breaks back.
    static let blockBreakAlignmentMaximumUTF16 = 16_384

    /// Carries deep-walk throttle state across the value-typed resolver's non-mutating polls.
    private let deepWalkThrottle = FocusSessionWalkThrottle<CaretGeometryResult?>()

    /// Same lifetime trick for the Branch 2.5 static-text-run walk: collected run frames are
    /// reused across polls of one field instead of re-walking up to ~300 nodes per tick.
    private let staticRunWalkThrottle = FocusSessionWalkThrottle<[StaticTextRun]>()

    /// The search for a field near the focused element. It remembers, while focus stays put, which
    /// neighbors cannot be fields.
    private let nearbyFieldSearch = NearbyFieldSearch<AXUIElement>()
    private static let nearbyFieldHost = NearbyFieldSearch<AXUIElement>.Host(
        role: { AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: $0) },
        attributeNames: { Set(AXHelper.attributeNames(on: $0)) },
        editableFlag: { AXHelper.boolValue(for: AXHelper.editableAttribute as CFString, on: $0) },
        parent: { AXHelper.parentElement(of: $0) },
        children: { AXHelper.childElements(of: $0) }
    )

    /// Session-scoped caches for AX reads that are invariant while focus stays in one field.
    /// Secure-field verdicts gate whether Cotabby operates at all, so they are scoped to the
    /// focus-change sequence rather than raw element identity, which CFHash can recycle across
    /// fields (see `FocusSessionScopedCache`). The secure cache holds the label half of the
    /// verdict, or `true` once the role pair has shown the field secure (sticky for the session).
    private let secureFieldVerdictCache = FocusSessionScopedCache<Bool>()
    private let terminalDetectionCache = FocusSessionScopedCache<Bool>()
    /// The label and DOM-id reads behind `CredentialFieldDetector` and `SearchFieldDetector`: up to
    /// four AX round trips that would otherwise repeat on every poll of every single-line field,
    /// for values that rarely change while focus stays in one field. A navigation that reuses the
    /// element changes the URL, title or placeholder, which starts a new focus session and so a fresh read. A field
    /// relabelled in place (a reused input whose aria-label turns it into a code box) changes none
    /// of those, so a reading is also refreshed after `fieldLabelRefreshInterval`.
    private let fieldLabelCache = FocusSessionScopedCache<FieldLabelReading>()
    /// How long a field label reading is trusted within one focus session. One second bounds
    /// how long an in-place relabel goes unnoticed, while the reads run about a dozen times less
    /// often than the 80 ms active poll.
    static let fieldLabelRefreshInterval: TimeInterval = 1
    /// Whether a field sits inside a web page (`AXHelper.isInsideWebArea`), which
    /// `SearchFieldDetector` and `ReadOnlyFieldDetector` need to tell page content from browser and
    /// native UI. Asked only for fields that already look like a search box or read-only text. An
    /// element's ancestry cannot change while it stays the same element, and the climb is one AX
    /// round trip pair per level (~30 levels in web apps), so it is paid at most once per focus
    /// session per field.
    private let webAreaAncestryCache = FocusSessionScopedCache<Bool>()
    /// When each field's host last said its value can be set (`uptime()`), so a field the user types in
    /// is asked once per `fieldLabelRefreshInterval` rather than on every poll. Only that answer is kept:
    /// pages drop `readonly` as a field gains focus, and suggestions must return on the next poll. A
    /// failed call says nothing about the field, so it is asked again.
    private let writableFieldCache = FocusSessionScopedCache<TimeInterval>()
    /// The text margin the caret's paragraph wraps to, which a field's `AXFrame` does not reveal
    /// (Word's frame is the page edge, not the text margin). Up to three AX round trips, so each
    /// result is cached per focus session *and* per paragraph: the margin changes between an indented
    /// block, a list item or a table cell inside one field without `focusChangeSequence` turning
    /// over. `lineContentEdgesParagraph` documents the key; `lineContentEdgesNeedRemeasure` documents
    /// when a cached outcome is replaced.
    private let lineContentEdgesCache = FocusSessionScopedCache<LineContentEdgesOutcome>()
    /// Every parameterized attribute `resolveLineContentEdges` needs. All three must be
    /// advertised before it runs; see that method for why an ungated call is a stall risk.
    private static let lineGeometryAttributes = [
        kAXLineForIndexParameterizedAttribute as String,
        kAXRangeForLineParameterizedAttribute as String,
        kAXBoundsForRangeParameterizedAttribute as String
    ]

    /// Caches the resolved field font/color per focused element so the attributed-string AX read
    /// happens once per field rather than on every poll. Reference type for the same reason as
    /// `deepWalkThrottle`: it carries state across the value-typed resolver's non-mutating polls.
    private let fieldStyleCache = FieldStyleCache()

    /// Caches the measured host text geometry (width sample, line box, line pitch) per field, with
    /// bounded retries for hosts that answer empty until their text boxes load.
    private let hostTextMetricsCache = HostTextMetricsCache()
    /// The host's rendered advance measured from the caret's own movement, for fields whose host
    /// answers no width query (Chromium contenteditables, Electron composers); see
    /// `CaretAdvanceSampler`. One sampler follows the focused field; a new field starts a new one.
    private let caretAdvanceSamples = CaretAdvanceSampleStore()
    /// Whether each native field's zero-length caret box is a line too high, as its characters showed.
    private let zeroLengthVerdicts: ZeroLengthCaretVerdictStore
    /// Seconds since boot, for the credential label refresh. Injected so tests can step time.
    private let uptime: () -> TimeInterval
    /// Finds the caret of terminals whose text area reports none (Ghostty); nil in tests and previews.
    private let terminalCaretProvider: (any TerminalCaretProviding)?
    /// Dedupes the per-poll "unsupported" and "lacks capabilities" lines separately. A single
    /// gate would treat the two families as a changing key and log both on every tick.
    private let unsupportedLogGate = RepeatedFocusLogGate()
    private let partialCapabilityLogGate = RepeatedFocusLogGate()

    init(
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        terminalCaretProvider: (any TerminalCaretProviding)? = nil
    ) {
        self.uptime = uptime
        self.terminalCaretProvider = terminalCaretProvider
        zeroLengthVerdicts = ZeroLengthCaretVerdictStore(uptime: uptime)
    }

    /// Drops the cached static-text-run walk so the next capture pays a fresh one. Called through
    /// the focus provider after Cotabby's own synthetic insert: the cached run texts predate the
    /// inserted chunk, and mapping the published caret against them lands a word left of the
    /// truth (the accept-time jitter on child-run hosts).
    func invalidateStaticRunWalkCache() {
        staticRunWalkThrottle.invalidate()
    }

    /// Resolves the best editable candidate around the focused AX node and materializes a focus snapshot.
    ///
    /// `focusChangeSequence` is a monotonic counter owned by `FocusTracker`. The resolver threads
    /// it into the resulting `FocusedInputSnapshot` so downstream consumers can detect field
    /// switches even when `CFHash`-based `elementIdentifier` collides across recycled AX nodes.
    func resolveSnapshot(
        focusedElement: AXUIElement,
        application: NSRunningApplication,
        focusChangeSequence: UInt64 = 0
    ) -> FocusSnapshot {
        let applicationName = application.localizedName ?? "Unknown"
        let bundleIdentifier = application.bundleIdentifier ?? "unknown.bundle"
        let focusedRole =
            AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: focusedElement) ?? "Unknown"
        let focusedSubrole = AXHelper.stringValue(
            for: kAXSubroleAttribute as CFString, on: focusedElement)
        let focusedElementIdentifier = AXHelper.elementIdentifier(
            for: focusedElement, bundleIdentifier: bundleIdentifier)

        // Auto-dump the AX tree on debug builds for the configured bundle (currently Chrome),
        // debounced by focused-element identity. Lives in AXTreeDumpWriter so this resolver stays
        // focused on snapshot assembly rather than diagnostic disk I/O.
        AXTreeDumpWriter.dumpIfEnabled(
            focusedElement: focusedElement,
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            focusedElementIdentifier: focusedElementIdentifier
        )

        // Chromium/Electron focus a wrapper several levels above the real editable, so for those
        // apps we additionally search descendants for the editable node.
        let deepDescendants = BrowserAppDetector.needsWebAccessibilityPriming(
            bundleIdentifier: bundleIdentifier)
        let candidateResolution = resolveCandidate(
            around: FocusedElementReading(
                element: focusedElement,
                role: focusedRole,
                subrole: focusedSubrole
            ),
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            deepDescendants: deepDescendants,
            focusChangeSequence: focusChangeSequence
        )

        let resolvedCandidate: AXFocusCandidate
        switch candidateResolution {
        case .resolved(let candidate):
            resolvedCandidate = candidate
        case .unresolved(let bestPartial, let focusedEditableFlag, let sawUnreadableField):
            let reason = Self.unsupportedReason(role: focusedRole, bestPartial: bestPartial)
            logUnsupportedFocusIfNeeded(applicationName: applicationName, reason: reason)
            return FocusSnapshot(
                applicationName: applicationName,
                bundleIdentifier: bundleIdentifier,
                capability: .unsupported(reason),
                context: nil,
                isFieldUnreadable: AXHelper.isLikelyTextInput(
                    role: focusedRole, explicitEditableFlag: focusedEditableFlag
                ),
                hasUnreadableFieldNearby: sawUnreadableField
            )
        }

        guard let rawSelection = resolvedCandidate.selection else {
            return FocusSnapshot(
                applicationName: applicationName,
                bundleIdentifier: bundleIdentifier,
                capability: .unsupported("Selection range is unavailable."),
                context: nil,
                isFieldUnreadable: true
            )
        }

        guard rawSelection.location >= 0, rawSelection.length >= 0 else {
            return FocusSnapshot(
                applicationName: applicationName,
                bundleIdentifier: bundleIdentifier,
                capability: .unsupported("Selection range is invalid."),
                context: nil,
                isFieldUnreadable: true
            )
        }

        // Chromium's address bar completes what the user types inline and keeps the completion
        // selected after the caret; that selection is the browser's own provisional text, not a
        // selection the user made, so it is stripped and the caret stays where the user stopped.
        let (value, selection) = Self.strippingChromiumInlineAutocomplete(
            value: resolvedCandidate.textValue ?? "",
            selection: rawSelection,
            role: resolvedCandidate.role,
            bundleIdentifier: bundleIdentifier
        )
        // While the browser's own completion is on screen it is, for Cotabby's purposes, the host's
        // uncommitted text: it occupies the spot a ghost would take and its ink would be read as the
        // caret line's end by the pixel caret. Treating it as marked text holds the ghost until the
        // browser commits or drops it, exactly as with the system's inline prediction.
        let chromiumCompletionRange: NSRange? =
            value.utf16.count < (resolvedCandidate.textValue ?? "").utf16.count
            ? NSRange(location: selection.location, length: (resolvedCandidate.textValue ?? "").utf16.count - selection.location)
            : nil
        // `NSRange` coming from AX is expressed in UTF-16 code units, which is why the code below
        // uses `NSString` instead of slicing a native Swift `String` directly.
        guard selection.location <= value.utf16.count else {
            return FocusSnapshot(
                applicationName: applicationName,
                bundleIdentifier: bundleIdentifier,
                capability: .unsupported("Selection range exceeds the current field value."),
                context: nil,
                isFieldUnreadable: true
            )
        }

        // The input target and the geometry source don't need to be the same element.
        // Native AppKit apps give exact caret rects on the input target itself. The deep BFS in
        // `resolveDeepGeometrySource` can recover a real `.exact` rect from a leaf AXStaticText
        // (via Branch 1.5 (TextMarker) on its zero-length selection range) when the focused input
        // only exposes weak geometry. Selection precedence and the search decision live in the
        // pure `CaretGeometrySelector`:
        //   1. primary `.exact`    (single API call, perfect — no walk needed)
        //   2. primary `.derived`  (trusted; the walk is skipped entirely for it)
        //   3. deep (any)          (only reached when primary is `.estimated`/unknown)
        //   4. primary (any, fallback)
        // The walk is skipped whenever primary geometry is already trustworthy (`.exact`/`.derived`),
        // and otherwise throttled to one BFS per `walkThrottleInterval` while focus stays in the
        // same field, so the ~200-node walk does not run on every keystroke and pin a CPU core.
        // Within the window we reuse the previous deep result, which can trail the live caret by up
        // to one throttle interval of fast typing.
        let deepResult: CaretGeometryResult?
        if !CaretGeometrySelector.shouldSearchDeep(
            primaryRect: resolvedCandidate.caretRect,
            primaryQuality: resolvedCandidate.caretQuality,
            primaryAllowsDeepSearch: resolvedCandidate.caretAllowsDeepSearch
        ) {
            deepResult = nil
        } else {
            deepResult = deepWalkThrottle.value(
                focusChangeSequence: focusChangeSequence,
                interval: AXTextGeometryResolver.walkThrottleInterval
            ) {
                resolveDeepGeometrySource(
                    focusedElement: focusedElement,
                    resolvedElement: resolvedCandidate.element,
                    cocoaAnchorFrame: resolvedCandidate.inputFrameRect
                )
            }
        }

        guard let caret = CaretGeometrySelector.select(
            primaryRect: resolvedCandidate.caretRect,
            primaryQuality: resolvedCandidate.caretQuality,
            primaryObservedCharWidth: resolvedCandidate.observedCharWidth,
            primaryObservedContentEdges: resolvedCandidate.observedContentEdges,
            primarySourceDetail: resolvedCandidate.caretSourceDetail,
            primaryRoundingCorrection: resolvedCandidate.caretRoundingCorrection,
            deepResult: deepResult
        ) else {
            return FocusSnapshot(
                applicationName: applicationName,
                bundleIdentifier: bundleIdentifier,
                capability: .unsupported("Caret bounds are unavailable."),
                context: nil,
                isFieldUnreadable: true
            )
        }
        let caretRect = caret.rect
        let caretSource = caret.source
        let caretQuality = caret.quality
        let observedCharWidth = caret.observedCharWidth
        let observedContentEdges = caret.observedContentEdges

        let contextWindow = boundedContextWindow(text: value, selection: selection)
        let nsValue = contextWindow.text as NSString
        let safeSelectionLocation = min(contextWindow.selection.location, nsValue.length)
        let trailingStart = min(contextWindow.selection.location + contextWindow.selection.length, nsValue.length)
        // Web-vs-native classification for the caret-geometry trust policy. The DOM-attribute
        // signal was computed in `candidateSnapshot` from the attribute list it already fetched,
        // so this adds no AX round-trip to the focus poll.
        let isWebContentField = WebContentFieldDetector.isWebContentField(
            bundleIdentifier: bundleIdentifier,
            vendsDOMAttributes: resolvedCandidate.vendsDOMAttributes
        )
        // Navigation can reuse both the AX composer and its frame. Read surface facts on each
        // capture, before FocusTracker compares polling signatures; a session-scoped cache here
        // would hide the very URL/title change that must invalidate that session. These are bounded
        // attribute/ancestor reads, never a descendant tree walk. Full URLs stay local for identity;
        // SurfaceContextComposer still exposes only the host to the prompt.
        let wantsURL = !resolvedCandidate.isSecure && (
            PerDomainDisableSettings.isEnabled() || isWebContentField
                || BrowserAppDetector.isBrowser(bundleIdentifier: bundleIdentifier)
        )
        let windowTitle = resolvedCandidate.isSecure ? nil : AXHelper.windowTitle(near: focusedElement)
        let fieldPlaceholder = resolvedCandidate.isSecure ? nil : AXHelper.stringValue(
            for: kAXPlaceholderValueAttribute as CFString, on: resolvedCandidate.element
        )
        let focusedURLString = wantsURL ? AXHelper.webURL(near: resolvedCandidate.element) : nil
        // Gmail writes its Smart Compose suggestion and a "tab" hint into the compose body right after
        // the caret: the host's own prediction, held like the address bar's completion (see
        // `HostMarkedTextPolicy.smartComposeSuggestionRange`).
        let smartComposeRange = HostMarkedTextPolicy.smartComposeSuggestionRange(
            text: value, selection: selection, urlString: focusedURLString
        )
        // Resolve the host field's own font/color so ghost text can match it. Cached per style run
        // (see `FieldStyleCache`) and skipped for secure fields, which are never styled or assisted.
        let resolvedFieldStyle = resolveFieldStyle(
            for: resolvedCandidate,
            processIdentifier: application.processIdentifier,
            selection: selection,
            textLength: value.utf16.count,
            caretHeight: caretRect.height
        )
        let hostTextMetrics = resolveHostTextMetrics(
            for: resolvedCandidate,
            processIdentifier: application.processIdentifier,
            text: value,
            selection: selection,
            caret: caret,
            isBrowser: BrowserAppDetector.isBrowser(bundleIdentifier: bundleIdentifier)
        )
        // Recognize an xterm.js integrated terminal (VS Code / Cursor / web terminal) from the
        // focused element's DOM classes. The terminal, code editor, and Copilot chat all live in one
        // process, so this surface-level signal is the only way to suppress ghost text in the
        // terminal while leaving the editor and chat working. Read on the focused element because
        // that is exactly where xterm puts the caret (`xterm-helper-textarea`). Computed here — only
        // once a real editable field has resolved — so idle/non-editable focus polls don't pay for an
        // extra AXDOMClassList round-trip; native apps don't vend the attribute anyway. Cached per
        // focus session because the class list on one focused element cannot change without a field
        // switch bumping the sequence, which previously cost one round-trip on every poll tick.
        let isIntegratedTerminal = terminalDetectionCache.value(
            forKey: focusedElementIdentifier,
            focusChangeSequence: focusChangeSequence
        ) {
            TerminalAppDetector.isIntegratedTerminal(
                domClassList: AXHelper.stringArrayValue(
                    for: "AXDOMClassList" as CFString, on: focusedElement) ?? []
            )
        }
        let context = FocusedInputSnapshot(
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            processIdentifier: Int32(application.processIdentifier),
            elementIdentifier: resolvedCandidate.elementIdentifier,
            role: resolvedCandidate.role,
            subrole: resolvedCandidate.subrole,
            caretRect: caretRect,
            inputFrameRect: resolvedCandidate.inputFrameRect,
            caretSource: caretSource,
            caretQuality: caretQuality,
            observedCharWidth: observedCharWidth,
            observedContentEdges: observedContentEdges,
            precedingText: nsValue.substring(to: safeSelectionLocation),
            trailingText: nsValue.substring(from: trailingStart),
            trailingTextUnavailable: resolvedCandidate.trailingTextUnavailable,
            selection: contextWindow.selection,
            isSecure: resolvedCandidate.isSecure,
            isIntegratedTerminal: isIntegratedTerminal,
            isWebContentField: isWebContentField,
            focusChangeSequence: focusChangeSequence,
            focusedURLString: focusedURLString,
            resolvedFieldStyle: resolvedFieldStyle,
            windowTitle: windowTitle,
            fieldPlaceholder: fieldPlaceholder,
            hostTextMetrics: Self.mergingRunLinePitch(hostTextMetrics, edges: observedContentEdges),
            elementFrameRect: resolvedCandidate.elementFrameRect,
            hostMarkedTextRange: resolvedCandidate.markedTextRange ?? chromiumCompletionRange ?? smartComposeRange
        )

        let reason = blockedReason(
            for: resolvedCandidate,
            bundleIdentifier: bundleIdentifier,
            selection: selection,
            rawSelection: rawSelection,
            focusChangeSequence: focusChangeSequence
        )
        return FocusSnapshot(
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            capability: reason.map { .blocked($0) } ?? .supported,
            context: reducedToTerminalCaretLine(
                context, isBlocked: reason != nil,
                frame: { AXHelper.rectValue(for: "AXFrame" as CFString, on: resolvedCandidate.element) },
                elementIdentity: { AXHelper.elementIdentity(for: resolvedCandidate.element) },
                text: Self.textReader(of: resolvedCandidate.element)
            ) ?? context
        )
    }

    /// The snapshot of a terminal that reports no cursor, cut down to what the user typed at it, or nil for
    /// every other field and while the user has terminal carets turned off.
    ///
    /// Last on purpose: everything before this runs as for any field and knows nothing of terminals,
    /// so turning the setting off leaves no trace. A blocked field (text selected with the mouse) is
    /// cut down too, because a blocked snapshot still carries its text. The Accessibility reads come in
    /// as closures: they cost nothing for other fields, and tests can answer them.
    func reducedToTerminalCaretLine(
        _ snapshot: FocusedInputSnapshot, isBlocked: Bool,
        frame: () -> CGRect?, elementIdentity: () -> String, text: TerminalTextReader
    ) -> FocusedInputSnapshot? {
        guard TerminalAppDetector.reportsNoCursor(bundleIdentifier: snapshot.bundleIdentifier),
              let provider = terminalCaretProvider, provider.isEnabled
        else { return nil }
        var caret: TerminalCaret?
        if !isBlocked, let frame = frame() {
            let textArea = TerminalTextArea(
                processIdentifier: snapshot.processIdentifier, elementIdentity: elementIdentity(), frame: frame
            )
            caret = provider.caret(in: textArea, text: text)
        }
        return TerminalCaretLineSnapshot.reducing(
            snapshot, to: caret,
            // Measured in Accessibility's top-left space; snapshots carry Cocoa rects.
            caretRect: caret.map { AXHelper.cocoaRect(fromAccessibilityRect: $0.caretRect) }
        )
    }

    private static func textReader(of element: AXUIElement) -> TerminalTextReader {
        TerminalTextReader(
            characterCount: { AXHelper.intValue(for: kAXNumberOfCharactersAttribute as CFString, on: element) },
            string: {
                AXHelper.parameterizedStringValue(for: kAXStringForRangeParameterizedAttribute as CFString, range: $0, on: element)
            }
        )
    }

    /// Why a field Cotabby can read is still one it must not complete in, or nil when it may: a
    /// secure field, one of Mail's header rows, a sign-in or verification field, a search box,
    /// read-only text, or a field with text selected.
    private func blockedReason(
        for candidate: AXFocusCandidate,
        bundleIdentifier: String,
        selection: NSRange,
        rawSelection: NSRange,
        focusChangeSequence: UInt64
    ) -> String? {
        if candidate.isSecure {
            return "Secure text input is active."
        }

        // Mail's To/Cc/Bcc/Subject rows: Tab is the writer's way to the next field, not an accept.
        // The identifier is one extra AX read, made only for Mail's own text fields.
        if MailHeaderFieldDetector.mightBeHeaderField(bundleIdentifier: bundleIdentifier, role: candidate.role),
           MailHeaderFieldDetector.isHeaderField(
               bundleIdentifier: bundleIdentifier,
               role: candidate.role,
               accessibilityIdentifier: AXHelper.accessibilityIdentifier(of: candidate.element)
           ) {
            return MailHeaderFieldDetector.blockedReason
        }

        // Email, username, phone and code boxes, single-line fields only. The labels are read at
        // most once a second per field; the typed text is checked on every poll, since typing
        // "alice@" is what reveals an unlabelled address box.
        if CredentialFieldDetector.mightBeCredentialField(role: candidate.role) {
            let labelReading = fieldLabelReading(for: candidate, focusChangeSequence: focusChangeSequence)
            if CredentialFieldDetector.isCredentialField(
                role: candidate.role,
                labels: labelReading.labels,
                domIdentifier: labelReading.domIdentifier,
                text: candidate.textValue
            ) {
                return CredentialFieldDetector.blockedReason
            }
        }

        // Search boxes take a query, not prose. Same cached label reading as above. Whether the
        // field is inside a web page is what keeps every browser's address bar supported, listed
        // browser or not (see `SearchFieldDetector`); `vendsDOMAttributes` cannot answer that,
        // since Chrome's omnibox vends a DOM id too.
        if SearchFieldDetector.mightBeSearchField(role: candidate.role) {
            let labelReading = fieldLabelReading(for: candidate, focusChangeSequence: focusChangeSequence)
            let signal = SearchFieldDetector.signal(
                role: candidate.role,
                subrole: candidate.subrole,
                labels: labelReading.labels,
                domIdentifier: labelReading.domIdentifier
            )
            // The ancestry climb runs inside the closure, so a field with no search signal (every
            // ordinary form input) pays no AX read for it at all.
            if SearchFieldDetector.isSearchField(
                signal: signal,
                isBrowser: BrowserAppDetector.isBrowser(bundleIdentifier: bundleIdentifier),
                isInWebPage: { isInWebPage(candidate, focusChangeSequence: focusChangeSequence) }
            ) {
                return SearchFieldDetector.blockedReason
            }
        }

        // After every block that says what the field is, so only a field that would otherwise get
        // suggestions is asked.
        if isReadOnly(candidate, focusChangeSequence: focusChangeSequence) {
            return ReadOnlyFieldDetector.blockedReason
        }

        guard selection.length > 0 else { return nil }
        if BrowserAppDetector.isChromiumBrowser(bundleIdentifier: bundleIdentifier) {
            CotabbyLogger.focus.debug(
                "Chromium selection blocks the field",
                metadata: [
                    "stage": .string("chromium-selection"),
                    "role": .string(candidate.role),
                    "selection": .string("\(rawSelection.location),\(rawSelection.length)"),
                    "value_length": .stringConvertible((candidate.textValue ?? "").utf16.count),
                    "element": .string(candidate.elementIdentifier)
                ]
            )
        }
        return "Text is currently selected."
    }

    private func isInWebPage(_ candidate: AXFocusCandidate, focusChangeSequence: UInt64) -> Bool {
        webAreaAncestryCache.value(
            forKey: candidate.elementIdentifier, focusChangeSequence: focusChangeSequence
        ) {
            AXHelper.isInsideWebArea(candidate.element)
        }
    }

    /// Asks `ReadOnlyFieldDetector` about a Chromium text field; any other field answers false without
    /// a round trip. A field the user can type in costs one per `fieldLabelRefreshInterval`. Read-only
    /// text costs two on every poll, plus the climb to its web page once per focus session.
    private func isReadOnly(_ candidate: AXFocusCandidate, focusChangeSequence: UInt64) -> Bool {
        guard candidate.canBeJudgedReadOnly else { return false }
        let now = uptime()
        if let foundWritableAt = writableFieldCache.cachedValue(
            forKey: candidate.elementIdentifier, focusChangeSequence: focusChangeSequence
        ), now - foundWritableAt < Self.fieldLabelRefreshInterval {
            return false
        }

        var isValueSettable: Bool?
        let isReadOnly = ReadOnlyFieldDetector.isReadOnly(
            isValueSettable: {
                isValueSettable = AXHelper.valueSettability(of: candidate.element)
                return isValueSettable
            },
            isEnabled: { AXHelper.boolValue(for: kAXEnabledAttribute as CFString, on: candidate.element) },
            isInWebPage: { isInWebPage(candidate, focusChangeSequence: focusChangeSequence) }
        )
        if isValueSettable == true {
            writableFieldCache.store(now, forKey: candidate.elementIdentifier, focusChangeSequence: focusChangeSequence)
        }
        return isReadOnly
    }

    /// Reads the host's font/color at the caret through the style cache: one attributed-string read
    /// per style run, plus one `AXStyleRangeForIndex` call only when the caret leaves the known run.
    private func resolveFieldStyle(
        for candidate: AXFocusCandidate,
        processIdentifier: pid_t,
        selection: NSRange,
        textLength: Int,
        caretHeight: CGFloat
    ) -> ResolvedFieldStyle? {
        guard !candidate.isSecure else {
            return nil
        }
        let styleKey = "\(processIdentifier):\(candidate.elementIdentifier)"
        let documentCaret = candidate.documentCaretLocation ?? selection.location
        let supportsStyleRuns = candidate.supportedParameterizedAttributes.contains(
            kAXStyleRangeForIndexParameterizedAttribute as String
        )
        return fieldStyleCache.style(
            forKey: styleKey,
            caretLocation: documentCaret,
            caretHeight: caretHeight,
            styleRun: {
                // Hosts without style ranges (Chromium) return nil and fall back to per-field caching
                // plus the caret-height signal.
                guard supportsStyleRuns else { return nil }
                return AXHelper.parameterizedRangeValue(
                    for: kAXStyleRangeForIndexParameterizedAttribute as CFString,
                    parameter: max(documentCaret - 1, 0),
                    on: candidate.element
                )
            },
            resolve: {
                AXHelper.resolveFieldStyle(
                    for: candidate.element,
                    caretLocation: selection.location,
                    textLength: textLength
                )
            }
        )
    }

    /// Measures the host's rendered text geometry for the resolved field, once per field and with
    /// bounded retries (see `HostTextMetricsCache`). Skipped for secure fields and for
    /// marker-synthesized selections, whose window-relative offsets the NSRange bounds API would
    /// misread. A host that answers no width query still gets a width sample, measured from how
    /// far its caret moves as the user types (`CaretAdvanceSampler`).
    private func resolveHostTextMetrics(
        for candidate: AXFocusCandidate,
        processIdentifier: pid_t,
        text: String,
        selection: NSRange,
        caret: CaretGeometrySelector.Selected,
        isBrowser: Bool = false
    ) -> HostTextMetrics? {
        guard !candidate.isSecure, !candidate.usesMarkerSelection else {
            return nil
        }
        let caretRect = caret.rect
        let caretHeight = caretRect.height
        let caretAdvanceSample = observeCaretAdvance(
            for: candidate, processIdentifier: processIdentifier, text: text, selection: selection, caret: caret
        )
        // The caret box height changes when the line's font changes, and the measured line box
        // moves with the element, so a new height or a moved/resized frame re-measures. Without the
        // frame in the key, a window dragged after focus kept vending the old line edge.
        let frameKey = candidate.elementFrameRect.map {
            "\(Int($0.minX.rounded())),\(Int($0.minY.rounded())),\(Int($0.width.rounded())),\(Int($0.height.rounded()))"
        } ?? "-"
        let metricsKey = "\(processIdentifier):\(candidate.elementIdentifier):\(Int(caretHeight.rounded())):\(frameKey)"
        let measured = hostTextMetricsCache.metrics(forKey: metricsKey, caretLocation: selection.location) {
            HostTextMetricsProbe.measure(
                HostTextMetricsProbe.Input(
                    element: candidate.element,
                    caretLocation: candidate.documentCaretLocation ?? selection.location,
                    text: text,
                    caretLocationInText: selection.location,
                    caretHeight: caretHeight,
                    supportedParameterizedAttributes: candidate.supportedParameterizedAttributes,
                    anchorFrame: candidate.elementFrameRect ?? candidate.inputFrameRect,
                    allowsTextMarkerLine: caret.quality == .exact && caret.sourceDetail == .textMarker,
                    caretRect: caretRect,
                    isBrowser: isBrowser
                )
            )
        }
        return Self.mergingCaretAdvanceSample(measured, sample: caretAdvanceSample)
    }

    /// Whether this poll's caret is a measured glyph position, the only kind a width sample may be
    /// made of: an exact caret, or a derived one from real character bounds. A caret placed inside a
    /// text run by its share of the run's characters is not: its movement is the run frame's width
    /// spread evenly over the characters, and Obsidian's run frames are wider than their ink.
    /// Measured 2026-09-10: once such samples were kept, one of "ely long enough that" read 1% wide
    /// and sized the ghost's face at 16.13 for the host's 16, three device pixels long by a line's end.
    static func caretMeasuresGlyphs(quality: CaretGeometryQuality, sourceDetail: CaretSourceDetail?) -> Bool {
        switch quality {
        case .exact:
            return true
        case .derived:
            return sourceDetail?.isRunProportional != true
        default:
            return false
        }
    }

    /// Feeds this poll's caret to the field's advance sampler and returns its current sample.
    private func observeCaretAdvance(
        for candidate: AXFocusCandidate,
        processIdentifier: pid_t,
        text: String,
        selection: NSRange,
        caret: CaretGeometrySelector.Selected
    ) -> CaretAdvanceSampler.Sample? {
        let nsText = text as NSString
        let offset = min(max(selection.location, 0), nsText.length)
        return caretAdvanceSamples.sample(
            forKey: "\(processIdentifier):\(candidate.elementIdentifier)",
            observation: CaretAdvanceSampler.Observation(
                caretX: caret.hostCaretX,
                lineY: caret.rect.maxY,
                documentCaret: candidate.documentCaretLocation ?? offset,
                precedingText: nsText.substring(to: offset),
                isPositioned: Self.caretMeasuresGlyphs(quality: caret.quality, sourceDetail: caret.sourceDetail)
            )
        )
    }

    /// The probe's own width sample outranks the caret's: it is one query of the host's layout.
    /// Only a host that answered none gets the sample measured from its caret.
    static func mergingCaretAdvanceSample(_ metrics: HostTextMetrics?, sample: CaretAdvanceSampler.Sample?) -> HostTextMetrics? {
        guard metrics?.sampleText == nil, let sample else { return metrics }
        return HostTextMetrics(
            sampleText: sample.text,
            sampleWidth: sample.width,
            lineRect: metrics?.lineRect,
            linePitch: metrics?.linePitch,
            lineRectIsFromTextMarkers: metrics?.lineRectIsFromTextMarkers ?? false,
            linePitchIsFromParagraphBox: metrics?.linePitchIsFromParagraphBox ?? false
        )
    }

    /// Resolves candidate elements lazily and stops as soon as the first fully capable editable
    /// target is found ("first full capability wins").
    ///
    /// Snapshotting a candidate reads its text, selection and caret over synchronous AX IPC, and most
    /// nearby nodes are wrappers, rows and static text. `NearbyFieldSearch` rules those out with a
    /// question or two and hands over only the elements that may be fields.
    ///
    /// Candidate enumeration is staged the same way: the bounded descendant BFS used for Chromium
    /// wrappers costs hundreds of additional AX round trips per pass, and a nearby candidate
    /// (focused node, ancestors, their children) wins in the common case, including Chromium
    /// hosts that focus the editable directly, so the BFS runs only when the nearby search has no
    /// field with full capabilities.
    private func resolveCandidate(
        around focusedReading: FocusedElementReading,
        applicationName: String,
        bundleIdentifier: String,
        deepDescendants: Bool,
        focusChangeSequence: UInt64
    ) -> FocusCandidateResolution {
        var bestPartial: FocusCapabilityCandidateEvaluation?
        var focusedEditableFlag: Bool?
        var sawUnreadableField = false
        var snapshotted = Set<String>()

        func recordShortfall(
            of element: AXUIElement,
            capabilities: FocusCapabilityCandidate,
            evaluation: FocusCapabilityCandidateEvaluation
        ) {
            // The focused element itself falling short is the one verdict worth a line: it is
            // why a neighbour (an ancestor's child, Mail's header row) ends up the target.
            if CFEqual(element, focusedReading.element) {
                logFocusedElementLacksCapabilitiesIfNeeded(
                    applicationName: applicationName,
                    role: focusedReading.role,
                    capabilities: capabilities,
                    evaluation: evaluation
                )
            }

            if bestPartial == nil || evaluation.score > bestPartial!.score {
                bestPartial = evaluation
            }
        }

        func capableCandidate(_ element: AXUIElement) -> AXFocusCandidate? {
            snapshotted.insert(AXHelper.elementIdentity(for: element))
            let candidate = candidateSnapshot(
                for: element,
                bundleIdentifier: bundleIdentifier,
                focusChangeSequence: focusChangeSequence,
                focusedReading: focusedReading
            )
            if CFEqual(element, focusedReading.element) { focusedEditableFlag = candidate.explicitEditableFlag }
            let evaluation = FocusCapabilityResolver.evaluate(candidate.resolverCandidate)
            if evaluation.hasFullCapabilities {
                return candidate
            }
            recordShortfall(of: element, capabilities: candidate.resolverCandidate, evaluation: evaluation)
            // Focus can sit on a wrapper while the user types in the field inside it.
            // Uses the resolver's own idea of an editable, so a writable web area counts as well.
            sawUnreadableField = sawUnreadableField || candidate.isSecure
                || (candidate.resolverCandidate.hasStrongEditabilitySignal
                    && !candidate.resolverCandidate.isKnownReadOnlyRole
                    && candidate.explicitEditableFlag != false)
            return nil
        }

        let nearby = nearbyFieldSearch.firstField(
            around: focusedReading.element,
            focusedRole: focusedReading.role,
            host: Self.nearbyFieldHost,
            snapshot: { capableCandidate($0) }
        )
        // Every element ruled out unsnapshotted scores the same lowest evaluation, so recording the
        // focused one stands for them all: the reason shown is the one full snapshots would give.
        if nearby.isFocusedElementRuledOut {
            recordShortfall(
                of: focusedReading.element,
                capabilities: .notAField,
                evaluation: FocusCapabilityResolver.evaluate(.notAField)
            )
        }
        if let field = nearby.field {
            return .resolved(field)
        }

        if deepDescendants {
            // Skips only what was snapshotted, not what was ruled out: a remembered answer can be out
            // of date in a web page, whose nodes turn editable in place, and this walk asks afresh.
            var deepCandidates: [AXUIElement] = []
            appendEditableDescendants(of: [focusedReading.element] + nearby.ancestors) { element in
                guard snapshotted.insert(AXHelper.elementIdentity(for: element)).inserted else {
                    return
                }
                deepCandidates.append(element)
            }
            for element in deepCandidates {
                if let field = capableCandidate(element) {
                    return .resolved(field)
                }
            }
        }

        return .unresolved(
            bestPartial: bestPartial, focusedEditableFlag: focusedEditableFlag, sawUnreadableField: sawUnreadableField
        )
    }

    /// Prefers a plain "not a text input" reason when the focused role is chrome or the best
    /// nearby candidate is missing every capability. "Missing text value." was the previous
    /// first-gap message, and it made Slack's channel list and Vivaldi's buttons look like
    /// broken text fields.
    private static func unsupportedReason(
        role: String,
        bestPartial: FocusCapabilityCandidateEvaluation?
    ) -> String {
        if FocusTargetRolePolicy.isNonTextRole(role) {
            return FocusTargetRolePolicy.nonTextInputReason(role: role)
        }
        if !AXHelper.isKnownEditableRole(role),
           let missing = bestPartial?.missingCapabilities,
           missing.count == FocusCapabilityRequirement.allCases.count {
            return FocusTargetRolePolicy.nonTextInputReason(role: role)
        }
        return FocusCapabilityResolver.unsupportedReason(bestPartial: bestPartial)
    }

    private func logUnsupportedFocusIfNeeded(applicationName: String, reason: String) {
        let decision = unsupportedLogGate.allow("unsupported:\(applicationName):\(reason)")
        guard decision.shouldLog else {
            return
        }
        if decision.suppressedCount > 0 {
            CotabbyLogger.focus.trace(
                "Focus unsupported in \(applicationName): \(reason) (repeated \(decision.suppressedCount)x)"
            )
        } else {
            CotabbyLogger.focus.trace("Focus unsupported in \(applicationName): \(reason)")
        }
    }

    private func logFocusedElementLacksCapabilitiesIfNeeded(
        applicationName: String,
        role: String,
        capabilities: FocusCapabilityCandidate,
        evaluation: FocusCapabilityCandidateEvaluation
    ) {
        let missing = evaluation.missingCapabilities.map { "\($0)" }.joined(separator: ",")
        let key = "partial:\(applicationName):\(role):\(missing)"
        let decision = partialCapabilityLogGate.allow(key)
        guard decision.shouldLog else {
            return
        }
        CotabbyLogger.focus.debug(
            "Focused element lacks capabilities",
            metadata: [
                "stage": .string("focused-element-partial"),
                "role": .string(role),
                "missing": .string(missing),
                "has_text": .stringConvertible(capabilities.hasTextValue),
                "has_selection": .stringConvertible(capabilities.hasSelectionRange),
                "has_caret": .stringConvertible(capabilities.hasCaretBounds)
            ]
        )
    }

    /// Returns a caret-adjacent text window and rewrites `selection` into that window's coordinate
    /// space. `NSRange` is UTF-16 based, so all slicing goes through `NSString`. The window's front
    /// moves in steps (`FocusedInputSnapshot.capturedTextStart`) so typing does not change it.
    private func boundedContextWindow(text: String, selection: NSRange) -> (text: String, selection: NSRange) {
        let nsText = text as NSString
        guard nsText.length > 0 else {
            return (text, NSRange(location: 0, length: 0))
        }

        let (safeLocation, safeEnd) = Self.clampedSelectionBounds(selection, length: nsText.length)
        let beforeStart = FocusedInputSnapshot.capturedTextStart(caretOffset: safeLocation)
        let afterEnd = min(nsText.length, safeEnd + FocusedInputSnapshot.textWindowUTF16)
        let rawWindow = NSRange(location: beforeStart, length: afterEnd - beforeStart)
        let composedWindow = nsText.rangeOfComposedCharacterSequences(for: rawWindow)
        let windowText = nsText.substring(with: composedWindow)

        let adjustedLocation = max(0, safeLocation - composedWindow.location)
        let adjustedLength = min(
            safeEnd - safeLocation,
            max(0, composedWindow.length - adjustedLocation)
        )

        return (
            windowText,
            NSRange(location: adjustedLocation, length: adjustedLength)
        )
    }

    /// A selection's start and end clamped into a text of `length` UTF-16 units. Hosts answer
    /// selections that run past the text they vend, and a location plus length near `Int.max` would
    /// trap on overflow, so the end saturates before it is clamped.
    nonisolated static func clampedSelectionBounds(_ selection: NSRange, length: Int) -> (location: Int, end: Int) {
        let location = min(max(selection.location, 0), length)
        let requestedEnd = selection.location > Int.max - selection.length
            ? Int.max
            : selection.location + selection.length
        return (location, min(max(requestedEnd, location), length))
    }

    /// Bounded BFS for editable-looking descendants, used only for Chromium/Electron. Traverses up
    /// to `maxVisits` nodes / `maxDepth` deep but appends at most `maxAppended` likely-editable
    /// nodes, keeping the downstream snapshotting cost roughly constant.
    private func appendEditableDescendants(
        of roots: [AXUIElement], append: (AXUIElement) -> Void
    ) {
        let maxDepth = 6
        let maxVisits = 200
        let maxAppended = 12
        var visited = 0
        var appended = 0
        var seenIdentity = Set<String>()
        var queue: [(element: AXUIElement, depth: Int)] = roots.map { ($0, 0) }

        while !queue.isEmpty, visited < maxVisits, appended < maxAppended {
            let (element, depth) = queue.removeFirst()
            guard seenIdentity.insert(AXHelper.elementIdentity(for: element)).inserted else {
                continue
            }
            visited += 1

            if looksEditable(element) {
                append(element)
                appended += 1
            }

            if depth < maxDepth {
                for child in AXHelper.childElements(of: element) {
                    queue.append((child, depth + 1))
                }
            }
        }
    }

    /// Cheap editability probe for the descendant search: a known editable role, an explicit
    /// editable flag, or either selection surface (native range or Chromium text markers). Cheaper
    /// than a full `candidateSnapshot`, so it is safe to run across the bounded BFS.
    private func looksEditable(_ element: AXUIElement) -> Bool {
        let role = AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: element) ?? ""
        if AXHelper.isKnownEditableRole(role) {
            return true
        }
        if AXHelper.isKnownReadOnlyRole(role) {
            return false
        }
        let attributes = Set(AXHelper.attributeNames(on: element))
        if attributes.contains(AXHelper.selectedTextMarkerRangeAttribute as String)
            || attributes.contains(kAXSelectedTextRangeAttribute as String) {
            return true
        }
        return AXHelper.explicitEditableFlag(on: element, attributes: attributes) == true
    }

    /// Runs deep geometry search from the resolved editable candidate first, then falls back to
    /// the raw focused node when those are different branches of the same local AX neighborhood.
    private func resolveDeepGeometrySource(
        focusedElement: AXUIElement,
        resolvedElement: AXUIElement,
        cocoaAnchorFrame: CGRect?
    ) -> CaretGeometryResult? {
        if let result = findDeepGeometrySource(
            from: resolvedElement,
            cocoaAnchorFrame: cocoaAnchorFrame
        ) {
            return result
        }

        guard
            AXHelper.elementIdentity(for: focusedElement)
                != AXHelper.elementIdentity(for: resolvedElement)
        else {
            return nil
        }

        return findDeepGeometrySource(
            from: focusedElement,
            cocoaAnchorFrame: cocoaAnchorFrame
        )
    }

    /// Searches deeper descendants of the focused element for a node with precise caret geometry.
    ///
    /// Chrome's AX tree nests live selection data on deep `AXStaticText` leaf nodes that have
    /// tight per-text-run frames — far more precise than the parent text entry area's AXFrame.
    /// We only read position from these nodes; the input target (where we type) stays unchanged.
    private func findDeepGeometrySource(
        from root: AXUIElement,
        cocoaAnchorFrame: CGRect?
    ) -> CaretGeometryResult? {
        var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
        let maxDepth = 10
        let maxNodes = 200
        var visited = 0
        var seen = Set<String>()
        var bestResult: (result: CaretGeometryResult, depth: Int)?

        while !queue.isEmpty, visited < maxNodes {
            let (element, depth) = queue.removeFirst()

            let identity = AXHelper.elementIdentity(for: element)
            guard seen.insert(identity).inserted else { continue }
            visited += 1

            // Look for any node with an active caret (zero-length selection).
            // Don't filter by role — Chrome uses AXStaticText for editable text runs.
            if let range = AXHelper.rangeValue(
                for: kAXSelectedTextRangeAttribute as CFString, on: element
            ), range.length == 0 {
                let paramAttrs = Set(AXHelper.parameterizedAttributeNames(on: element))
                let attrs = Set(AXHelper.attributeNames(on: element))
                let textValue =
                    attrs.contains(kAXValueAttribute as String)
                    ? AXHelper.stringValue(for: kAXValueAttribute as CFString, on: element)
                    : nil
                let result = geometryResolver.resolveCaretRect(
                    for: element,
                    selection: range,
                    supportsBoundsForRange: paramAttrs.contains(
                        kAXBoundsForRangeParameterizedAttribute as String
                    ),
                    supportsFrame: attrs.contains("AXFrame"),
                    cocoaAnchorFrame: cocoaAnchorFrame,
                    textValue: textValue
                )

                if let result, result.quality == .exact || result.quality == .derived {
                    if shouldPreferDeepResult(
                        result,
                        at: depth,
                        over: bestResult
                    ) {
                        bestResult = (result, depth)
                    }
                }
            }

            guard depth < maxDepth else { continue }
            for child in AXHelper.childElements(of: element) {
                queue.append((child, depth + 1))
            }
        }

        return bestResult?.result
    }

    /// Prefers deeper descendants because browser AX wrappers can expose superficially "valid"
    /// geometry on shallow nodes while the real caret anchor lives lower in the text-run leaves.
    private func shouldPreferDeepResult(
        _ candidate: CaretGeometryResult,
        at depth: Int,
        over best: (result: CaretGeometryResult, depth: Int)?
    ) -> Bool {
        guard let best else {
            return true
        }

        if depth != best.depth {
            return depth > best.depth
        }

        return deepResultQualityScore(candidate.quality)
            > deepResultQualityScore(best.result.quality)
    }

    private func deepResultQualityScore(_ quality: CaretGeometryQuality) -> Int {
        switch quality {
        case .exact:
            return 2
        case .derived, .layoutEstimated:
            // `.layoutEstimated` is unreachable here: it exists only as a presentation-time
            // upgrade applied to overlay geometry, never as a resolver output. Scored alongside
            // `.derived` purely to keep this switch exhaustive.
            return 1
        case .estimated:
            return 0
        }
    }

    /// Extracts the AX properties Cotabby needs from one candidate element near the current focus.
    private func candidateSnapshot(
        for element: AXUIElement,
        bundleIdentifier: String,
        focusChangeSequence: UInt64,
        focusedReading: FocusedElementReading
    ) -> AXFocusCandidate {
        // `resolveSnapshot` already read the focused element's role pair for diagnostics, and the
        // focused element is the winning candidate in the common case; re-reading would repeat two
        // AX round trips on every poll tick. `CFEqual` is a local comparison, not an IPC.
        let role: String
        let subrole: String?
        if CFEqual(element, focusedReading.element) {
            role = focusedReading.role
            subrole = focusedReading.subrole
        } else {
            role = AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: element) ?? "Unknown"
            subrole = AXHelper.stringValue(for: kAXSubroleAttribute as CFString, on: element)
        }
        let supportedAttributes = Set(AXHelper.attributeNames(on: element))
        let supportedParameterizedAttributes = Set(
            AXHelper.parameterizedAttributeNames(on: element))
        let explicitEditableFlag = AXHelper.explicitEditableFlag(on: element, attributes: supportedAttributes)
        let editableHintScore = AXHelper.editabilityHintScore(
            role: role,
            explicitEditableFlag: explicitEditableFlag
        )
        let hasStrongEditabilitySignal = AXHelper.hasStrongEditabilitySignal(
            role: role,
            explicitEditableFlag: explicitEditableFlag,
            isValueSettable: AXHelper.isValueSettable(on: element)
        ) || WebContentFieldDetector.isEditableWebArea(
            role: role,
            isFocusedElement: CFEqual(element, focusedReading.element),
            bundleIdentifier: bundleIdentifier,
            supportedAttributes: supportedAttributes
        )
        let isKnownReadOnlyRole = AXHelper.isKnownReadOnlyRole(role)
        let canBeEditableTarget = hasStrongEditabilitySignal && !isKnownReadOnlyRole
        let nativeSelection =
            canBeEditableTarget && supportedAttributes.contains(kAXSelectedTextRangeAttribute as String)
            ? AXHelper.rangeValue(for: kAXSelectedTextRangeAttribute as CFString, on: element)
            : nil

        // Chromium/WebKit contenteditables (Gmail body, Slack/Notion/Discord web, ClickUp chat)
        // expose selection only through the opaque AXTextMarker API, never kAXSelectedTextRange,
        // so they would otherwise fail the capability gate for a missing selection. Synthesize an
        // NSRange + caret-windowed text from the markers, but only when the native range is absent.
        let markerSelection =
            canBeEditableTarget && nativeSelection == nil
            ? AXHelper.synthesizeMarkerSelection(
                on: element,
                parameterizedAttributes: supportedParameterizedAttributes,
                // Mail rewrites trailing spaces as NBSP in its WebKit AX text. Give every
                // downstream session comparison the same representation as keyboard events.
                normalizeNonBreakingSpaces: bundleIdentifier == MailHeaderFieldDetector.mailBundleIdentifier
            )
            : nil

        // Uncommitted host text (system inline prediction, IME composition). Read only from fields
        // that vend the attribute (NSTextView-backed), one call per poll.
        let markedTextRange =
            canBeEditableTarget && supportedAttributes.contains(HostMarkedTextPolicy.markedRangeAttribute)
            ? AXHelper.rangeValue(for: HostMarkedTextPolicy.markedRangeAttribute as CFString, on: element)
                .flatMap { $0.length > 0 ? $0 : nil }
            : nil

        let nativeTextSelection = nativeSelection.flatMap { documentSelection in
            nativeTextWindow(
                on: element,
                selection: documentSelection,
                supportedAttributes: supportedAttributes,
                supportedParameterizedAttributes: supportedParameterizedAttributes
            ).map {
                Self.withoutHostPrediction($0, documentSelection: documentSelection, markedTextRange: markedTextRange)
            }
        }
        // Prefer the marker-windowed text when we synthesized one so `selection` (window-relative)
        // and `textValue` stay consistent; otherwise use a bounded native text window when the host
        // supports `AXStringForRange`, falling back to the full value for older/native controls.
        let textSelection = (markerSelection.map {
            AXTextSelection(text: $0.text, selection: $0.selection, trailingTextUnavailable: $0.trailingTextUnavailable)
        } ?? nativeTextSelection).map {
            restoringBlockBreaks(
                in: $0,
                on: element,
                role: role,
                supportedAttributes: supportedAttributes,
                supportedParameterizedAttributes: supportedParameterizedAttributes
            )
        }
        let selection = textSelection?.selection
        let selectionForGeometry = nativeSelection ?? markerSelection?.selection
        let textValue = textSelection?.text

        if let markerSelection {
            let textLength = (markerSelection.text as NSString).length
            let location = markerSelection.selection.location
            let length = markerSelection.selection.length
            CotabbyLogger.focus.trace(
                "CHROME-CONTENTEDITABLE synthesized selection loc=\(location) len=\(length) textLen=\(textLength)")
        }

        var inputFrameRect =
            supportedAttributes.contains("AXFrame")
            ? geometryResolver.resolveInputFrameRect(for: element)
            : nil
        let elementFrameRect = inputFrameRect

        if let currentFrame = inputFrameRect {
            var finalWidth = currentFrame.width
            var finalX = currentFrame.minX

            // Optimization: grab the parent container's width if the active element is narrow
            // so we capture the whole input bar context (e.g. Discord/Slack dynamically sized nodes).
            if let parent = AXHelper.parentElement(of: element),
               let parentFrame = AXHelper.rectValue(for: "AXFrame" as CFString, on: parent) {
                let parentCocoa = AXHelper.cocoaRect(fromAccessibilityRect: parentFrame)
                if parentCocoa.width > finalWidth {
                    finalWidth = parentCocoa.width
                    finalX = parentCocoa.minX
                }
            }

            // Enforce a minimum width to ensure we get a decent horizontal slice.
            finalWidth = max(finalWidth, 500)

            inputFrameRect = CGRect(
                x: finalX,
                y: currentFrame.minY,
                width: finalWidth,
                height: currentFrame.height
            )
        }
        let caretResult = selectionForGeometry.flatMap {
            geometryResolver.resolveCaretRect(
                for: element,
                selection: $0,
                // A marker-synthesized selection's location is window-relative, not a document
                // offset, so NSRange-based BoundsForRange would resolve the wrong caret. Native
                // selections keep their document offset here, while `textSelection` below carries
                // the bounded-window offset for text-based geometry fallbacks.
                supportsBoundsForRange: markerSelection == nil
                    && supportedParameterizedAttributes.contains(
                        kAXBoundsForRangeParameterizedAttribute as String),
                supportsFrame: supportedAttributes.contains("AXFrame"),
                cocoaAnchorFrame: inputFrameRect,
                textValue: textValue,
                textSelection: selection,
                // The run-walk throttle slot is shared across calls, so it is restricted to the
                // focused element: that is the per-tick steady-state caller, and scoping prevents
                // one slot from serving run frames collected under a different root element.
                staticRunThrottle: CFEqual(element, focusedReading.element)
                    ? staticRunWalkThrottle
                    : nil,
                focusChangeSequence: focusChangeSequence,
                supportsLineQueries: markerSelection == nil
                    && supportedParameterizedAttributes.contains(kAXLineForIndexParameterizedAttribute as String)
                    && supportedParameterizedAttributes.contains(kAXRangeForLineParameterizedAttribute as String),
                // Native fields only, and not the first time a focus session meets one: `FocusTracker`
                // resolves a newly focused field twice in a row (see `hasMet`).
                zeroLengthVerdicts: !WebContentFieldDetector.showsWebEngine(
                    bundleIdentifier: bundleIdentifier,
                    attributes: supportedAttributes,
                    parameterizedAttributes: supportedParameterizedAttributes
                ) && zeroLengthVerdicts.hasMet(
                    elementKey: AXHelper.elementIdentity(for: element), focusChangeSequence: focusChangeSequence
                ) ? zeroLengthVerdicts : nil,
                // Judged from the attribute list already read for this element and the display cache:
                // no extra round trip.
                undoesChromiumRounding: WebContentFieldDetector.isChromiumElement(supportedAttributes)
                    && AXHelper.everyDisplay(hasScale: ChromiumCaretRounding.displayScale)
            )
        }
        let caretRect = caretResult?.rect
        let caretQuality = caretResult?.quality
        // Prefer content edges the caret resolver already measured from child text runs. Hosts whose
        // caret comes from `AXBoundsForRange` never walk those runs, so fall back to asking the host
        // directly for its line geometry — that is the only way to learn a document's text margin as
        // distinct from its page edge.
        let observedContentEdges = caretResult?.observedContentEdges
            ?? lineContentEdges(
                for: LineEdgeLookup(
                    element: element,
                    // Only ask for line geometry when the offset means what the host thinks it means. A
                    // marker-synthesized selection is window-relative (see Branch 1's gate above), so
                    // handing it to `AXLineForIndex` would resolve some other visual line.
                    documentSelection: markerSelection == nil ? selectionForGeometry : nil,
                    windowSelection: selection,
                    windowText: textValue,
                    caretRect: caretRect,
                    caretQuality: caretQuality,
                    anchorFrame: inputFrameRect,
                    // Read from the attribute list already fetched for this element, so the gate adds
                    // no round trip. Hosts that do not implement these must not pay blocking calls to
                    // learn that.
                    supportsLineGeometry: Self.lineGeometryAttributes
                        .allSatisfy(supportedParameterizedAttributes.contains)
                ),
                focusChangeSequence: focusChangeSequence
            )
        // Recorded from the already-fetched attribute list (no extra AX call) so snapshot
        // assembly can classify the field as web-rendered without touching the element again.
        let vendsDOMAttributes = WebContentFieldDetector.vendsDOMAttributes(supportedAttributes)
        let elementIdentifier = AXHelper.elementIdentifier(
            for: element, bundleIdentifier: bundleIdentifier)
        // Secure-ness is NOT invariant for an element's lifetime: a page can switch the same input
        // between type=text and type=password (a show-password toggle, a sign-in step that reuses
        // the box) and AX keeps the element. The role pair was read for this poll anyway, so it is
        // judged on every poll at no extra cost. Only the label probes (role description, title,
        // description: three AX round trips) are cached for the focus session. A field seen secure
        // once stays secure for the session: revealing a password does not make it less secret, and
        // the reveal must not let the next poll record or complete it. Session scoping keeps
        // recycled element identities from ever serving a verdict to a different field.
        let isSecure: Bool
        if SecureFieldDetector.isSecureRole(role: role, subrole: subrole) {
            secureFieldVerdictCache.store(true, forKey: elementIdentifier, focusChangeSequence: focusChangeSequence)
            isSecure = true
        } else {
            isSecure = secureFieldVerdictCache.value(
                forKey: elementIdentifier,
                focusChangeSequence: focusChangeSequence
            ) {
                hasSecureLabel(element: element)
            }
        }
        let resolverCandidate = FocusCapabilityCandidate(
            editableHintScore: editableHintScore,
            hasStrongEditabilitySignal: hasStrongEditabilitySignal,
            isKnownReadOnlyRole: isKnownReadOnlyRole,
            hasTextValue: textValue != nil,
            hasSelectionRange: selection != nil,
            hasCaretBounds: caretRect != nil
        )

        return AXFocusCandidate(
            element: element,
            elementIdentifier: elementIdentifier,
            role: role,
            subrole: subrole,
            textValue: textValue,
            trailingTextUnavailable: textSelection?.trailingTextUnavailable ?? false,
            selection: selection,
            caretRect: caretRect,
            caretQuality: caretQuality,
            observedCharWidth: caretResult?.observedCharWidth,
            observedContentEdges: observedContentEdges,
            caretSourceDetail: caretResult?.sourceDetail,
            caretAllowsDeepSearch: caretResult?.allowsDeepSearch ?? true,
            caretRoundingCorrection: caretResult?.roundingCorrection ?? 0,
            inputFrameRect: inputFrameRect,
            elementFrameRect: elementFrameRect,
            markedTextRange: markedTextRange,
            isSecure: isSecure,
            vendsDOMAttributes: vendsDOMAttributes,
            canBeJudgedReadOnly: ReadOnlyFieldDetector.canJudge(attributes: supportedAttributes),
            explicitEditableFlag: explicitEditableFlag,
            usesMarkerSelection: markerSelection != nil,
            documentCaretLocation: nativeSelection?.location,
            supportedParameterizedAttributes: supportedParameterizedAttributes,
            resolverCandidate: resolverCandidate
        )
    }

    /// Drops the host's own inline prediction (marked text after the caret) from a windowed text
    /// read, translating the document-coordinate marked range into the window's coordinates.
    private static func withoutHostPrediction(
        _ window: AXTextSelection,
        documentSelection: NSRange,
        markedTextRange: NSRange?
    ) -> AXTextSelection {
        guard let markedTextRange else { return window }
        let documentOffset = documentSelection.location - window.selection.location
        let windowMarkedRange = NSRange(location: markedTextRange.location - documentOffset, length: markedTextRange.length)
        guard windowMarkedRange.location >= 0 else { return window }
        let stripped = HostMarkedTextPolicy.strippingPredictionAfterCaret(
            text: window.text,
            selection: window.selection,
            markedRange: windowMarkedRange
        )
        guard stripped != window.text else { return window }
        return AXTextSelection(
            text: stripped, selection: window.selection, trailingTextUnavailable: window.trailingTextUnavailable
        )
    }

    /// One candidate's already-fetched state that the line-margin lookup needs, bundled so the
    /// candidate site reads as a single call.
    private struct LineEdgeLookup {
        let element: AXUIElement
        /// The document-relative selection; nil for a marker-synthesized selection, whose offsets are
        /// window-relative and would resolve some other visual line.
        let documentSelection: NSRange?
        /// The same selection relative to `windowText`.
        let windowSelection: NSRange?
        /// The bounded text window around the caret.
        let windowText: String?
        let caretRect: CGRect?
        let caretQuality: CaretGeometryQuality?
        let anchorFrame: CGRect?
        let supportsLineGeometry: Bool
    }

    /// The text margin the caret's paragraph wraps to, from the per-paragraph cache when it is still
    /// valid and from the host's line-query attributes otherwise.
    private func lineContentEdges(
        for lookup: LineEdgeLookup,
        focusChangeSequence: UInt64
    ) -> ObservedContentEdges? {
        // Unsupported hosts skip even the local key work: most fields never offer line geometry.
        guard lookup.supportsLineGeometry,
              let documentSelection = lookup.documentSelection,
              let windowSelection = lookup.windowSelection,
              let windowText = lookup.windowText
        else {
            return nil
        }

        let paragraph = Self.lineContentEdgesParagraph(
            windowText: windowText,
            windowCaretLocation: windowSelection.location,
            documentCaretLocation: documentSelection.location
        )
        // Only a precise caret can say which visual line it is on; an estimated one is a guess.
        let caretIsPrecise = lookup.caretQuality == .exact || lookup.caretQuality == .derived
        return Self.cachedLineContentEdges(
            in: lineContentEdgesCache,
            key: "lineEdges:\(AXHelper.elementIdentity(for: lookup.element)):\(paragraph.key)",
            focusChangeSequence: focusChangeSequence,
            caret: LineEdgeCaret(
                location: documentSelection.location,
                preciseRect: caretIsPrecise ? lookup.caretRect : nil
            )
        ) {
            geometryResolver.resolveLineContentEdges(
                for: lookup.element,
                request: AXTextGeometryResolver.LineEdgeRequest(
                    caretLocation: documentSelection.location,
                    paragraphStart: paragraph.startOffset,
                    anchorFrame: lookup.anchorFrame,
                    supportsLineGeometry: lookup.supportsLineGeometry
                )
            )
        }
    }

    /// The caret as the line-margin cache needs it.
    nonisolated struct LineEdgeCaret: Equatable {
        /// Document offset of the caret.
        let location: Int
        /// The caret's box, only when it is a precise measurement; nil for an estimated caret, whose
        /// vertical position cannot say which line it is on.
        let preciseRect: CGRect?
    }

    /// The paragraph's margin from `cache` while its entry is still valid for `caret`, otherwise from
    /// `lookup`, whose outcome *replaces* the entry.
    ///
    /// Replacing rather than keeping outcomes side by side is what lets a measurement supersede an
    /// earlier empty-line miss for the same paragraph: press Return, type, then move back to the
    /// paragraph's start, and the caret finds the measured margin — not the miss recorded while the
    /// line was still empty. Internal so that sequence is unit-testable with a scripted lookup.
    static func cachedLineContentEdges(
        in cache: FocusSessionScopedCache<LineContentEdgesOutcome>,
        key: String,
        focusChangeSequence: UInt64,
        caret: LineEdgeCaret,
        lookup: () -> LineContentEdgesOutcome
    ) -> ObservedContentEdges? {
        if let cached = cache.cachedValue(forKey: key, focusChangeSequence: focusChangeSequence),
           !lineContentEdgesNeedRemeasure(cached, caret: caret) {
            return cached.edges
        }

        let outcome = lookup()
        cache.store(outcome, forKey: key, focusChangeSequence: focusChangeSequence)
        return outcome.edges
    }

    /// The caret's paragraph as the line-margin cache sees it.
    nonisolated struct LineEdgeParagraph: Equatable {
        /// Cache-key component naming the paragraph; see `lineContentEdgesParagraph`.
        let key: String
        /// Document offset where the paragraph starts, or nil when it lies before the text window.
        let startOffset: Int?
    }

    /// Identifies the caret's paragraph for the line-content-edge cache.
    ///
    /// A measured margin belongs to one paragraph: moving between an indented block, a list item or
    /// a table cell inside one field changes it without `focusChangeSequence` turning over. So the key
    /// names the paragraph by the document offset where it starts, found with a local string scan
    /// rather than an AX round trip. `windowText` is the bounded text around the caret, indexed by
    /// the window-relative `windowCaretLocation`; `documentCaretLocation` is the same caret in
    /// document coordinates, and their difference is the window's document origin.
    ///
    /// The hard case is a paragraph that starts before the window. Its real start is unknowable here,
    /// and the window's own origin is not a usable stand-in: `nativeTextWindow` keeps about
    /// `FocusedInputSnapshot.textWindowUTF16` units before the caret, so the origin advances as the
    /// user types (in steps, see `FocusedInputSnapshot.capturedTextStart`), and a key built from it
    /// would miss the cache whenever it moved — putting three blocking AX calls back on the typing
    /// path. Instead the origin is bucketed by the window size, so the key changes at most once per
    /// window's worth of typing. Buckets cannot merge two different such paragraphs: a caret whose
    /// paragraph start is out of view sits more than one window past that start, which is itself
    /// past any earlier paragraph, so two such carets' origins always differ by more than a bucket.
    /// The `p` and `u` prefixes keep the two key kinds from ever colliding.
    ///
    /// A caret at its paragraph's very start shares the paragraph's key. Right after Return that
    /// caret's line is still empty, so the lookup finds nothing to measure; that outcome is retried
    /// once the caret moves (see `lineContentEdgesNeedRemeasure`) and the measurement replaces it, so
    /// moving back to the start later finds the margin rather than the earlier miss.
    ///
    /// Internal (not private) so the key rule is unit-testable without live AX elements, and
    /// `nonisolated` because it is pure string arithmetic over a `Sendable` constant: inheriting the
    /// resolver's `@MainActor` isolation would force every caller onto the main actor for no reason.
    nonisolated static func lineContentEdgesParagraph(
        windowText: String,
        windowCaretLocation: Int,
        documentCaretLocation: Int
    ) -> LineEdgeParagraph {
        let window = windowText as NSString
        let caretInWindow = min(max(windowCaretLocation, 0), window.length)
        let windowDocumentOrigin = max(documentCaretLocation - caretInWindow, 0)
        let newlineBeforeCaret = window.rangeOfCharacter(
            from: .newlines,
            options: .backwards,
            range: NSRange(location: 0, length: caretInWindow)
        )

        let startOffset: Int
        if newlineBeforeCaret.location != NSNotFound {
            startOffset = windowDocumentOrigin + NSMaxRange(newlineBeforeCaret)
        } else if windowDocumentOrigin == 0 {
            // No newline before the caret and the window begins at the document start, so the
            // paragraph provably starts at offset 0.
            startOffset = 0
        } else {
            return LineEdgeParagraph(
                key: "u\(windowDocumentOrigin / FocusedInputSnapshot.textWindowUTF16)",
                startOffset: nil
            )
        }

        return LineEdgeParagraph(key: "p\(startOffset)", startOffset: startOffset)
    }

    /// Whether a cached line-margin outcome must be replaced before it is used again.
    ///
    /// - `.emptyLine` is retried once the caret has moved. It is the one failure that fixes itself —
    ///   the line after Return gains its first character — and a caret that has not moved (an idle
    ///   poll tick) is still on the same empty line, so it costs nothing while the user pauses.
    /// - `.unavailable` is never retried within the paragraph and focus session: it would fail
    ///   again, and retrying it would put AX calls on every poll tick.
    /// - `.measured` is provisional only when taken on the paragraph's first line, whose left edge
    ///   includes any first-line indent, so it may not be the margin the paragraph wraps to. Once a
    ///   precise caret sits on another visual line — its vertical centre outside the measured line's
    ///   box, read from the rect already in hand at no AX cost — the lookup runs again, and a
    ///   continuation-line result then stands for the whole paragraph.
    ///
    /// Retries need the caret to have moved since the lookup, which bounds them to one per caret
    /// move even where the caret and the line disagree at a wrap boundary.
    nonisolated static func lineContentEdgesNeedRemeasure(
        _ cached: LineContentEdgesOutcome,
        caret: LineEdgeCaret
    ) -> Bool {
        switch cached {
        case .unavailable:
            return false
        case .emptyLine(let caretLocation):
            return caret.location != caretLocation
        case .measured(let measurement):
            guard measurement.isParagraphFirstLine,
                  caret.location != measurement.caretLocation,
                  let caretRect = caret.preciseRect
            else {
                return false
            }
            let tolerance = measurement.lineRect.height * 0.25
            return caretRect.midY < measurement.lineRect.minY - tolerance
                || caretRect.midY > measurement.lineRect.maxY + tolerance
        }
    }

    /// Reads the smallest native text window the host can provide around the current selection.
    ///
    /// `AXStringForRange` is the important fast path for large Chrome and WebKit fields: instead of
    /// pulling the whole `AXValue`, we ask for the text from `FocusedInputSnapshot.capturedTextStart`
    /// to the caret and at most `FocusedInputSnapshot.textWindowUTF16` units after it. Apps that do not
    /// expose the parameterized string API still fall back to `AXValue`, preserving compatibility.
    private func nativeTextWindow(
        on element: AXUIElement,
        selection: NSRange,
        supportedAttributes: Set<String>,
        supportedParameterizedAttributes: Set<String>
    ) -> AXTextSelection? {
        func fullTextSelection() -> AXTextSelection? {
            guard supportedAttributes.contains(kAXValueAttribute as String),
                  let value = AXHelper.stringValue(for: kAXValueAttribute as CFString, on: element)
            else {
                return nil
            }

            return AXTextSelection(text: value, selection: selection)
        }

        guard supportedParameterizedAttributes.contains(kAXStringForRangeParameterizedAttribute as String),
              supportedAttributes.contains(kAXNumberOfCharactersAttribute as String),
              let rawDocumentLength = AXHelper.intValue(
                  for: kAXNumberOfCharactersAttribute as CFString,
                  on: element
              ),
              rawDocumentLength >= 0
        else {
            return fullTextSelection()
        }

        return Self.windowedTextSelection(
            selection: selection,
            documentLength: rawDocumentLength,
            contextWindow: FocusedInputSnapshot.textWindowUTF16,
            readRange: { range in
                AXHelper.parameterizedStringValue(
                    for: kAXStringForRangeParameterizedAttribute as CFString,
                    range: range,
                    on: element
                )
            }
        ) ?? fullTextSelection()
    }

    /// The caret-windowed text assembled from `readRange` (the host's `AXStringForRange`), or `nil`
    /// when the host could not read the text before the caret or the selection, which sends the
    /// caller to the full `AXValue`.
    ///
    /// A zero-length range is the empty string by definition, so it is never asked of the host:
    /// Catalyst text views (WhatsApp's composer) answer an empty range, and an empty field's
    /// `AXValue`, with `kAXErrorNoValue` rather than `""`, which would leave an empty field with
    /// no text at all and so unsupported, with no ghost and no field icon until the first keystroke.
    static func windowedTextSelection(
        selection: NSRange,
        documentLength: Int,
        contextWindow: Int,
        readRange: (NSRange) -> String?
    ) -> AXTextSelection? {
        func read(_ range: NSRange) -> String? {
            range.length == 0 ? "" : readRange(range)
        }

        let (safeLocation, safeEnd) = clampedSelectionBounds(selection, length: documentLength)

        let beforeStart = FocusedInputSnapshot.capturedTextStart(caretOffset: safeLocation, window: contextWindow)
        let beforeLength = safeLocation - beforeStart
        let afterStart = safeEnd
        let afterLength = min(max(documentLength - afterStart, 0), contextWindow)

        guard let beforeText = read(NSRange(location: beforeStart, length: beforeLength)),
              let selectedText = read(NSRange(location: safeLocation, length: safeEnd - safeLocation))
        else {
            return nil
        }
        // A failed trailing read keeps the window rather than falling back to `AXValue`. Chromium
        // fails it in every multi-block contenteditable (the window is sized from the value's length,
        // past the range text's end), and the value paired with this range-space caret would put the
        // caret before the wrong character. `restoringBlockBreaks` fills that text in from the value
        // where the two align; elsewhere the snapshot says the text after the caret is unknown.
        let trailingText = read(NSRange(location: afterStart, length: afterLength))

        let text = beforeText + selectedText + (trailingText ?? "")
        return AXTextSelection(
            text: text,
            selection: NSRange(
                location: (beforeText as NSString).length,
                length: (selectedText as NSString).length
            ),
            trailingTextUnavailable: trailingText == nil
        )
    }

    /// The selection re-read in the field's value where the host's range text runs its blocks
    /// together (Chromium's contenteditables, see `BlockBreakAlignment`): the paragraph breaks come
    /// back into the model's text and the caret line's text, and the text after the caret comes from
    /// the value instead of a range query that overshoots the range text's end. Only a window that
    /// starts at the field's start can be aligned, and a single-line field has no blocks; anything
    /// that does not align keeps the range text. Costs one `AXValue` read per poll in a web text
    /// area, bounded by `blockBreakAlignmentMaximumUTF16`. The document caret (`nativeSelection`)
    /// stays in the range space, where the host's own offset queries expect it.
    private func restoringBlockBreaks(
        in selection: AXTextSelection,
        on element: AXUIElement,
        role: String,
        supportedAttributes: Set<String>,
        supportedParameterizedAttributes: Set<String>
    ) -> AXTextSelection {
        let text = selection.text as NSString
        guard role != kAXTextFieldRole as String,
              AXHelper.readsTextMarkers(parameterizedAttributes: supportedParameterizedAttributes),
              selection.selection.location < min(FocusedInputSnapshot.textWindowUTF16, MarkerSelectionSynthesizer.defaultWindow),
              NSMaxRange(selection.selection) <= text.length
        else {
            return selection
        }
        // A window holding the whole field at the value's own length has no break left out (the
        // range text is the value then), so only the caret's side of a break is left to settle and
        // the value need not be read: the common case in hosts whose two spaces agree (Obsidian).
        let value: String
        if let documentLength = AXHelper.intValue(for: kAXNumberOfCharactersAttribute as CFString, on: element),
           documentLength == text.length {
            value = selection.text
        } else {
            guard supportedAttributes.contains(kAXValueAttribute as String),
                  let read = AXHelper.stringValue(for: kAXValueAttribute as CFString, on: element),
                  (read as NSString).length <= Self.blockBreakAlignmentMaximumUTF16
            else {
                return selection
            }
            value = read
        }
        guard let split = BlockBreakAlignment.split(
            value: value,
            rangePrefix: text.substring(to: selection.selection.location),
            rangeSelected: text.substring(with: selection.selection),
            caretStartsBlock: {
                AXHelper.caretStartsTextBlock(on: element, parameterizedAttributes: supportedParameterizedAttributes)
            }
        ) else {
            return selection
        }
        return AXTextSelection(text: split.text, selection: split.selection)
    }

    /// The value and selection with Chromium's inline address-bar completion removed. The omnibox
    /// (an `AXTextField` in a Chromium browser) autocompletes a typed prefix and leaves the added
    /// text selected through to the end of the value; a selection shaped like that, after at least
    /// one typed character, is the browser's suggestion rather than the user's selection (measured
    /// live: every keystroke in the address bar arrived as "text is currently selected"). Any other
    /// selection, and every other host, passes through untouched.
    static func strippingChromiumInlineAutocomplete(
        value: String,
        selection: NSRange,
        role: String,
        bundleIdentifier: String
    ) -> (String, NSRange) {
        let length = (value as NSString).length
        guard selection.length > 0,
              selection.location > 0,
              selection.location + selection.length == length,
              role == kAXTextFieldRole as String,
              BrowserAppDetector.isChromiumBrowser(bundleIdentifier: bundleIdentifier)
        else {
            return (value, selection)
        }
        let typed = (value as NSString).substring(to: selection.location)
        return (typed, NSRange(location: selection.location, length: 0))
    }

    /// A host whose line APIs answered nothing (CodeMirror in Obsidian) still shows its line pitch
    /// through its sibling text runs; that pitch lets the ghost wrap onto the host's next line.
    static func mergingRunLinePitch(_ metrics: HostTextMetrics?, edges: ObservedContentEdges?) -> HostTextMetrics? {
        guard metrics?.linePitch == nil, let pitch = edges?.linePitch, pitch > 0 else { return metrics }
        return HostTextMetrics(
            sampleText: metrics?.sampleText,
            sampleWidth: metrics?.sampleWidth,
            lineRect: metrics?.lineRect,
            linePitch: pitch,
            lineRectIsFromTextMarkers: metrics?.lineRectIsFromTextMarkers ?? false
        )
    }

    /// The label half of the secure verdict (the role half is judged per poll by the caller), so
    /// Cotabby can intentionally refuse to operate in sensitive fields.
    private func hasSecureLabel(element: AXUIElement) -> Bool {
        // Read the role description too: a native NSSecureTextField announces its sensitivity there
        // ("secure text field") rather than through AXDescription, so the previous role/desc/title-only
        // check missed it. SecureFieldDetector owns the (pure, testable) marker policy.
        SecureFieldDetector.hasSecureLabel(
            roleDescription: AXHelper.stringValue(for: kAXRoleDescriptionAttribute as CFString, on: element),
            title: AXHelper.stringValue(for: kAXTitleAttribute as CFString, on: element),
            descriptionLabel: AXHelper.stringValue(for: kAXDescriptionAttribute as CFString, on: element)
        )
    }

    /// What a single-line field says about itself (title, description, placeholder, DOM id), read
    /// through `fieldLabelCache`: once per focus session, refreshed after
    /// `fieldLabelRefreshInterval`.
    ///
    /// An all-empty reading from web content is returned but not cached: a web field can be read
    /// before the page has filled in its name, and caching that would leave a real sign-in box
    /// unrecognized until the next refresh. Such a field keeps paying the reads until it answers.
    /// A native field's attributes are there as soon as it is, so its empty reading is kept.
    private func fieldLabelReading(
        for candidate: AXFocusCandidate,
        focusChangeSequence: UInt64
    ) -> FieldLabelReading {
        let now = uptime()
        if let cached = fieldLabelCache.cachedValue(
            forKey: candidate.elementIdentifier, focusChangeSequence: focusChangeSequence
        ), now - cached.readAt < Self.fieldLabelRefreshInterval {
            return cached
        }

        let reading = FieldLabelReading(
            readAt: now,
            labels: [
                AXHelper.stringValue(for: kAXTitleAttribute as CFString, on: candidate.element),
                AXHelper.stringValue(for: kAXDescriptionAttribute as CFString, on: candidate.element),
                AXHelper.stringValue(for: kAXPlaceholderValueAttribute as CFString, on: candidate.element)
            ],
            // Only web content vends DOM ids; asking a native field is a wasted round trip.
            domIdentifier: candidate.vendsDOMAttributes
                ? AXHelper.stringValue(for: "AXDOMIdentifier" as CFString, on: candidate.element)
                : nil
        )
        if !reading.isEmpty || !candidate.vendsDOMAttributes {
            fieldLabelCache.store(
                reading, forKey: candidate.elementIdentifier, focusChangeSequence: focusChangeSequence
            )
        }
        return reading
    }
}

/// The attributes `CredentialFieldDetector` and `SearchFieldDetector` judge a field by, cached per
/// focus session.
private struct FieldLabelReading {
    /// `uptime()` when the attributes were read, so the reading can be refreshed.
    let readAt: TimeInterval
    let labels: [String?]
    let domIdentifier: String?

    /// True when the field answered nothing usable, so a web field's reading may simply be early.
    var isEmpty: Bool {
        (labels + [domIdentifier]).allSatisfy { ($0 ?? "").isEmpty }
    }
}

/// The outcome of the candidate search around the focused element.
private enum FocusCandidateResolution {
    /// The first candidate exposing every required capability.
    case resolved(AXFocusCandidate)
    /// No candidate qualified. The closest one's gaps explain why; nil when nothing was evaluated.
    /// The focused element's own `AXEditable` comes along, already read, when it was looked at.
    /// `sawUnreadableField` says a text or secure field was among the elements that fell short.
    case unresolved(
        bestPartial: FocusCapabilityCandidateEvaluation?, focusedEditableFlag: Bool?, sawUnreadableField: Bool
    )
}

/// The focused element together with its already-read role pair, so candidate snapshotting can
/// reuse the reads `resolveSnapshot` performed for diagnostics instead of repeating the IPC.
private struct FocusedElementReading {
    let element: AXUIElement
    let role: String
    let subrole: String?
}

struct AXTextSelection {
    let text: String
    let selection: NSRange
    /// See `FocusedInputSnapshot.trailingTextUnavailable`. A selection rebuilt from the field's
    /// value (`restoringBlockBreaks`) has its trailing text again and drops the flag.
    var trailingTextUnavailable = false
}

/// AX data read from one candidate element near the current focus.
/// This keeps candidate search state local to the resolver instead of leaking it into the tracker.
private struct AXFocusCandidate {
    let element: AXUIElement
    let elementIdentifier: String
    let role: String
    let subrole: String?
    let textValue: String?
    /// See `FocusedInputSnapshot.trailingTextUnavailable`.
    let trailingTextUnavailable: Bool
    let selection: NSRange?
    let caretRect: CGRect?
    let caretQuality: CaretGeometryQuality?
    let observedCharWidth: CGFloat?
    let observedContentEdges: ObservedContentEdges?
    let caretSourceDetail: CaretSourceDetail?
    let caretAllowsDeepSearch: Bool
    /// See `CaretGeometryResult.roundingCorrection`.
    let caretRoundingCorrection: CGFloat
    let inputFrameRect: CGRect?
    /// The element's own `AXFrame` before any widening (see `FocusedInputSnapshot.elementFrameRect`).
    let elementFrameRect: CGRect?
    /// The host's uncommitted text range in document coordinates (see `HostMarkedTextPolicy`).
    let markedTextRange: NSRange?
    let isSecure: Bool
    /// Whether the element advertises DOM-reflection attributes, marking it as web-engine
    /// content (see `WebContentFieldDetector`).
    let vendsDOMAttributes: Bool
    /// Whether the host's answers can show this field to be read-only (`ReadOnlyFieldDetector.canJudge`).
    let canBeJudgedReadOnly: Bool
    /// The element's own `AXEditable`; nil when it does not offer one.
    let explicitEditableFlag: Bool?
    /// True when the selection was synthesized from text markers, so `selection` is window-relative
    /// and the NSRange geometry APIs cannot be used against it.
    let usesMarkerSelection: Bool
    /// The caret offset in the host's document coordinates when a native selection range exists.
    let documentCaretLocation: Int?
    let supportedParameterizedAttributes: Set<String>
    let resolverCandidate: FocusCapabilityCandidate
}
