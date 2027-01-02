# Cotabby Architecture

This is the ten-minute maintainer map for Cotabby. It explains the product loop, ownership
boundaries, reliability rules, and the best files to read before changing behavior. It is intentionally
a roadmap rather than an encyclopedia.

## What Cotabby Is

Cotabby is a macOS menu bar agent that provides inline autocomplete in other applications:

1. Find the focused editable field through macOS Accessibility.
2. Observe global keyboard input without taking focus.
3. Gate work using permissions, field capability, settings, and runtime state.
4. Build a bounded request from caret text and optional context.
5. Generate through Apple Intelligence, an in-process llama.cpp model, or a user-configured
   OpenAI-compatible endpoint.
6. Normalize the result into a safe short continuation.
7. Render inline ghost text or a mirror card near the caret.
8. Reconcile typing against the active suggestion and insert accepted chunks through configurable
   shortcuts.

The product is local-first, not unconditionally offline. Apple Intelligence and the bundled
open-source path run on the Mac. An endpoint can be loopback, on the local network, or a public HTTPS
service; when selected, the bounded request is sent to that server.

## Architectural Constraints

These rules explain most of the structure:

- There is one app-lifetime dependency graph. Views never create process-wide services.
- Accessibility state is eventually consistent and app-specific. Every async result can be stale.
- Generation, presentation, and insertion fail closed for secure and unsupported fields. Early
  acquisition has a current secure-field caveat described under privacy below.
- User text and optional context are bounded before generation.
- On-device work stays local unless the user explicitly selects an endpoint engine.
- Global input is observed in a fail-open way; Cotabby consumes only events it successfully handles.
- MainActor owns UI, published state, AppKit, and most AX access. OCR, downloads, and generation do
  not block it.
- Mutable native llama state is explicitly serialized and released before process teardown.
- Pure policy belongs outside coordinators so the state machine remains testable.

## Repository Map

- [Cotabby/App](Cotabby/App): application entry point, composition root, lifecycle, and coordinators.
- [Cotabby/UI](Cotabby/UI): SwiftUI and AppKit-facing presentation for settings, onboarding, menus,
  previews, and user surfaces.
- [Cotabby/Services](Cotabby/Services): side-effectful boundaries for AX, event taps, insertion,
  capture/OCR, generation, downloads, permissions, updates, and AppKit panels.
- [Cotabby/Models](Cotabby/Models): shared values, settings, states, configuration, and protocol
  contracts.
- [Cotabby/Support](Cotabby/Support): deterministic rules, prompt rendering, normalization,
  reconciliation, layout, and low-level bridging helpers.
- [CotabbyTests](CotabbyTests): unit tests and microbenchmarks, with emphasis on pure Support and
  Models behavior.
- CotabbyInference: the llama.cpp Swift wrapper consumed from an external SwiftPM package
  (`FuJacob/cotabbyinference`), pinned to an exact revision in `project.yml` and in
  `scripts/prepare_cotabby_workspace.sh`; native code is not vendored here. Native API changes land
  upstream first, then both pins move together.

[SOURCE_LAYOUT.md](SOURCE_LAYOUT.md) expands this map into the canonical nested source and test
layout. Child folders name stable responsibilities inside a subsystem; they do not create Swift
namespaces or additional build targets.

Folder names describe the dominant responsibility, not the UI framework. Cotabby/UI contains
SwiftUI views, while AppKit panel/window controllers live mostly under Cotabby/Services/Presentation or app
coordinators because they own process-level presentation behavior.

## End-to-End Data Flow

~~~text
CGEvent and focus poll
  -> FocusTracker
  -> FocusSnapshotResolver + AXTextGeometryResolver
  -> FocusSnapshot
  -> SuggestionCoordinator
       -> availability and native correction
       -> debounce + current work identity
       -> SuggestionRequestFactory
            -> bounded AX / surface / clipboard / visual / user context
       -> SuggestionEngineRouter
            -> Apple | in-process llama | OpenAI-compatible endpoint
       -> SuggestionTextNormalizer + seam guards
       -> SuggestionInteractionState
       -> SuggestionOverlayPresenter -> OverlayController
  -> typing reconciliation or configured acceptance
  -> SuggestionInserter
  -> host AX publication check and next prediction
~~~

The request is immutable after generation begins. Engines do not reach back into live AX state.
Before a partial, final, or insertion applies, the coordinator verifies current work identity, focus,
content signatures, settings continuity, and session state.

## Lifecycle and Ownership

Read these first:

1. [CotabbyApp.swift](Cotabby/App/Core/CotabbyApp.swift)
2. [AppDelegate.swift](Cotabby/App/Core/AppDelegate.swift)
3. [CotabbyAppEnvironment.swift](Cotabby/App/Core/CotabbyAppEnvironment.swift)

| Owner | Responsibility | Lifetime |
| --- | --- | --- |
| CotabbyApp | App menu commands, AppDelegate bridge | Process |
| MenuPanelController | Menu bar icon, menu window, closing rules | Process |
| CotabbyAppEnvironment | Construct the shared object graph and retain graph-internal subscriptions | Process |
| AppDelegate | Start/stop services and retain lifecycle-driven subscriptions | Process |
| Coordinators | Orchestrate one product surface across services | App or window |
| Services | Own one side effect, OS boundary, or mutable subsystem | Injected |
| Views | Render shared state and send narrow user intents | SwiftUI/AppKit surface |

AppDelegate starts the selected runtime, focus polling, input monitoring, updates, suggestion
coordination, inline commands, and onboarding after launch. It stops new work before tearing down
global taps, polling, and native resources at termination. Production service startup is skipped in
the XCTest host.

CotabbyAppEnvironment also owns important subscriptions: focus cadence, global-toggle tap binding,
power-profile application, engine/model selection, and endpoint connection invalidation. AppDelegate
owns permission reactions, engine runtime start/stop, overlays, model-directory refresh, and
process-lifecycle behavior. Both retain subscriptions because both own different relationships.

[SuggestionSettingsModel.swift](Cotabby/Models/Settings/SuggestionSettingsModel.swift) is the
individually published UI-facing source of app behavior. Its
[SuggestionSettingsData.swift](Cotabby/Models/Settings/SuggestionSettingsData.swift) projection groups
the same values by product domain without replacing the existing API. The immutable snapshot used by
the pipeline is derived from those domains. [SuggestionSettingsStore.swift](Cotabby/Support/Settings/SuggestionSettingsStore.swift)
keeps the established flat UserDefaults keys stable; endpoint credentials live in Keychain, one API
key per `OpenAICompatibleProvider`, bound to its server (both change only on Connect).

## Suggestion State Machine

Read the coordinator in this order:

1. [SuggestionCoordinator.swift](Cotabby/App/Coordinators/Suggestion/SuggestionCoordinator.swift)
2. [SuggestionCoordinator+Lifecycle.swift](Cotabby/App/Coordinators/Suggestion/SuggestionCoordinator+Lifecycle.swift)
3. [SuggestionCoordinator+Input.swift](Cotabby/App/Coordinators/Suggestion/SuggestionCoordinator+Input.swift)
4. [SuggestionCoordinator+Prediction.swift](Cotabby/App/Coordinators/Suggestion/SuggestionCoordinator+Prediction.swift)
5. [SuggestionCoordinator+Acceptance.swift](Cotabby/App/Coordinators/Suggestion/SuggestionCoordinator+Acceptance.swift)

The coordinator owns orchestration plus active suggestion and presentation state. It delegates rules
and cohesive mutable sub-state to smaller boundaries:

- [SuggestionAvailabilityEvaluator.swift](Cotabby/Support/Suggestion/Request/SuggestionAvailabilityEvaluator.swift):
  pure permission, settings, focus, and runtime gates.
- [SuggestionRequestFactory.swift](Cotabby/Support/Suggestion/Request/SuggestionRequestFactory.swift): pure bounded
  request construction and the selected backend's developer-debug prompt payload. Nothing is generated
  with the caret inside a token ([CaretTokenPosition.swift](Cotabby/Support/Suggestion/Request/CaretTokenPosition.swift)).
  The word-count preset also bounds the result
  ([SuggestionLengthPolicy.swift](Cotabby/Support/Suggestion/Output/SuggestionLengthPolicy.swift) trims to the
  preset's upper bound at a clause boundary; the decoder's sentence stop waits for its lower bound).
- [SuggestionWorkController.swift](Cotabby/Services/Suggestion/State/SuggestionWorkController.swift):
  debounce/generation tasks and monotonically increasing work IDs.
- [SuggestionInteractionState.swift](Cotabby/Services/Suggestion/State/SuggestionInteractionState.swift):
  active session, materialized context, consumed prefix, and known post-insertion AX lag.
- [SuggestionStreamingState.swift](Cotabby/Support/Suggestion/Streaming/SuggestionStreamingState.swift): latest-wins
  partial coalescing, one scheduled drain, and monotonic rendered-text state.
- [PostExhaustionAcceptanceState.swift](Cotabby/Support/Suggestion/Session/PostExhaustionAcceptanceState.swift):
  pure state for the bounded Tab-ownership window while an exhausted tail regenerates.
- [SuggestionSessionReconciler.swift](Cotabby/Support/Suggestion/Session/SuggestionSessionReconciler.swift): type-through,
  acceptance, and live-host reconciliation.
- [SuggestionTextNormalizer.swift](Cotabby/Support/Suggestion/Output/SuggestionTextNormalizer.swift): backend-independent
  cleanup, echo removal, whitespace policy, trailing-text deduplication, word-boundary reconciliation, and
  unsafe-output rejection. [CompletionContentPolicy.swift](Cotabby/Support/Suggestion/Output/CompletionContentPolicy.swift)
  then drops punctuation-only output, closing punctuation after a typed space, forum/chat scaffolding or
  meta-responses about the prompt, a word sequence looping back to back, and text lifted verbatim from what the
  user just wrote.

A native correction path runs before model generation. NSSpellChecker and bundled SymSpell indexes
can suppress completion while a likely typo is forming, offer a green atomic replacement, or apply
an opt-in automatic fix after Space. Backspace as the next key takes that fix back; Space
behind the restored word then saves it as a kept spelling, which no longer counts as a typo.
A word the checker can still complete ("apprec") is treated as in progress rather than misspelled, so
the continuation finishes it.

Engines can stream cumulative partials. SuggestionStreamingState coalesces token-rate callbacks into
latest-wins UI work, accepts only monotonic extensions, and lets a displayed partial become an active
accept-ready session. The coordinator still owns scheduling and presentation. The final result
remains authoritative and can replace or suppress provisional text.

Normal sessions support exact type-through, word or phrase acceptance, full-tail acceptance, CJK-aware
segmentation, punctuation handling, optional trailing space, and speculative generation after final
acceptance. When rapid Tab presses cross the exhausted-tail regeneration gap,
PostExhaustionAcceptanceState swallows them (so focus stays in the field) without ever replaying one
as an accept of the continuation it predates, and has a generation-keyed backstop that returns Tab
ownership to the host. One press never inserts past the head of the suggestion the overlay actually
painted (`SuggestionOverlayControlling.truncatedDisplayText`). Corrections commit atomically rather
than exposing partial acceptance.

### Unfinished-Word Interaction

- `Support/Suggestion/Request/CaretWordContext.swift` distinguishes a still-typed token from a
  delimiter-committed word. `TypoGate` and the correction replacement planner consume this value;
  pausing alone never makes correction eligible.
- `Support/Suggestion/Output/CompletionSeamGuard.swift` returns the same presentation decision for
  streamed and final output: wait for the first word, reject a malformed join, show a word ending,
  or show a phrase. A recognized completed word keeps its following phrase even from a one-letter
  prefix; unknown names and jargon can still show a conservative word ending.
- `Support/Suggestion/Request/SuggestionRequestFactory.swift` applies the optional
  `suggestWithinWords` preference to new ordinary and speculative requests. The completion settings
  domain persists the choice, while active sessions remain free to follow matching typing.
- `Services/Suggestion/State/SuggestionInteractionState.swift` holds a narrow range of typed
  characters awaiting Accessibility publication. `SuggestionSessionReconciler` tolerates only an
  older matching prefix during this handoff, so a typed space preserves the following words without
  treating unrelated edits as acceptance. Correction sessions never participate in type-through.
- `Models/Suggestion/Session/ActiveSuggestionSession.swift` separates the full prediction from
  the visible acceptance boundary. An uncertain word ending can retain following words without
  offering them early. The `showFollowingWords` completion preference uses the same boundary to
  show one word at a time; even full acceptance inserts only the current visible offer. Matching
  typing consumes the buffered prediction, while streaming may extend it without revising it.
- `Support/Suggestion/Session/SuggestionContinuationPlan.swift` constructs hypothetical completed
  or corrected text and its exact publication target. A virtual separating space asks for the
  next words rather than another ending; it never edits the host field. The coordinator's
  `+Continuation.swift` owns one cancellable lookahead and attaches it to a terminal word ending,
  or holds it behind a correction until the editor publishes that correction. The live context
  buffer remains anchored to observed text throughout this work.
  Additional preaccept lookahead is limited to on-device engines; configured endpoints retain
  already-generated phrases but do not receive the new hypothetical-edit requests.
- `Support/Spelling/WordPrefixIndex.swift` supplies immutable exact-prefix candidates and bounded
  document/glossary vocabulary. `SymSpellCorrector` builds its index on the existing background
  dictionary queue; fallback never uses spelling edit distance or changes typed letters.
- `Support/Suggestion/Streaming/TypingCadence.swift` measures recent inter-letter intervals and
  controls presentation timing independently of generation debounce. `SuggestionStreamingState`
  memoizes exact-word checks and closes the stream when a final result arrives.
- `Support/Suggestion/Streaming/TypingPredictionCandidate.swift` tracks matching typed characters
  against one on-device request and validates their exact Accessibility publication before rebasing
  the remaining text. `SuggestionCoordinator+TypingPrediction.swift` owns that candidate and its
  expiry timer. The default-on `predictAheadWhileTyping` setting controls retention independently
  of streaming display; disabling it cancels retained work through the settings snapshot lifecycle.
- `Support/Suggestion/Session/SuggestionDismissalMemory.swift` remembers explicit dismissal for at
  most 15 seconds in the same field and text context. It is bounded and never persisted.
- `Support/Spelling/AutomaticCorrectionUndo.swift` follows the latest automatic fix through the user's
  keys and the published text. It decides when Backspace puts the original word back, and when the
  field shows that the user wants to keep that word.
  `SuggestionCoordinator+AutomaticCorrectionUndo.swift` feeds it and performs the edit.
  `KeptSpellings` holds the rules of the saved word list; `CurrentWordSpellChecker` applies it to
  every typo judgment. The list is left out of `SuggestionSettingsSnapshot` because a snapshot change
  restarts the pipeline.
- `App/Coordinators/Suggestion/SuggestionCoordinator+WordCompletion.swift` adapts these pure values
  to the existing spell checker, dictionaries, settings, and cancellable presentation work.

Direct tests mirror those folders. `SuggestionCoordinatorWordCompletionTests` replays pauses after
individual letters, malformed streams, fallback acceptance, dismissal/cache behavior, and cancellation
against the actual coordinator with synthetic OS and engine boundaries. The phrase accuracy replay
uses the committed typo gate and final display policy, but deliberately excludes local fallback so
its score remains attributable to the model. Timing replay and coordinator interaction tests cover
presentation and acceptance separately; model-only scores do not represent the complete experience.
`SuggestionCoordinatorContinuityTests` covers buffered acceptance, hidden streaming growth, cached
word restoration, correction publication, and late cancellation. `TypingExperienceEvalTests` drives
the production coordinator with the real local engine and a synthetic editor, recording visible
and buffered text plus actual requests in `build/eval/typing-experience.json`. It does not measure
third-party editor AX behavior or visual placement.

## Focus and Accessibility

Read:

1. [FocusTracker.swift](Cotabby/Services/Focus/FocusTracker.swift)
2. [FocusSnapshotResolver.swift](Cotabby/Services/Focus/Resolution/FocusSnapshotResolver.swift)
3. [FocusModels.swift](Cotabby/Models/Focus/FocusModels.swift)
4. [AXTextGeometryResolver.swift](Cotabby/Services/Focus/Resolution/AXTextGeometryResolver.swift)
5. [AXHelper.swift](Cotabby/Support/Accessibility/AXHelper.swift)

FocusTracker uses timer polling as the authoritative source because AX notifications are inconsistent
across AppKit, browsers, Electron, and custom editors. Activity resets the cadence; idle unchanged
state backs it off. Input and acceptance paths may request an explicit fresh capture, but do not trust
event payloads as complete field state.

[ExternalApplicationMonitor.swift](Cotabby/Services/Focus/ExternalApplicationMonitor.swift) separately
remembers the last frontmost app other than Cotabby, from `NSWorkspace` activation notifications, for
per-app controls in Cotabby's own UI. It never decides where suggestions run.

FocusTracker never reads the lock screen or a macOS password dialog. The lock screen pauses polling
for the session; the dialog
([SystemAuthenticationDialogDetector.swift](Cotabby/Support/Focus/Applications/SystemAuthenticationDialogDetector.swift))
is only blocked while it owns the focus, because the user goes back to work when it closes.

FocusSnapshotResolver finds a usable editable candidate, blocks secure/unsupported surfaces (and
Mail's compose header rows, [MailHeaderFieldDetector.swift](Cotabby/Support/Accessibility/MailHeaderFieldDetector.swift):
Tab is the way from To to Subject to body there, not an accept; and single-line sign-in and
verification fields, [CredentialFieldDetector.swift](Cotabby/Support/Accessibility/CredentialFieldDetector.swift):
a completion there is a guess at the user's identity; and read-only text in Chromium pages,
[ReadOnlyFieldDetector.swift](Cotabby/Support/Accessibility/ReadOnlyFieldDetector.swift)), bounds
text on both sides of the caret, resolves the focused process, and publishes stable domain values.
A field's secure verdict is re-judged from its role pair on every poll (a page can switch one input
to `type=password` in place) and stays set for the rest of the focus session once seen; only the
label probes behind it are cached. Labels count as secret in several languages and for non-password
secrets such as API keys and recovery phrases
([SecureFieldDetector.swift](Cotabby/Support/Accessibility/SecureFieldDetector.swift)).
Chromium/Electron require accessibility priming, cursor hit-test recovery, and out-of-process iframe
handling. All fallbacks are revalidated and yield to a valid system-focused element.

Priming reaches further than the rest. The hit test, the deeper element walk and the Tab exceptions
apply only to the browsers and Electron editors named in
[BrowserAppDetector.swift](Cotabby/Support/Focus/Applications/BrowserAppDetector.swift). Priming also
covers any app whose own bundle shows it is built on Electron
([ElectronBundleDetector.swift](Cotabby/Support/Focus/Applications/ElectronBundleDetector.swift)),
because a tree that was never woken means no suggestions at all, and a name list always trailed the
apps people use. An app found that way gets `AXManualAccessibility` only, never
`AXEnhancedUserInterface`, which makes window managers misplace windows. Known password managers and
wallets, terminals, and apps where Cotabby is off are left asleep, since a woken tree is readable by
every assistive client; one missing from that list is woken like any other app. A successful write does not prove the tree woke, and a VS Code family editor only
learns of it from a second one, so an Electron app gets one more write three seconds after each
activation ([ChromiumPrimingPolicy.swift](Cotabby/Support/Focus/ChromiumPrimingPolicy.swift)); no
detected app is written to on every poll. That second write is also what can make such an editor ask
whether to turn on its screen reader mode, and answering No makes it ignore wake-ups.
`defaults write <bundle> cotabbyElectronDetectionDisabled -bool YES` falls back to the named list.

AXTextGeometryResolver tries direct range bounds, browser text-marker bounds, a nearby measured
character, child static-text runs, and field-frame estimation. Geometry is labeled exact, derived,
estimated, or layoutEstimated; presentation uses that quality rather than pretending every rectangle
is equally trustworthy.

Chromium rounds every text box outwards, so a caret read from one edge is up to a point off. When
every display is 2x, the resolver asks for the second edge, only of elements that advertise
`ChromeAXNodeId`, and
[ChromiumCaretRounding.swift](Cotabby/Support/Presentation/Geometry/ChromiumCaretRounding.swift)
takes the x between the two. It changes nothing but x, by under a point, and declines at wraps, beside
text of another size or direction, and whenever a box is missing.

AX is synchronous cross-process IPC on MainActor. Deep walks are gated, cached, bounded, and
throttled. Calendar has a narrow capture guard because enumerating its transient editor can dismiss
the editor. Async consumers carry focus/content signatures instead of relying on AX element identity
alone.

## Global Input and Insertion

[InputMonitor.swift](Cotabby/Services/Input/InputMonitor.swift) owns three event-tap responsibilities:

- A steady listen-only observer for typing, deletion, navigation, and pointer activity.
- A conditional consuming tap while a suggestion or inline-command capture needs interception.
- A separate consuming tap for the configured global-toggle shortcut.

macOS does not promise which tap gets a key first. On macOS 26 the consuming tap does, so the emoji
picker and macros settle each key through `InlineCaptureKeyHandoff` instead of relying on an order.

The conditional tap consumes a matching key only after the owning coordinator succeeds. Stale taps,
missing overlays, rejected sessions, and revoked permission fail open so the host receives the key.
Word/phrase and full-tail acceptance have independent configurable key/modifier bindings.

[InputSuppressionController.swift](Cotabby/Services/Input/InputSuppressionController.swift) marks and
counts Cotabby-generated events so insertion does not re-enter the typing pipeline.

[SuggestionInserter.swift](Cotabby/Services/Suggestion/SuggestionInserter.swift) normally posts short
Unicode key events without touching the clipboard. Active IME composition uses a clipboard paste
commit. A default-off policy can also paste long or multiline chunks. Paste tries the target app's
Accessibility Paste menu item before synthetic Command-V and restores every pasteboard representation,
in order, unless newer user clipboard activity wins. The completion it pastes carries the transient and
concealed markers so clipboard managers skip it.

Replacement sessions delete their validated literal run before inserting correction, emoji, or macro
text. Posting events is not treated as proof of success; the later AX snapshot is reconciled.

## Engines and Prompting

[SuggestionEngineRouter.swift](Cotabby/Services/Runtime/SuggestionEngineRouter.swift) selects one of:

- [FoundationModelSuggestionEngine.swift](Cotabby/Services/Runtime/AppleIntelligence/FoundationModelSuggestionEngine.swift)
  for Apple Intelligence. It uses the framework's instructions channel, streams cumulative partials,
  and keeps a one-use compatible prewarmed session. Unsupported language/locale can fall back to llama.
- [LlamaSuggestionEngine.swift](Cotabby/Services/Runtime/Llama/LlamaSuggestionEngine.swift) for an in-process
  GGUF base model through CotabbyInference. [LlamaRuntimeManager.swift](Cotabby/Services/Runtime/Llama/LlamaRuntimeManager.swift)
  publishes state; [LlamaRuntimeCore.swift](Cotabby/Services/Runtime/Llama/LlamaRuntimeCore.swift) owns native
  pointers, tokenization, KV-cache reuse, prefill, sampling, abort, and shutdown.
- [OpenAICompatibleSuggestionEngine.swift](Cotabby/Services/Runtime/OpenAICompatible/OpenAICompatibleSuggestionEngine.swift)
  for completion/chat APIs and SSE streams. The default is loopback Ollama at
  http://127.0.0.1:11434/v1; LAN and public HTTPS endpoints are supported, while insecure public HTTP
  is rejected. `OpenAICompatibleAPIClient` uses its own ephemeral session (no cookies, cache, or stored
  credentials), follows redirects only on the same server, and bounds every stream's line size, total
  bytes, text, and duration (`OpenAICompatibleTransportPolicy`). Servers disagree about optional
  fields, so each request is written in an `OpenAICompatibleRequestDialect`: `max_tokens` by default,
  `max_completion_tokens` on OpenAI and Azure chat, and when a server refuses a field by name
  (`OpenAICompatibleServerError`) the client retries with it renamed or dropped and remembers what worked.
  `OpenAICompatibleConnectionModel` holds the model catalog and separately the endpoint's health: Connect
  sends a fixed test prompt, every real generation reports its outcome, and after three identical
  refusals (`OpenAICompatibleFailureStreak`) automatic requests pause until the server, key, or model changes.
  Outcomes carry the health generation they were sent under, so a request from before such a change is
  ignored. An empty answer never counts as working. An empty test counts as failing, and so do five
  empty answers with no text between them that the server says ran out of tokens (or, if it gives no
  reason, from a model that has not written any text yet).

LlamaRuntimeCore is a nonisolated lock/condition-protected native boundary, not a Swift actor. Its
autocomplete lock serializes cache/decode state, and its lifecycle condition prevents shutdown from
racing active native work. Heavy work runs away from MainActor. Dropping the prompt cache, which a
focus change does on MainActor, never waits for a running decode:
[PromptCacheLock.swift](Cotabby/Support/Runtime/PromptCacheLock.swift) has that decode drop the cache
as it ends, and any later request starts without it.

The app and CotabbyInference intentionally expose one live autocomplete sequence. The package uses
one llama.cpp sequence slot and a changing external ID to reject stale work after a reset; the Swift
generation loop remains the single owner of the output-token budget.

Autocomplete heals the final prompt token when its printable bytes exactly match the text at the
caret. The native sampler replays those bytes under a vocabulary-prefix constraint, allowing a
longer token to finish an unfinished word without forcing every complete word to continue.
[TokenHealingBuffer.swift](Cotabby/Support/Runtime/TokenHealingBuffer.swift) removes replay bytes and
holds incomplete UTF-8 until it can publish lossless cumulative text. The extra replay allowance is
bounded separately from visible generation. Special tokens and oversized pieces take the ordinary
continuation path; no model weights or tokenizer files are modified.

Some GGUF files tell the tokenizer to omit the start token because their chat template writes it.
Cotabby never renders that template, so
[GGUFStartTokenPolicy.swift](Cotabby/Support/Runtime/GGUFStartTokenPolicy.swift) reads the file's
metadata at load and the runtime adds the token itself, also after an overlong prompt is cut.

Cache reuse is based on actual native restoration, not a permanent model-family blacklist. Ordinary
attention can trim its suffix; recurrent/hybrid or sliding-window memory uses one bounded partial
state checkpoint near the prompt tail, with at most eight tokens replayed. A miss falls back to a
cold prompt. Checkpoints live only in memory, are size-capped, and are cleared with the sequence.
The decoded prompt outlives a selection, a lost field, and a move to another field, because the same
text often comes back and only identical tokens are ever reused. Turning Cotabby off, pausing or
excluding it, a settings or model change, a password, sign-in, search or Mail header field, a field
that cannot be read (it may be one of those), a browser page without a field while any site is turned
off (it may be that site), a macOS password dialog, and a locked or sleeping Mac drop it.
Sampler history is rebuilt from the current prompt so discarded suggestions do not affect the next
request. Native memory may retain a generated tail between requests; the app tracks only the
validated prompt prefix and restores exactly the shared prefix before the next decode. Deferring
restoration avoids replaying the same tail both after generation and again on the next keystroke.
A prompt decode that a newer request cancels keeps the batches it finished, and the next request
continues from there. Typing cancels a request per key, so restarting instead would keep a prompt
that takes longer than one key to decode from ever finishing.
Cancellation targets a request identity as well as the native sequence, preventing a late
cancel from aborting a later request that reused the same sequence.

[BaseCompletionPromptRenderer.swift](Cotabby/Support/Prompting/BaseCompletionPromptRenderer.swift) renders a
base-model text continuation with optional budgeted context and the caret prefix last. It does not
wrap a base GGUF in an instruction conversation. The writer's name enters that preface only when
the caret follows a valediction ([SignOffCue.swift](Cotabby/Support/Prompting/SignOffCue.swift)):
named in every prompt, a base model introduced the writer at openings ("Hi, I'm Jacob"), addressed
them as the recipient, and copied the preface wording into the ghost; at a sign-off the name is the
one token wanted. The first-launch name is the Mac account's full name, never a placeholder. [FoundationModelPromptRenderer.swift](Cotabby/Support/Prompting/FoundationModelPromptRenderer.swift)
keeps Apple's instruction-shaped prompt separate.

The llama context window is 4096 tokens. `SuggestionConfiguration.derivedLlamaPromptTokenBudget`
subtracts the output ceiling and a safety margin from it, so the prompt budget (3982 tokens) can never
silently drift from the KV capacity the model actually has. The prefix caps (14000 characters / 2400
words) are sized to bind at roughly the same point: raising one without the other does nothing,
because whichever is smaller truncates the prefix to its tail and drops the early text that carries
the setup. Both were doubled together after the recall eval showed facts stated more than ~1900
tokens before the caret were invisible to the model.
The request window and section allocator preserve the prefix's spaces, line breaks, and indentation.
Multiline output cleanup also preserves the leading space needed to join a new word at the caret.
Single-line cleanup preserves a removed leading newline as a word separator where the existing
spacing rules require one, before a word, an opening bracket or quote, or a symbol, but never
before attaching punctuation or between recognized spaceless-script characters. Output without a
leading newline keeps its original word boundary.
Bounded right-of-caret text is descriptive reference material before the prefix, not invented
fill-in-the-middle control tokens. This added suffix section is local-only: the endpoint renderer
does not receive it. Optional user-authored notes retain their existing budgets and settings.

Prewarm is opportunistic and goes only to the selected backend. Context reset reaches every backend.
The local runtime is loaded only for the Open Source engine and is released when switching to Apple
or endpoint mode so mapped weights and Metal buffers do not stay resident unnecessarily.

Two measurements happen at presentation time rather than in the focus resolver, because they read
the host's pixels (Screen Recording) and are asynchronous:

- [HostBaselineCalibrator.swift](Cotabby/Services/Presentation/HostBaselineCalibrator.swift) finds
  the painted baseline on the caret's line. A reading is accepted only if the letter bodies it was
  read from are the right size to be a line of this font (`describesPlausibleBodies`: body rows
  within 0.45x-1.35x the font's ascent) and the answer sits within the policy window; otherwise the
  policy baseline, the font's own metric, stands. Measured in a real session, one field's lines read
  12.0 and 15.0 for the same font: both passed the policy window, and the 12.0 lines put the ghost
  three points high. The gate is on the measurement, not a vote across lines: an earlier attempt to
  let one line's reading speak for the whole field adopted a bad first reading and made every line
  wrong instead of one.
- [PixelCaretLocator.swift](Cotabby/Services/Presentation/PixelCaretLocator.swift) places the caret
  inside a paragraph the host exposes only as one union-framed run with no answer to any bounds
  query (Obsidian's CodeMirror), and in a single-line field whose caret Accessibility could only
  estimate (Chrome's address bar answers every bounds query with a zero rect): there the field's
  frame is the line and the caret is where its ink ends, so the ghost goes inline instead of to the
  card. A single-line paragraph run gets the same treatment, read in its own line box widened to
  where its text now ends: its proportional caret landed 3pt off in Obsidian, and the full
  padding read its neighbours' ink as lines of its own. A capture cannot see the run under
  Cotabby's own ghost (the excluded window
  comes back black), so while the ghost is up a re-anchor for text typed since the run's last
  capture carries that caret forward by the typed advance (`extrapolatedMeasurement`), and
  anything else takes the ghost down for the read; re-anchoring to the Accessibility estimate
  instead put the ghost four lines up on every other keystroke.
  [InkCaretAnalyzer.swift](Cotabby/Support/Presentation/Geometry/InkCaretAnalyzer.swift)
  finds the inked lines in a capture of the run's frame; the caret is the end of the last line, the
  pitch is the distance between line tops, and the line box is the frame height less the pitch per
  extra line. Only a caret at the end of its paragraph is measured; a caret inside one keeps the
  card. `OverlayController` holds the first presentation for a paragraph text until the capture
  answers (tens of milliseconds) and reuses it for every later presentation of that text.

## Context, Privacy, and Permissions

[PermissionManager.swift](Cotabby/Services/Permission/PermissionManager.swift) tracks:

- Accessibility: required for focus, text, capability, geometry, and insertion validation, and for
  the global keyboard event taps (observation and acceptance interception). An Accessibility-trusted
  process may create both listen-only and active taps, so Cotabby does not request Input Monitoring.
  macOS 27.3 moved this grant to System & App Protection Override, where the user can limit it to
  chosen apps. `AXIsProcessTrusted()` is still true then, but the taps receive no keys, so
  [AccessibilityTrustReader.swift](Cotabby/Services/Permission/AccessibilityTrustReader.swift) also asks
  about all apps and a partial grant counts as missing.
  [AccessibilitySettingsPane.swift](Cotabby/Models/Permissions/AccessibilitySettingsPane.swift) names the
  pane per macOS release; user-facing text should read the name from there.
- Screen Recording: optional, used only for screenshot-derived context.

Context sources are independently enabled and bounded: recent AX prefix/trailing text, surface
metadata, user rules/extended context, relevant clipboard content, visual OCR, language, and settings.
[PromptContextSanitizer.swift](Cotabby/Support/Context/PromptContextSanitizer.swift) sanitizes optional text,
and prompt renderers apply per-section budgets.

Whether any of that context survives into the completion is measured, not assumed:
`CotabbyTests/Fixtures/llama-recall-cases.json` hides a fact in each context source (same-field text,
screen OCR, clipboard) and requires the completion to reproduce it. It is reported separately from the
continuation suite because averaging the two lets fluent prose hide a total failure to use context.

[ClipboardContextProvider.swift](Cotabby/Services/Context/ClipboardContextProvider.swift) reads a
fresh bounded value at request time rather than recording clipboard history. Relevance and distillation
policies drop unrelated or excessive content. A copy marked concealed, transient, or auto-generated (the
nspasteboard.org markers password managers set) is never read, and secret-shaped spans are redacted before
sanitizing ([ClipboardPrivacyPolicy.swift](Cotabby/Support/Context/ClipboardPrivacyPolicy.swift)).

Visual context is one field-scoped session:

~~~text
VisualContextCoordinator
  -> WindowScreenshotService (local: focused window; endpoint: original field crop)
  -> ScreenTextExtractor (Vision OCR + line confidence)
  -> FocusedFieldScreenRegion (drop the field's own lines; field pixels never miss the OCR cache)
  -> OCRTextHygiene
  -> VisualContextExcerptSelector (local: proximity, deduplication, reading order)
  -> bounded sanitized excerpt
~~~

There is no model summarization step and raw screenshots do not enter prompts. Missing Screen Recording
produces an explicit unavailable state without disabling text-only autocomplete. Debug screenshot/OCR
artifacts exist only under the explicit debug launch mode.

Local engines refresh context three seconds after the previous capture finishes, while generation
continues using the last ready excerpt. VisualContextRefreshPacing stops the refresh once the field has
gone a minute without an edit, resumes it on the next one, and spaces failing captures out. Every refresh rechecks focus, permissions and eligibility;
unchanged pixels reuse OCR and unchanged excerpts do not trigger generation. The focused field's own
pixels and OCR lines do not count, so typing alone keeps the excerpt and the llama prompt head
unchanged, and VisualContextExcerptStability keeps the excerpt in use when a refresh differs only by
OCR jitter. Local selection admits up to 4,000 characters, additionally constrained by estimated-token
budgets and caret-prefix priority.
The endpoint retains its original crop, focus-only lifecycle, 1,500-character excerpt and 500-character
prompt section. Increasing local context does not opt users into broader network transmission.
Local excerpts use confidence/line hygiene without the legacy English token whitelist, preserving
recognized names, ordinary words, dates and amounts instead of silently stripping them.

Secure fields cannot schedule generation, show a suggestion, accept text, or open an inline command,
so their context cannot flow into an engine request. Screenshot/OCR never starts in a secure field,
a sign-in or verification field, a Mail header row, or a search box, and entering one drops the
previous field's excerpt (`SuggestionAvailabilityEvaluator.excludesFieldFromVisualContext`);
VisualContextCoordinator also rejects secure fields itself. FocusSnapshotResolver still creates a
bounded AX context before marking a secure field blocked; that lower-level acquisition remains
separate privacy debt.

Endpoint credentials are stored in Keychain. A remote endpoint receives its bounded, legacy-scope
request; its privacy scope must remain visible in settings and documentation.

The server URL and engine choice are UserDefaults keys, which any same-user process can rewrite, so
they do not decide on their own where text goes. Neither does the provider, which picks the API key.
Pressing Connect records the server's origin (scheme, host, port) and its provider in the same
Keychain service as the API keys. Generation, Ollama warmup, and model discovery read
`SuggestionSettingsModel.openAICompatibleApprovedConfiguration`, which refuses any other origin or
provider before an API key is even read; Settings then asks the user to confirm the server.
Each provider has one saved API key, stored as one value with the origin it was saved for
(`OpenAICompatibleSavedAPIKey`); for any other origin it counts as absent, so two Custom servers never
share a key. Typing in the Server URL field only edits a draft, and the key field follows it: it shows
and sends only the key saved or typed for that server (`OpenAICompatibleAPIKeyDrafts`).
A model or request format picked for a server that is not in use yet waits for Connect too
(`OpenAICompatibleModelDrafts`), so browsing providers never changes what the server in use is asked for.

Upgrades (`OpenAICompatibleOriginApprovalPolicy`):

- No approval record: an existing endpoint user adopts the server already configured, once, with the
  provider its address belongs to.
- A record holding only an origin (written before providers existed): the provider is derived from
  that recorded origin, never from UserDefaults, and the record is rewritten (a failed rewrite is
  retried next launch). If the provider in the defaults disagrees, nothing is sent until the user
  presses Connect.
- The single API key saved before keys were per provider moves to the server it was saved for: the
  approved one, or the configured one when no approval record exists yet. That owner is recorded in
  the Keychain first and kept until the old item is gone, so a retry after a failure cannot file the
  key under a server connected to in between. An owner that cannot be read is never guessed, and one
  that cannot be told leaves the key unused.

Typing history (Settings → Context → Typing History) is the one store of the user's writing that
outlives its field. Both of its switches are off by default. When recording is on,
`TypingHistoryStore` keeps the text of fields where Cotabby is active (the same
`SuggestionAvailabilityEvaluator` rule as suggestions; never secure fields, terminals, password
managers (`TypingHistoryDefaultExclusions`), or excluded apps), one record per piece of writing (a
chat composer that clears after sending yields one record per message), scrubs secret-like tokens,
labelled secrets and one-time codes, SSNs, and card numbers (`TypingHistoryScrubber`), and seals the
archive with AES-GCM under a Keychain key that never syncs (`TypingHistoryVault`). Nothing is
written until something is recorded or imported. Delete All removes the file and the key. A Cotypist
`user_inputs.json` export of up to 50 MB and 250,000 rows can be imported. Only text that was
before the caret is learned from, because the rest of a field is often a quoted thread. History shapes suggestions in two ways:
`TypingHistoryIndex` adds two short passages of similar past writing to the prompt, and
`TypingHistoryPhraseEngine` answers from `TypingHistoryPhrasePredictor` when history confidently
knows how a phrase ends. Both are on-device only: the provider returns nothing
for the endpoint, the request factory drops examples for it, and the router refuses to send any
request that still carries them.

### Conversation Context Freshness

- `Support/Focus/FocusedInputPollingSignature.swift` distinguishes navigation using live URL, title,
  placeholder and field geometry, while ignoring typing and volatile AX wrapper tokens. The focus
  resolver reads these facts before comparing sessions; surface metadata is not frozen in a cache.
- `FocusedInputSessionIdentity` in `Models/Focus/FocusModels.swift` carries that boundary through
  generation, acceptance and speculative work. Prediction memory has a session key separate from
  the geometry/style key so another conversation cannot restore an old suggestion.
- `VisualContextCoordinator` refreshes both backend profiles using their existing capture limits.
  Excerpts expire six seconds after capture starts, even while OCR is pending. Navigation clears
  the published excerpt immediately, and invalidation retires predictions conditioned on it.
- `Support/Context/FocusedFieldScreenRegion.swift` keeps the focused field out of that signal: its
  OCR lines never enter the excerpt and its pixels never miss the OCR cache, so typing is not
  mistaken for a changed screen while a different conversation still is.
  `Support/Context/VisualContextExcerptStability.swift` does the same for OCR jitter on unchanged
  pixels: a near-identical refresh keeps the excerpt in use byte-identical.

## Presentation and Sibling Features

[SuggestionOverlayPresenter.swift](Cotabby/Services/Suggestion/SuggestionOverlayPresenter.swift)
decides presentation actions. [OverlayController.swift](Cotabby/Services/Presentation/OverlayController.swift)
owns a reusable borderless non-activating NSPanel and SwiftUI-hosted content.

Automatic presentation uses inline ghost text for exact/derived caret geometry and a mirror card for
estimated/layout-estimated geometry, mid-line editing, or explicit user preference. The overlay can
match host font/color, render corrections distinctly, respect right-to-left and multiline layout,
show an acceptance hint, and advance a partial tail without waiting for noisy AX geometry.

Inline ghost text is built to occupy the pixels the accepted text will occupy:

- [GhostFontResolver.swift](Cotabby/Support/Presentation/Style/GhostFontResolver.swift) picks the
  host's face and size from the field's reported style, from a measured width sample
  ([HostTextMetricsProbe.swift](Cotabby/Services/Focus/Resolution/HostTextMetricsProbe.swift); a host
  that answers no width query gets one from how far its caret moves as the user types,
  [CaretAdvanceSampler.swift](Cotabby/Support/Focus/CaretAdvanceSampler.swift), because a Chromium
  size is CSS pixels that know nothing of page or Electron zoom: the Claude composer reported 14
  and painted 15.4), or from the host's own pixels
  ([TypefaceMatcher.swift](Cotabby/Support/Presentation/Style/TypefaceMatcher.swift))
  when the host names no face. Every capture is snapped to whole device pixels first: a fractional
  edge makes ScreenCaptureKit resample the image and the blurred glyphs correlate with nothing. The pixel match searches size as well as face (a caret-box size is
  a guess: Obsidian's 16px body arrived as 17 and 20, and a face matched at the wrong size is
  confidently wrong), carries every candidate to its exact size (the correlation drops from 0.95
  to 0.66 a sixth of a point away, and a wrong face at a lucky size outscores the true face at a
  grid point), marks down a candidate whose letter bodies are not the height the host
  painted, prefers the system face on a near tie, and declines on too little ink. The size it
  keeps is then fitted to the host's glyph positions alone, the chosen face rendered once and
  stretched about the caret (`advanceFitted`): shape scoring picked Chrome's 18px Georgia at
  18.054, a ghost two device pixels long by a line's end, while the positions put it at 18. An
  allowlisted Electron host's own bundled faces join the candidates
  ([HostBundledFontRegistry.swift](Cotabby/Services/Presentation/HostBundledFontRegistry.swift)
  checks the host's code signature, as `HostFontRegistry` does, then registers its TrueType/OpenType
  files for this process alone), which is how Claude's composer
  can be drawn in Anthropic Sans rather than a stand-in. The calibrator
  keeps one record per field, replaced only when a later strip's winner beats the recorded face on
  that same strip; scores from different strips are not comparable. A reported size stands when the
  caret box is shorter than its glyphs (VS Code's hidden textarea reports 8.5pt boxes for 14pt text).
- [GhostBaselinePolicy.swift](Cotabby/Support/Presentation/Geometry/GhostBaselinePolicy.swift) places
  the baseline the way TextKit or Blink/WebKit would inside the caret box;
  [HostBaselineCalibrator.swift](Cotabby/Services/Presentation/HostBaselineCalibrator.swift) measures a
  web host's painted baseline from a small screen capture (Screen Recording permitting) to recover
  the sub-point line position Accessibility rounds away.
- [GhostTextLayout.swift](Cotabby/Support/Presentation/Geometry/GhostTextLayout.swift) lays rows out
  from the caret with CTTypesetter inside the band
  [GhostWrapBandPolicy.swift](Cotabby/Support/Presentation/Geometry/GhostWrapBandPolicy.swift) derives
  from the element's real frame, one row per host line at the measured line pitch (the probe scans
  single-character bounds for the nearest other line when a host's line APIs give none, as Chromium's
  do; sibling text runs give it for CodeMirror; the caret box height stands in until a field has a
  second line). A row is never placed over the host's own text: with the host's lines below the
  caret the ghost keeps to the caret row and reveals the rest as it is accepted, and a caret with
  characters after it on its line gets the card under the caret from
  [CompletionRenderModePolicy.swift](Cotabby/Support/Presentation/Policy/CompletionRenderModePolicy.swift)
  (an opaque band in the field's background color was tried and read as the suggestion overwriting
  the user's text). Accepted or typed-through text only advances a consumed offset, so remaining
  glyphs never move. [GhostTextPanelView.swift](Cotabby/Services/Presentation/GhostTextPanelView.swift)
  draws the rows with CoreText on a whole-point panel origin.
- While the host shows uncommitted text of its own (macOS inline predictive text, an IME
  composition; [HostMarkedTextPolicy.swift](Cotabby/Support/Input/HostMarkedTextPolicy.swift)) the
  coordinator holds: no generation, no ghost, session kept. Chromium's address bar completes inline
  and leaves the completion selected; the resolver strips that selection from the text and treats
  the completion as the host's marked text, so the hold covers it too and its ink is never read as
  the caret line's end.
- Editors that expose a whole wrapped paragraph as one text run (CodeMirror in Obsidian) get their
  caret from a layout of that paragraph inside the run's own frame at the sibling runs' pitch
  (`WrappedRunAnchor`, laid out by
  [TextLayoutCaretEstimator.swift](Cotabby/Support/Presentation/Geometry/TextLayoutCaretEstimator.swift)
  in the coordinator's repair step); whitespace-only spacer runs never anchor the caret mapping.

[ActivationIndicatorController.swift](Cotabby/Services/Presentation/ActivationIndicatorController.swift) owns
the optional field/caret indicator. [FocusDebugOverlayController.swift](Cotabby/Services/Presentation/FocusDebugOverlayController.swift)
is developer-only: compiled in for Debug builds and shown by a setting, Developer overlays on the Home page of
Settings.

[InlineCommandCoordinator.swift](Cotabby/App/Coordinators/InlineFeatures/InlineCommandCoordinator.swift) arbitrates
the single input-capture slot between:

- [EmojiPickerController.swift](Cotabby/App/Coordinators/InlineFeatures/EmojiPickerController.swift): colon query,
  lazy catalog/matcher, non-activating picker, recency/frequency ranking, and literal-run replacement.
- [MacroController.swift](Cotabby/App/Coordinators/InlineFeatures/MacroController.swift): slash query and deterministic
  date, random, unit, currency, and arithmetic evaluation through MacroEngine.

Both use pure trigger state machines, stay pinned to one supported focus sequence, and cancel on
focus change or incompatible input. They do not call a language model.

[SettingsCoordinator.swift](Cotabby/App/Coordinators/SettingsCoordinator.swift) and
[WelcomeCoordinator.swift](Cotabby/App/Coordinators/WelcomeCoordinator.swift) own app-lifetime AppKit
windows hosting SwiftUI content. Settings and onboarding observe the shared graph. Hiding the menu bar
icon retains a recovery path to Settings. Cotabby launches as an agent app (`LSUIElement`), and
`SettingsCoordinator` switches the process to `.regular` while Settings is open (Dock tile and
Command-Tab entry, per `SettingsActivationPolicy`) and back to `.accessory` when it closes.
While `.regular`, the app menu's standard "Settings…" (⌘,) item comes from a `CommandGroup` in
`CotabbyApp` that calls the same `showSettings()`; the SwiftUI `Settings` scene is empty and only satisfies
SwiftUI, which requires a scene. Opening Cotabby again while it runs (Spotlight, Finder, Dock click) shows
Settings, or whatever part of setup is still open; `MenuBarRecoveryPolicy.reopenAction` decides.

## Concurrency and Reliability Rules

- Revalidate after every await that can outlive focus, content, settings, or work identity.
- Treat cancellation as expected lifecycle, not automatically as a backend failure.
- Keep AX and AppKit access MainActor-isolated, but bound synchronous AX work aggressively.
- Use actors or explicit serialization for mutable non-UI state; do not move native pointers across
  an ownership boundary casually.
- Never use only AX element identity as a stale-result guard.
- Keep overlay text and active-session remaining text equal before acceptance.
- Preserve the narrow known-insertion sentinel; general stale AX tolerance hides real divergence.
- Stop new generation and input work before releasing runtime state at termination.

## Safe Change Order

When behavior changes, prefer:

1. Pure policy and helpers in Support.
2. Domain values, state, settings, and contracts in Models.
3. Side-effectful boundaries in Services.
4. Orchestration in App.
5. Presentation in UI.

This is a dependency direction, not a demand to touch every layer. A pure rule should not be added to
SuggestionCoordinator just because that is where its symptom becomes visible.

## Debugging and Validation

Development schemes launch with -cotabby-debug. That enables local privacy-sensitive diagnostics in
addition to unified logging, all in one owner-only directory (`~/Library/Logs/Cotabby Dev/` for the
dev identity) that CotabbyDebugArtifacts owns:

- ~/Library/Logs/Cotabby/cotabby.jsonl: structured event stream.
- ~/Library/Logs/Cotabby/llm-io.jsonl: full prompt/completion records.
- ~/Library/Logs/Cotabby/ax-dump.txt: most recent Chrome focus AX tree, secure values redacted.
- ~/Library/Logs/Cotabby/screenshots/: retained visual-context capture/OCR pairs.

The flag works in release builds too, for user bug reports. Nothing in the interface shows that it is
on. Typing history's Delete All removes these artifacts.

Every prediction carries a request_id through coordinator, router, engine, and LLM-I/O records. Start
with category focus for field/geometry failures, suggestion for state/acceptance failures, runtime for
model failures, and app for permissions/lifecycle.

[project.yml](project.yml) is the Xcode project source of truth. XcodeGen produces the committed
[Cotabby.xcodeproj](Cotabby.xcodeproj); CI regenerates it and fails when the checked-in project differs.
Debug and Release build the same Cotabby app identity, preference domain, icon, and model storage.
The Debug configuration exposes that overlay setting (off by default); AppDelegate forwards that live preference to the presentation controller and polling
diagnostics. The `-cotabby-debug` launch argument controls local diagnostic logging independently.
Keep the signing identity consistent across builds to preserve macOS permission grants.
Swift default actor isolation is MainActor.

Use the narrowest relevant tests first, then broaden. The standard build boundary is:

~~~bash
xcodebuild -project Cotabby.xcodeproj -scheme Cotabby -destination 'platform=macOS' build \
  -derivedDataPath build/DerivedData

xcodebuild -project Cotabby.xcodeproj -scheme Cotabby -destination 'platform=macOS' build-for-testing \
  -derivedDataPath build/DerivedData
~~~

CI independently checks project generation, compilation, tests, and SwiftLint. Pure state machines,
policies, prompt utilities, normalization, and layout logic should receive focused unit coverage.

## Problem-to-File Map

| Symptom or change | Start here |
| --- | --- |
| App startup, duplicate service, shutdown | CotabbyAppEnvironment, AppDelegate |
| Field not detected or wrong app policy | FocusTracker, FocusSnapshotResolver |
| Ghost at wrong location | AXTextGeometryResolver, CompletionRenderModePolicy, OverlayController |
| Suggestion never starts | SuggestionAvailabilityEvaluator, SuggestionCoordinator+Prediction |
| Old suggestion appears | SuggestionWorkController, focus/content signatures |
| Wrong prompt or leaked optional context | SuggestionRequestFactory, prompt renderer, sanitizer |
| Backend selection or memory issue | SuggestionEngineRouter, AppDelegate, LlamaRuntimeManager |
| Native decode/cache/shutdown issue | LlamaRuntimeCore, CotabbyInference boundary |
| Partial/final output mismatch | streaming policy, SuggestionTextNormalizer, seam guards |
| Rapid Tab leaks to the host after exhausting a tail | PostExhaustionAcceptanceState, acceptance coordinator |
| Acceptance key passes through or is stolen | InputMonitor, acceptance validation |
| Wrong or repeated inserted text | SuggestionInserter, InputSuppressionController, reconciler |
| Clipboard context is irrelevant | ClipboardRelevanceFilter, ClipboardContentDistiller |
| Screenshot context is stale/noisy | VisualContextCoordinator, OCRTextHygiene |
| Emoji or macro conflicts with suggestions | InlineCommandCoordinator, feature trigger machine |
| Permission loop or lost grant | PermissionManager, PermissionGuidanceController, app identity |
| Settings/onboarding window issue | SettingsCoordinator, WelcomeCoordinator |
| Settings persistence or domain mismatch | SuggestionSettingsModel, SuggestionSettingsData, SuggestionSettingsStore |

When a change crosses several rows, keep ownership at these boundaries rather than teaching one
coordinator to perform every step itself.
