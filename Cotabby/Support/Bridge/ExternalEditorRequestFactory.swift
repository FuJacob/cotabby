import Foundation

/// File overview:
/// Translates a plugin's `ExternalEditorContext` into the same `SuggestionRequest` the AX path
/// builds.
///
/// This is the one place the bridge touches prompt policy. Keeping it separate from the coordinator
/// (mirroring `SuggestionRequestFactory`'s role for the AX pipeline) means:
///
/// - budget, word-range, language, and prompt-shape rules cannot drift between the two paths;
/// - the "should we generate at all?" gate is the same pure rule;
/// - the coordinator stays about debounce, latest-wins cancellation, and acceptance, not prompt
///   construction;
/// - it can be unit-tested with a context and a settings snapshot, no socket and no AX.
///
/// The only thing this factory does *not* reuse is visual context, clipboard, or typing history.
/// A bridge request is intentionally text-only: the plugin's prefix/suffix already carry the
/// writing context, and pulling clipboard/OCR into a socket-driven request would widen the
/// privacy surface for no benefit.
enum ExternalEditorRequestFactory {
    // Six independent inputs to a pure policy builder. Grouping them into a struct would only move
    // the same values one line up at every call site; `OverlayController.makeLayout` takes the same
    // scoped exception for the same reason.
    /// Returns `nil` when the context should not produce a request at all (blank prefix, or a
    /// caret parked inside a token where a forward continuation would splice the text).
    static func buildRequest( // swiftlint:disable:this function_parameter_count
        context: ExternalEditorContext,
        settings: SuggestionSettingsSnapshot,
        configuration: SuggestionConfiguration,
        applicationName: String,
        bundleIdentifier: String,
        generation: UInt64
    ) -> SuggestionRequestBuildResult? {
        let trailing = context.suffix ?? ""
        guard SuggestionRequestFactory.shouldGenerateSuggestion(
            for: context.prefix,
            trailingText: trailing,
            suggestWithinWords: settings.suggestWithinWords
        ) else {
            return nil
        }

        let focusedContext = FocusedInputContext(
            externalEditorPrefix: context.prefix,
            trailingText: trailing,
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            // The bridge cannot read a real window title. The reported surface name, else the file
            // path, is the closest stable surface cue; the surface composer sanitizes it before it
            // reaches a prompt (and code editors suppress surface context entirely).
            windowTitle: context.windowTitle ?? context.surface ?? context.path,
            generation: generation
        )

        let wordRange = context.options?.maxWords.map {
            SuggestionWordRange.clamped(low: 1, high: $0)
        }

        return SuggestionRequestFactory.buildRequest(
            context: focusedContext,
            settings: settings,
            configuration: configuration,
            clipboardContext: nil,
            visualContextSummary: nil,
            historyExamples: [],
            conversationContext: context.extraContext,
            isMultiLineEnabledOverride: context.options?.multiLine,
            wordRangeOverride: wordRange
        )
    }
}
