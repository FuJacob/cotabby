import AppKit
import SwiftUI

/// File overview:
/// The field on setup's "Try it" page. It starts with a scripted sentence (`SetupTryItScript`) and then
/// becomes a real field that Cotabby suggests in.
///
/// `FocusTracker` ignores Cotabby's own windows except for one accessibility identifier, which it reads
/// again on every poll. So the field goes without it during the script, or a real suggestion would be drawn
/// over the sample and take its Tab, and gets it at the moment the script ends.
struct SetupTryItField: NSViewRepresentable {
    /// Only read when the view is made. From then on the text view owns its text and the script.
    let initialScript: SetupTryItScript
    let keys: SetupTryItKeys
    let isRecordingKey: Bool
    let onScriptChange: (SetupTryItScript) -> Void
    let onFocusChange: (Bool) -> Void

    static let height: CGFloat = 50

    func makeNSView(context: Context) -> NSScrollView {
        let textView = SetupTryItTextView(frame: .zero)
        textView.configure()
        textView.keys = keys
        textView.begin(initialScript)

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? SetupTryItTextView else { return }
        textView.onScriptChange = onScriptChange
        textView.onFocusChange = onFocusChange
        textView.keys = keys
        textView.setRecordingKey(isRecordingKey)
    }
}

final class SetupTryItTextView: NSTextView {
    static let sampleIdentifier = "com.cotabby.setup.try-it-sample"
    private static let fontSize: CGFloat = 16

    private(set) var script = SetupTryItScript()
    private(set) var isRecordingKey = false
    var onScriptChange: ((SetupTryItScript) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var keys = SetupTryItKeys() {
        didSet {
            guard keys != oldValue else { return }
            needsDisplay = true
            describeForVoiceOver()
        }
    }

    private var keyMonitor: Any?
    /// When the last of the sample was accepted.
    private var sampleAcceptedAt: TimeInterval?

    // Keeps the runner's back-deployed isolated deinit out of it, as in `EndpointEditor`.
    nonisolated deinit {}

    // MARK: - Setup

    func configure() {
        let font = NSFont.systemFont(ofSize: Self.fontSize)
        self.font = font
        textColor = NSColor(DesignColor.text)
        insertionPointColor = NSColor(DesignColor.text)
        isRichText = false
        drawsBackground = false
        allowsUndo = true
        // Nothing may rewrite the sentence or draw a second gray prediction in it.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticTextCompletionEnabled = false
        isContinuousSpellCheckingEnabled = false
        inlinePredictionType = .no

        // One line, centered. More text scrolls.
        let lineHeight = layoutManager?.defaultLineHeight(for: font) ?? 19
        textContainerInset = NSSize(width: 10, height: ((SetupTryItField.height - lineHeight) / 2).rounded(.down))
        minSize = NSSize(width: 0, height: SetupTryItField.height)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        textContainer?.widthTracksTextView = true
        setAccessibilityLabel("Practice message")
    }

    func begin(_ script: SetupTryItScript) {
        self.script = script
        string = script.typed
        setSelectedRange(endOfText)
        updateIdentifier()
        describeForVoiceOver()
    }

    /// The sample goes on from the end of the sentence, so it is hidden and cannot be accepted anywhere else.
    private var isCaretAtEnd: Bool { selectedRange() == endOfText }

    override func setSelectedRanges(
        _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool
    ) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        needsDisplay = true
        describeForVoiceOver()
    }

    private var endOfText: NSRange { NSRange(location: (string as NSString).length, length: 0) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard window != nil else { return }
        // A monitor sees keys before the window does. The page's Continue button answers to Return and accept
        // keys may hold Command, and both would otherwise be taken before `keyDown` reaches this view.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  window.firstResponder === self else { return event }
            return self.handleKey(event) ? nil : event
        }
        // Later, because the page around this view is still being put together.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isRecordingKey else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    // MARK: - Focus

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { reportFocus(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { reportFocus(false) }
        return accepted
    }

    /// Focus can move while SwiftUI is updating, when state must not change.
    private func reportFocus(_ isFocused: Bool) {
        DispatchQueue.main.async { [weak self] in self?.onFocusChange?(isFocused) }
    }

    /// The field lets go of focus while a key is being recorded. Otherwise a real suggestion in it could take
    /// the very key the user is trying to record.
    func setRecordingKey(_ isRecording: Bool) {
        guard isRecordingKey != isRecording else { return }
        isRecordingKey = isRecording
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self.isRecordingKey ? nil : self)
        }
    }

    // MARK: - Keys

    /// Returns true when the key is used up here.
    func handleKey(_ event: NSEvent) -> Bool {
        // An input method that is composing text needs every key, Tab and Return included.
        guard !isRecordingKey, !hasMarkedText() else { return false }
        let keyCode = CGKeyCode(event.keyCode)
        let modifiers = ShortcutModifierMask(nsEventFlags: event.modifierFlags)
        if script.isRunning, isCaretAtEnd, let action = keys.action(keyCode: keyCode, modifiers: modifiers) {
            accept(action, event: event)
            return true
        }
        script.otherKeyPressed()
        switch keyCode {
        case 53 where modifiers.isEmpty:
            // The way out by keyboard: after this, Return presses Continue.
            window?.makeFirstResponder(nil)
            return true
        case 36, 76:
            // The field is one line, and Return must not leave the page by accident.
            return !modifiers.contains(.command)
        case 48 where modifiers == .shift:
            leaveField(forward: false)
            return true
        case 48 where modifiers.isEmpty:
            // Tab got here, so there was nothing for it to accept. Right after the sample that is a press too
            // many, which should do nothing rather than throw the user out.
            if !event.isARepeat, !isJustAfterSample(event) { leaveField(forward: true) }
            return true
        default:
            return false
        }
    }

    private func isJustAfterSample(_ event: NSEvent) -> Bool {
        guard let sampleAcceptedAt, keys.action(keyCode: 48, modifiers: []) != nil else { return false }
        return event.timestamp - sampleAcceptedAt < 1
    }

    private func leaveField(forward: Bool) {
        guard let window else { return }
        if forward { window.selectNextKeyView(self) } else { window.selectPreviousKeyView(self) }
        // Without another control to go to, at least let go.
        if window.firstResponder === self { window.makeFirstResponder(nil) }
    }

    // MARK: - Script

    private func accept(_ action: SetupTryItKeys.Action, event: NSEvent) {
        let accepted = switch action {
        case .acceptNext:
            script.acceptNext(
                keys.granularity, at: event.timestamp, isRepeat: event.isARepeat, doubleTapTakesAll: keys.isDoubleTap,
                addsSpace: keys.addsSpace
            )
        case .acceptAll: script.acceptAll(addsSpace: keys.addsSpace)
        }
        guard let accepted else { return }
        if !script.isRunning { sampleAcceptedAt = event.timestamp }
        // The script has moved already, so the change this reports matches it and is not taken for typing.
        insertText(accepted, replacementRange: endOfText)
        setSelectedRange(endOfText)
        scriptChanged()
        announce(accepted: accepted)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        endSampleIfTextDiffers()
    }

    /// An input method can keep what it composed without changing the text again, so this is its only sign.
    override func unmarkText() {
        let wasComposing = hasMarkedText()
        super.unmarkText()
        if wasComposing { endSampleIfTextDiffers() }
    }

    private func endSampleIfTextDiffers() {
        guard script.isRunning, !hasMarkedText() else { return }
        let previous = script
        script.textChanged(to: string)
        if script != previous { scriptChanged() }
    }

    private func scriptChanged() {
        needsDisplay = true
        updateIdentifier()
        describeForVoiceOver()
        onScriptChange?(script)
    }

    /// This is the whole handover: the next focus poll reads the identifier and lets Cotabby in.
    private func updateIdentifier() {
        setAccessibilityIdentifier(
            script.isRunning ? Self.sampleIdentifier : ContextLivePreview.accessibilityIdentifier
        )
    }

    // MARK: - Drawing

    /// The suggestion is drawn, never put in the text, so nothing has to be taken out again as the user types.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard script.isRunning, isCaretAtEnd, !hasMarkedText(), let font, let layoutManager, let textContainer,
              layoutManager.numberOfGlyphs > 0 else { return }
        layoutManager.ensureLayout(for: textContainer)
        let last = layoutManager.numberOfGlyphs - 1
        let line = layoutManager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
        let glyph = layoutManager.boundingRect(forGlyphRange: NSRange(location: last, length: 1), in: textContainer)
        let start = textContainerOrigin.x + glyph.maxX
        let baseline = textContainerOrigin.y + line.minY + layoutManager.location(forGlyphAt: last).y

        let suggestion = NSAttributedString(
            string: script.remaining,
            attributes: [.font: font, .foregroundColor: NSColor(DesignColor.suggestion)]
        )
        // Without `.usesLineFragmentOrigin` the point is the baseline, which keeps both texts on one line.
        suggestion.draw(with: NSRect(x: start, y: baseline, width: 0, height: 0), options: [], context: nil)
        if let label = keys.hintLabel {
            drawKeycap(label, left: start + suggestion.size().width + 10, centerY: textContainerOrigin.y + line.midY)
        }
    }

    /// `DesignKeycap`, drawn here because it has to follow the text.
    private func drawKeycap(_ label: String, left: CGFloat, centerY: CGFloat) {
        let text = NSAttributedString(
            string: label,
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(DesignColor.text)]
        )
        let size = text.size()
        let cap = NSRect(
            x: left.rounded(), y: (centerY - (size.height + 4) / 2).rounded(),
            width: max(22, (size.width + 14).rounded(.up)), height: (size.height + 4).rounded()
        )
        let outline = NSBezierPath(roundedRect: cap.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        NSColor(DesignColor.edge).setStroke()
        outline.stroke()
        text.draw(at: NSPoint(x: cap.midX - size.width / 2, y: cap.midY - size.height / 2))
    }

    // MARK: - VoiceOver

    private func describeForVoiceOver() {
        let wayOut = "To continue, press Escape, then Return."
        setAccessibilityHelp(
            script.isRunning && isCaretAtEnd ? "\(SetupTryItWording.spokenSuggestion(script, keys: keys)) \(wayOut)" : wayOut
        )
    }

    private func announce(accepted: String) {
        let word = accepted.trimmingCharacters(in: .whitespaces)
        let next = script.isRunning
            ? "Next: \(script.remaining.trimmingCharacters(in: .whitespaces))"
            : "That was all of it."
        NSAccessibility.post(element: window ?? self, notification: .announcementRequested, userInfo: [
            .announcement: "Accepted \(word). \(next)",
            .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }
}
