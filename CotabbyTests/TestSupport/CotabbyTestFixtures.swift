import ApplicationServices
import CoreGraphics
import Foundation
@testable import Cotabby

/// Shared constructors for tests that exercise Cotabby's pure autocomplete domain.
///
/// These helpers keep each test focused on the rule it is locking down. The production types are
/// intentionally explicit value objects, so building them inline in every test would bury the
/// meaningful input under repeated boilerplate.
enum CotabbyTestFixtures {
    static func focusedInputSnapshot(
        applicationName: String = "TestApp",
        bundleIdentifier: String = "com.example.TestApp",
        processIdentifier: Int32 = 123,
        elementIdentifier: String = "field",
        role: String = "AXTextField",
        subrole: String? = nil,
        caretRect: CGRect = CGRect(x: 10, y: 20, width: 2, height: 18),
        inputFrameRect: CGRect? = CGRect(x: 0, y: 0, width: 240, height: 32),
        caretSource: String = "test",
        caretQuality: CaretGeometryQuality = .exact,
        observedCharWidth: CGFloat? = nil,
        observedContentEdges: ObservedContentEdges? = nil,
        precedingText: String = "Hello",
        trailingText: String = "",
        trailingTextUnavailable: Bool = false,
        selection: NSRange? = nil,
        isSecure: Bool = false,
        isIntegratedTerminal: Bool = false,
        isWebContentField: Bool = false,
        isTerminalCaretLine: Bool = false,
        focusChangeSequence: UInt64 = 1,
        focusedURLString: String? = nil,
        windowTitle: String? = nil,
        fieldPlaceholder: String? = nil,
        hostMarkedTextRange: NSRange? = nil
    ) -> FocusedInputSnapshot {
        let resolvedSelection = selection
            ?? NSRange(location: (precedingText as NSString).length, length: 0)

        return FocusedInputSnapshot(
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            processIdentifier: processIdentifier,
            elementIdentifier: elementIdentifier,
            role: role,
            subrole: subrole,
            caretRect: caretRect,
            inputFrameRect: inputFrameRect,
            caretSource: caretSource,
            caretQuality: caretQuality,
            observedCharWidth: observedCharWidth,
            observedContentEdges: observedContentEdges,
            precedingText: precedingText,
            trailingText: trailingText,
            trailingTextUnavailable: trailingTextUnavailable,
            selection: resolvedSelection,
            isSecure: isSecure,
            isIntegratedTerminal: isIntegratedTerminal,
            isWebContentField: isWebContentField,
            isTerminalCaretLine: isTerminalCaretLine,
            focusChangeSequence: focusChangeSequence,
            focusedURLString: focusedURLString,
            windowTitle: windowTitle,
            fieldPlaceholder: fieldPlaceholder,
            hostMarkedTextRange: hostMarkedTextRange
        )
    }

    /// The published focus state for a field: the app identity always comes from the field itself,
    /// so a test cannot build a snapshot whose app and context disagree.
    static func focusSnapshot(
        for context: FocusedInputSnapshot,
        capability: FocusCapability = .supported
    ) -> FocusSnapshot {
        FocusSnapshot(
            applicationName: context.applicationName,
            bundleIdentifier: context.bundleIdentifier,
            capability: capability,
            context: context
        )
    }

    static func focusedInputContext(
        applicationName: String = "TestApp",
        bundleIdentifier: String = "com.example.TestApp",
        processIdentifier: Int32 = 123,
        elementIdentifier: String = "field",
        caretRect: CGRect = CGRect(x: 10, y: 20, width: 2, height: 18),
        inputFrameRect: CGRect? = CGRect(x: 0, y: 0, width: 240, height: 32),
        caretQuality: CaretGeometryQuality = .exact,
        observedCharWidth: CGFloat? = nil,
        observedContentEdges: ObservedContentEdges? = nil,
        precedingText: String = "Hello",
        trailingText: String = "",
        selection: NSRange? = nil,
        isSecure: Bool = false,
        isIntegratedTerminal: Bool = false,
        isWebContentField: Bool = false,
        isTerminalCaretLine: Bool = false,
        focusChangeSequence: UInt64 = 1,
        focusedURLString: String? = nil,
        windowTitle: String? = nil,
        fieldPlaceholder: String? = nil,
        generation: UInt64 = 1
    ) -> FocusedInputContext {
        FocusedInputContext(
            snapshot: focusedInputSnapshot(
                applicationName: applicationName,
                bundleIdentifier: bundleIdentifier,
                processIdentifier: processIdentifier,
                elementIdentifier: elementIdentifier,
                caretRect: caretRect,
                inputFrameRect: inputFrameRect,
                caretQuality: caretQuality,
                observedCharWidth: observedCharWidth,
                observedContentEdges: observedContentEdges,
                precedingText: precedingText,
                trailingText: trailingText,
                selection: selection,
                isSecure: isSecure,
                isIntegratedTerminal: isIntegratedTerminal,
                isWebContentField: isWebContentField,
                isTerminalCaretLine: isTerminalCaretLine,
                focusChangeSequence: focusChangeSequence,
                focusedURLString: focusedURLString,
                windowTitle: windowTitle,
                fieldPlaceholder: fieldPlaceholder
            ),
            generation: generation
        )
    }

    static func suggestionRequest(
        applicationName: String = "TestApp",
        bundleIdentifier: String = "com.example.TestApp",
        processIdentifier: Int32 = 123,
        elementIdentifier: String = "field",
        inputFrameRect: CGRect? = CGRect(x: 0, y: 0, width: 240, height: 32),
        prefixText: String = "Hello",
        prompt: String = "PROMPT",
        precedingText: String? = nil,
        trailingText: String = "",
        generation: UInt64 = 1,
        maxPredictionTokens: Int = 8,
        topK: Int = 20,
        maxSuffixCharacters: Int = 192,
        completionLengthInstruction: String = "Return only the next few words.",
        userName: String? = nil,
        customRules: [String] = [],
        extendedContext: String? = nil,
        languageInstruction: String? = nil,
        clipboardContext: String? = nil,
        visualContextSummary: String? = nil,
        historyExamples: [String] = [],
        surfaceContext: SurfaceContext? = nil,
        isMultiLineEnabled: Bool = false
    ) -> SuggestionRequest {
        let resolvedPrecedingText = precedingText ?? prefixText
        let context = focusedInputContext(
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            processIdentifier: processIdentifier,
            elementIdentifier: elementIdentifier,
            inputFrameRect: inputFrameRect,
            precedingText: resolvedPrecedingText,
            trailingText: trailingText,
            generation: generation
        )

        return SuggestionRequest(
            context: context,
            prefixText: prefixText,
            prompt: prompt,
            generation: generation,
            maxPredictionTokens: maxPredictionTokens,
            temperature: 0.1,
            topK: topK,
            topP: 0.7,
            minP: 0.08,
            repetitionPenalty: 1.05,
            randomSeed: 42,
            maxSuffixCharacters: maxSuffixCharacters,
            completionLengthInstruction: completionLengthInstruction,
            userName: userName,
            customRules: customRules,
            extendedContext: extendedContext,
            languageInstruction: languageInstruction,
            clipboardContext: clipboardContext,
            visualContextSummary: visualContextSummary,
            surfaceContext: surfaceContext,
            historyExamples: historyExamples,
            isMultiLineEnabled: isMultiLineEnabled
        )
    }

    static func activeSession(
        fullText: String = " world again",
        consumedCharacterCount: Int = 0,
        basePrecedingText: String = "Hello",
        baseTrailingText: String = "",
        processIdentifier: Int32 = 123,
        latency: TimeInterval = 0.1
    ) -> ActiveSuggestionSession {
        ActiveSuggestionSession(
            baseContext: focusedInputContext(
                processIdentifier: processIdentifier,
                precedingText: basePrecedingText,
                trailingText: baseTrailingText
            ),
            fullText: fullText,
            consumedCharacterCount: consumedCharacterCount,
            latency: latency
        )
    }

    static func overlayGeometry(
        caretRect: CGRect = CGRect(x: 10, y: 20, width: 2, height: 18),
        inputFrameRect: CGRect? = CGRect(x: 0, y: 0, width: 240, height: 32),
        caretQuality: CaretGeometryQuality = .exact,
        isCaretAtEndOfLine: Bool = true,
        observedCharWidth: CGFloat? = nil,
        isRightToLeft: Bool = false,
        observedContentEdges: ObservedContentEdges? = nil,
        isCaretLineVerticallyUncalibrated: Bool = false
    ) -> SuggestionOverlayGeometry {
        SuggestionOverlayGeometry(
            caretRect: caretRect,
            inputFrameRect: inputFrameRect,
            caretQuality: caretQuality,
            isCaretAtEndOfLine: isCaretAtEndOfLine,
            observedCharWidth: observedCharWidth,
            isRightToLeft: isRightToLeft,
            observedContentEdges: observedContentEdges,
            isCaretLineVerticallyUncalibrated: isCaretLineVerticallyUncalibrated
        )
    }

    static func focusCapabilityCandidate(
        editableHintScore: Int = 0,
        hasStrongEditabilitySignal: Bool = true,
        isKnownReadOnlyRole: Bool = false,
        hasTextValue: Bool = true,
        hasSelectionRange: Bool = true,
        hasCaretBounds: Bool = true
    ) -> FocusCapabilityCandidate {
        FocusCapabilityCandidate(
            editableHintScore: editableHintScore,
            hasStrongEditabilitySignal: hasStrongEditabilitySignal,
            isKnownReadOnlyRole: isKnownReadOnlyRole,
            hasTextValue: hasTextValue,
            hasSelectionRange: hasSelectionRange,
            hasCaretBounds: hasCaretBounds
        )
    }

    static func inputEvent(
        kind: CapturedInputEvent.Kind,
        keyCode: CGKeyCode = 0,
        characters: String = "",
        flags: CGEventFlags = []
    ) -> CapturedInputEvent {
        CapturedInputEvent(
            kind: kind,
            keyCode: keyCode,
            characters: characters,
            flags: flags
        )
    }

    static func settingsSnapshot(
        isGloballyEnabled: Bool = true,
        isTemporarilyPaused: Bool = false,
        disabledAppBundleIdentifiers: Set<String> = [],
        suggestInIntegratedTerminals: Bool = false,
        suggestInGhostty: Bool = false,
        isLowPowerModeAutoDisableEnabled: Bool = false,
        selectedEngine: SuggestionEngineKind = .llamaOpenSource,
        selectedWordCountPreset: SuggestionWordCountPreset = .sevenToTwelve,
        isUsingCustomWordCountRange: Bool = false,
        customWordCountRange: SuggestionWordRange = SuggestionWordRange(lowWords: 5, highWords: 15),
        isClipboardContextEnabled: Bool = true,
        isSurfaceContextEnabled: Bool = true,
        userName: String = "",
        customRules: [String] = [],
        extendedContext: String = "",
        responseLanguages: [String] = [],
        debounceMilliseconds: Int = 50,
        focusPollIntervalMilliseconds: Int = 50,
        isMultiLineEnabled: Bool = false,
        suggestWithinWords: Bool = true,
        showFollowingWords: Bool = true,
        suppressedTriggerPrefixes: [String] = TriggerPrefixSuppressionPolicy.defaultPrefixes,
        autoAcceptTrailingPunctuation: Bool = true,
        addSpaceAfterAccept: Bool = false,
        streamSuggestionsWhileGenerating: Bool = false,
        predictAheadWhileTyping: Bool = true,
        isFastModeEnabled: Bool = false,
        mirrorPreference: MirrorPreference = .auto,
        acceptanceGranularity: AcceptanceGranularity = .word,
        suppressCompletionsOnTypo: Bool = false,
        offerTypoCorrections: Bool = false,
        enabledSpellingDictionaryCodes: [String] = SpellingDictionaryCatalog.defaultEnabledCodes,
        automaticallyFixTypos: Bool = false,
        doubleTapAcceptsEntireSuggestion: Bool = false,
        tabLeavesSingleLineFields: Bool = false,
        fullAcceptanceOverrideBundleIdentifiers: Set<String> = []
    ) -> SuggestionSettingsSnapshot {
        SuggestionSettingsSnapshot(
            isGloballyEnabled: isGloballyEnabled,
            isTemporarilyPaused: isTemporarilyPaused,
            disabledAppBundleIdentifiers: disabledAppBundleIdentifiers,
            suggestInIntegratedTerminals: suggestInIntegratedTerminals,
            suggestInGhostty: suggestInGhostty,
            isLowPowerModeAutoDisableEnabled: isLowPowerModeAutoDisableEnabled,
            selectedEngine: selectedEngine,
            selectedWordCountPreset: selectedWordCountPreset,
            isUsingCustomWordCountRange: isUsingCustomWordCountRange,
            customWordCountRange: customWordCountRange,
            isClipboardContextEnabled: isClipboardContextEnabled,
            isSurfaceContextEnabled: isSurfaceContextEnabled,
            userName: userName,
            customRules: customRules,
            extendedContext: extendedContext,
            responseLanguages: responseLanguages,
            debounceMilliseconds: debounceMilliseconds,
            focusPollIntervalMilliseconds: focusPollIntervalMilliseconds,
            isMultiLineEnabled: isMultiLineEnabled,
            suggestWithinWords: suggestWithinWords,
            showFollowingWords: showFollowingWords,
            suppressedTriggerPrefixes: suppressedTriggerPrefixes,
            autoAcceptTrailingPunctuation: autoAcceptTrailingPunctuation,
            addSpaceAfterAccept: addSpaceAfterAccept,
            streamSuggestionsWhileGenerating: streamSuggestionsWhileGenerating,
            predictAheadWhileTyping: predictAheadWhileTyping,
            isFastModeEnabled: isFastModeEnabled,
            mirrorPreference: mirrorPreference,
            acceptanceGranularity: acceptanceGranularity,
            suppressCompletionsOnTypo: suppressCompletionsOnTypo,
            offerTypoCorrections: offerTypoCorrections,
            enabledSpellingDictionaryCodes: enabledSpellingDictionaryCodes,
            automaticallyFixTypos: automaticallyFixTypos,
            doubleTapAcceptsEntireSuggestion: doubleTapAcceptsEntireSuggestion,
            tabLeavesSingleLineFields: tabLeavesSingleLineFields,
            fullAcceptanceOverrideBundleIdentifiers: fullAcceptanceOverrideBundleIdentifiers
        )
    }
}

/// Acceptance-focused tests inspect the consumed prefix frequently. Keeping this projection in
/// the test module avoids expanding the production session API for assertion convenience alone.
extension ActiveSuggestionSession {
    var acceptedText: String {
        String(fullText.prefix(max(consumedCharacterCount, 0)))
    }
}

/// Runtime fakes use the common successful-output shape across several test files. Defining the
/// shorthand in the test module keeps production callers on the explicit initializer.
extension LlamaGenerationOutput {
    static func text(_ text: String) -> LlamaGenerationOutput {
        LlamaGenerationOutput(text: text, averageLogprob: nil, suppressedByLowConfidence: false)
    }
}
