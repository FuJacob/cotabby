import Combine
import Foundation
import Logging

/// Owns the user's typing history: its preferences, the encrypted archive, recording new typing, and
/// the search structures that turn history into prompt examples and phrase shortcuts.
///
/// Ownership: built once by `CotabbyAppEnvironment` and kept for the app's lifetime. The suggestion
/// coordinator and the phrase engine read it through `SuggestionHistoryProviding`; the Context
/// settings pane observes it directly (`@ObservedObject`) for its toggles, counts, Import, and
/// Delete All. Its preferences live here rather than in `SuggestionSettingsModel` because they only
/// matter to this subsystem, and keeping them together keeps Delete All and the recording gate in
/// one place.
///
/// Concurrency: everything mutable is `@MainActor`. Expensive work runs on detached tasks against
/// value copies: decrypting and encrypting the archive (`TypingHistoryVault`) and building the index
/// and phrase table. A full build reads every record, so it runs only at launch, after an import, and
/// once more than `maximumPatchedRecords` records changed since the last one, one at a time
/// (`TypingHistoryRebuildSchedule`). Leaving a field instead patches the last full build with the
/// records changed since, which costs milliseconds. Each build and patch carries a generation
/// number so one started before Delete All (or before a newer full build) is discarded.
@MainActor
final class TypingHistoryStore: ObservableObject, SuggestionHistoryProviding {
    enum Status: Equatable {
        case loading
        case ready
        /// The archive exists but could not be opened. Recording and import stay off so the
        /// unreadable file is never overwritten with a smaller one.
        case unavailable(String)
    }

    @Published private(set) var preferences: TypingHistoryPreferences
    @Published private(set) var recordCount = 0
    @Published private(set) var status: Status = .loading
    /// Where the Cotypist import stands. One value, so "importing" and "here is the last result"
    /// cannot both be showing.
    nonisolated enum ImportState: Equatable {
        case idle
        case importing
        /// The last import ended, with the line Settings shows for it (a count, or why it failed).
        case finished(String)
    }

    /// The one line of feedback Settings shows under the entry count.
    nonisolated struct Notice: Equatable {
        let text: String
        let isError: Bool
    }

    @Published private(set) var importState: ImportState = .idle
    /// Why the last Delete All failed, until a later one succeeds. While it is set the history is
    /// still stored, so Settings keeps showing it and keeps Delete All available for a retry.
    /// Independent of `importState`: a failed deletion can sit beside an earlier import result,
    /// and Delete All can run while a file is still being read.
    @Published private(set) var deletionError: String?

    /// The most important thing to tell the user right now. Problems outrank progress: a deletion
    /// that did not happen, then an archive that cannot be read, then the import.
    var notice: Notice? {
        if let deletionError {
            return Notice(text: deletionError, isError: true)
        }
        if case let .unavailable(message) = status {
            return Notice(text: message, isError: true)
        }
        switch importState {
        case .idle:
            return nil
        case .importing:
            return Notice(text: "Importing…", isError: false)
        case .finished(let message):
            return Notice(text: message, isError: false)
        }
    }

    /// Import needs a readable archive and never overlaps another import.
    var canImport: Bool {
        status == .ready && importState != .importing
    }

    /// Delete All also clears an archive that can no longer be opened (its entries can't be
    /// counted, so the count reads zero) and stays available after a failed deletion so it can be
    /// retried. Never during an import, which would add entries back.
    var canDeleteAll: Bool {
        guard importState != .importing else { return false }
        if case .unavailable = status { return true }
        return recordCount > 0 || deletionError != nil
    }

    /// Oldest records are dropped past this many. Retrieval and the phrase table stay small enough
    /// to rebuild in a second or two, and very old writing says little about how the user writes now.
    nonisolated static let maximumRecords = 20_000
    /// `maximumRecords`, unless a test passes a small capacity to reach it with a few records.
    private let recordCapacity: Int
    private let vault: TypingHistoryVault
    /// Every write and delete goes through this so a deletion can never be undone by a save that
    /// was already running (see `TypingHistoryWriter`).
    private let writer: TypingHistoryWriter
    /// Bumped by Delete All. Work that started before a deletion (a load, an import, a save)
    /// compares its captured value and discards its result instead of restoring deleted history.
    private var persistenceGeneration = 0
    /// Numbers each captured save so an older snapshot can never overwrite a newer one.
    private var saveSequence = 0
    /// Counts changes to `records`; `savedChangeCount` is the latest count a finished write has put
    /// on disk. While they match, saves are skipped, so a user who never records or imports never
    /// gets an archive file or a Keychain key, and quitting after Delete All does not recreate them.
    /// A background write still in progress does not count as saved: the termination flush writes
    /// again rather than trust a write the process may exit before.
    private var changeCount = 0
    private var savedChangeCount = 0
    private let userDefaults: UserDefaults
    /// Removes the debug artifacts that can hold typed text (`CotabbyDebugArtifacts`) as part of
    /// Delete All. Injected so tests never touch the developer's real logs; the default does nothing.
    private let deletesDebugArtifacts: () -> Void
    /// How long after the first unsaved change a background save runs; injectable so tests need not
    /// wait. Every save rewrites the whole archive (tens of megabytes when full), so it is not
    /// moved by later changes: steady typing saves at most once per delay instead of once per pause.
    /// The termination `flush()` writes whatever is left, so only a crash or a forced kill can lose
    /// changes, at most this delay's worth.
    private let saveDelayNanoseconds: UInt64
    private var records: [TypingHistoryRecord] = []
    /// Built together from one snapshot of `records` and replaced together, so examples and phrase
    /// shortcuts never describe two different versions of the history. Nil until the first build
    /// finishes and after Delete All. Either `base` itself or `base` patched with later changes.
    private var search: SearchStructures?
    /// The latest full build, and the version of each record it was built from: a patch takes
    /// those versions back out before adding the current ones.
    private var base: (search: SearchStructures, records: [UUID: TypingHistoryRecord])?
    /// Records added, edited, or removed since `base` was built: what the next patch covers.
    private var changedSinceBase: Set<UUID> = []
    /// Changes since the full build in flight took its snapshot; they become `changedSinceBase`
    /// when it lands. Nil while no full build runs.
    private var changedSinceRebuildStarted: Set<UUID>?
    /// Whether a record changed since the latest build or patch read the records, so search still
    /// answers from an older version of it. A background save commits the field being typed in
    /// without refreshing search, so leaving that field has to, even though nothing changes then.
    private var hasChangesNotInSearch = false
    /// The record left out of the latest build or patch because it was being typed in; once focus
    /// leaves it, it is patched back in even if it did not change.
    private var recordLeftOutOfSearch: UUID?
    /// Bumped whenever `search` is replaced or dropped, so a background patch that started earlier
    /// (from an older base, or from records since removed) is discarded instead of published.
    private var searchVersion = 0
    /// One patch at a time; a request meanwhile runs one more when it ends.
    private var isPatching = false
    private var isPatchOwed = false
    /// Past this many changed records a full build replaces the patch. A patch re-reads every
    /// changed record on each field switch, so it must stay small; at the measured rate (about 15
    /// new records an hour of steady writing) this is a full build every several hours.
    static let maximumPatchedRecords = 128
    private var rebuildGeneration = 0
    /// When to rebuild: never two at once, a burst of field switches folded into one.
    private var rebuildSchedule: TypingHistoryRebuildSchedule
    /// The one pending wake-up for a debounced rebuild, replaced whenever the deadline moves.
    private var rebuildWakeTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    /// True from scheduling a background save until its delay ends (or it is cancelled). Changes in
    /// that window ride along with it, because it snapshots the records only when it wakes.
    private var isSaveScheduled = false
    private var activeRecording: ActiveRecording?
    /// Recently finished fields worth keeping, by field key. When the user returns to one (or
    /// Accessibility briefly reported it unsupported or empty) and it still holds that text,
    /// recording resumes into the same record instead of starting a duplicate of the same text.
    private var recentRecordings: [String: ActiveRecording] = [:]
    private static let maximumRecentRecordings = 64
    /// Ranked example candidates for the current query block (see `historyExamples`).
    private var exampleCache: (key: String, candidates: [TypingHistoryIndex.Candidate])?
    /// The examples most recently handed to a prompt, per field, so a new ranking that still rates
    /// them highly keeps the prompt (and its KV cache) unchanged. Cleared with `exampleCache`.
    private var shownExamples: (fieldKey: UInt64, examples: [String])?

    nonisolated private struct SearchStructures: Sendable {
        let index: TypingHistoryIndex
        let phrases: TypingHistoryPhrasePredictor

        /// This build with `adding` (current versions) in and `removing` (the versions it was built
        /// from) out. Shares the build's tables; only the changed records are read.
        func patched(adding: [TypingHistoryRecord], removing: [TypingHistoryRecord]) -> SearchStructures {
            SearchStructures(
                index: index.patched(adding: adding, removing: Set(removing.map(\.id)).union(adding.map(\.id))),
                phrases: phrases.patched(adding: adding, removing: removing)
            )
        }
    }

    /// The field being typed in right now. Its raw text is kept here and only scrubbed and copied
    /// into `records` when saving or when focus moves on, so recording costs a string comparison
    /// per keystroke rather than a regex pass over the whole field.
    private struct ActiveRecording {
        let fieldKey: String
        let recordID: UUID
        let bundleIdentifier: String
        let domain: String?
        let createdAt: Date
        var rawText: String
        /// Characters before the caret in `rawText` at the latest capture.
        var rawTypedLength: Int
        /// The window title at the latest capture: for a long document seen through the capture
        /// window, a changed title is what tells another document from a caret jump.
        var windowTitle: String?
    }

    private enum DefaultsKey {
        static let isUsingHistory = "cotabbyTypingHistoryEnabled"
        static let isRecording = "cotabbyTypingHistoryRecordingEnabled"
        static let excludedBundleIdentifiers = "cotabbyTypingHistoryExcludedApps"
    }

    init(
        vault: TypingHistoryVault = .standard(),
        userDefaults: UserDefaults = .standard,
        loadsArchive: Bool = true,
        saveDelayNanoseconds: UInt64 = 30_000_000_000,
        rebuildDebounce: Duration = .milliseconds(2_500),
        recordCapacity: Int = TypingHistoryStore.maximumRecords,
        deletesDebugArtifacts: @escaping () -> Void = {}
    ) {
        self.vault = vault
        self.writer = TypingHistoryWriter(vault: vault)
        self.userDefaults = userDefaults
        self.deletesDebugArtifacts = deletesDebugArtifacts
        self.saveDelayNanoseconds = saveDelayNanoseconds
        self.recordCapacity = recordCapacity
        // The cap keeps steady field switching from postponing new history indefinitely.
        rebuildSchedule = TypingHistoryRebuildSchedule(debounce: rebuildDebounce, maximumDelay: .seconds(20))
        preferences = TypingHistoryPreferences(
            isUsingHistory: userDefaults.object(forKey: DefaultsKey.isUsingHistory) as? Bool
                ?? TypingHistoryPreferences.defaults.isUsingHistory,
            isRecording: userDefaults.object(forKey: DefaultsKey.isRecording) as? Bool
                ?? TypingHistoryPreferences.defaults.isRecording,
            excludedBundleIdentifiers: userDefaults.stringArray(forKey: DefaultsKey.excludedBundleIdentifiers) ?? []
        )
        if loadsArchive {
            Task { await loadArchive() }
        } else {
            status = .ready
        }
    }

    // MARK: - Preferences

    func setUsingHistory(_ enabled: Bool) {
        guard preferences.isUsingHistory != enabled else { return }
        preferences.isUsingHistory = enabled
        userDefaults.set(enabled, forKey: DefaultsKey.isUsingHistory)
        invalidateExamples()
    }

    func setRecording(_ enabled: Bool) {
        guard preferences.isRecording != enabled else { return }
        preferences.isRecording = enabled
        userDefaults.set(enabled, forKey: DefaultsKey.isRecording)
        if !enabled { finishActiveRecording() }
    }

    func setExcluded(_ bundleIdentifier: String, excluded: Bool) {
        var identifiers = preferences.excludedBundleIdentifiers.filter { $0 != bundleIdentifier }
        if excluded { identifiers.append(bundleIdentifier) }
        identifiers.sort()
        guard identifiers != preferences.excludedBundleIdentifiers else { return }
        preferences.excludedBundleIdentifiers = identifiers
        userDefaults.set(identifiers, forKey: DefaultsKey.excludedBundleIdentifiers)
        guard excluded else { return }
        recentRecordings = recentRecordings.filter { $0.value.bundleIdentifier != bundleIdentifier }
        guard let active = activeRecording, active.bundleIdentifier == bundleIdentifier else { return }
        // Excluding an app mid-field discards that field's text instead of keeping it, including
        // any part a background save already copied into `records`.
        activeRecording = nil
        if let index = records.firstIndex(where: { $0.id == active.recordID }) {
            records.remove(at: index)
            recordCount = records.count
            changeCount += 1
            markChanged(active.recordID)
            scheduleSave()
        }
        // Outside the check above: an import into a full history may have trimmed the record from
        // `records` already, while search still answers from the build that held it.
        removeFromSearchNow()
    }

    // MARK: - Loading, saving, rebuilding

    func loadArchive() async {
        let vault = vault
        let generation = persistenceGeneration
        do {
            let loaded = try await Task.detached(priority: .utility) { try vault.load() }.value
            // Delete All ran while the archive was decrypting: the loaded records are gone now.
            guard generation == persistenceGeneration else { return }
            records = loaded
            recordCount = loaded.count
            savedChangeCount = changeCount
            status = .ready
            // Nothing is searchable until this first build, so it does not wait.
            requestRebuild(.immediate)
        } catch {
            status = .unavailable("Typing history couldn't be opened, so it's paused to avoid overwriting it.")
            CotabbyLogger.app.error("Typing history archive could not be loaded: \(error)")
        }
    }

    /// Writes immediately, on the calling (main) thread. Used at termination, when there is no time
    /// left for a debounced background save. Writes nothing when nothing changed.
    func flush() {
        guard status == .ready else { return }
        cancelScheduledSave()
        materializeActiveRecording()
        guard let save = captureSave() else { return }
        do {
            try writer.save(save.records, generation: save.generation, sequence: save.sequence)
            savedChangeCount = max(savedChangeCount, save.changeCount)
        } catch {
            CotabbyLogger.app.error("Typing history could not be saved: \(error)")
        }
    }

    private func scheduleSave() {
        guard status == .ready, !isSaveScheduled else { return }
        isSaveScheduled = true
        let delay = saveDelayNanoseconds
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            // Cancelled by `flush()` or Delete All, which clear `isSaveScheduled` themselves; doing
            // it here too could clear the flag of a save scheduled after the cancellation.
            guard let self, !Task.isCancelled else { return }
            self.isSaveScheduled = false
            self.materializeActiveRecording()
            guard let save = self.captureSave() else { return }
            let writer = self.writer
            do {
                try await Task.detached(priority: .utility) {
                    try writer.save(save.records, generation: save.generation, sequence: save.sequence)
                }.value
                // Only now are these changes on disk; until here a quit flushes them again.
                self.savedChangeCount = max(self.savedChangeCount, save.changeCount)
            } catch {
                CotabbyLogger.app.error("Typing history could not be saved: \(error)")
            }
        }
    }

    /// Stops a background save that has not started writing yet.
    private func cancelScheduledSave() {
        saveTask?.cancel()
        isSaveScheduled = false
    }

    /// A copy of the records for the writer, numbered and tagged with the deletion generation it
    /// was taken in (see `TypingHistoryWriter`), and the change count it covers.
    nonisolated private struct PendingSave: Sendable {
        let records: [TypingHistoryRecord]
        let generation: Int
        let sequence: Int
        let changeCount: Int
    }

    /// Snapshots the records for the writer, or returns nil when a finished write already holds
    /// them. A failed write leaves them unsaved, so the next save (or the termination flush) tries
    /// again.
    private func captureSave() -> PendingSave? {
        guard changeCount > savedChangeCount else { return nil }
        saveSequence += 1
        return PendingSave(
            records: records, generation: persistenceGeneration, sequence: saveSequence, changeCount: changeCount
        )
    }

    /// Asks for the index and phrase table to be rebuilt; `rebuildSchedule` decides when.
    private func requestRebuild(_ urgency: TypingHistoryRebuildSchedule.Urgency) {
        apply(rebuildSchedule.request(urgency, now: .now))
    }

    private func apply(_ decision: TypingHistoryRebuildSchedule.Decision) {
        switch decision {
        case .none:
            break
        case .wake(let instant):
            rebuildWakeTask?.cancel()
            // `Task { }` here inherits the main actor, so the schedule is only touched there.
            rebuildWakeTask = Task { [weak self] in
                try? await Task.sleep(until: instant, clock: .continuous)
                guard let self, !Task.isCancelled else { return }
                self.apply(self.rebuildSchedule.wake(now: .now))
            }
        case .startRebuild(let coalescedRequests):
            rebuildWakeTask?.cancel()
            rebuildWakeTask = nil
            startRebuild(coalescedRequests: coalescedRequests)
        }
    }

    /// Rebuilds the index and phrase table off the main actor from a copy of the records as they
    /// are now. The field being typed in is left out so the user's unfinished draft never becomes
    /// its own example. When the build ends the schedule hears of it, and starts the one follow-up
    /// that requests made meanwhile are owed; what changed while it ran is then patched on top.
    private func startRebuild(coalescedRequests: Int) {
        rebuildGeneration += 1
        let generation = rebuildGeneration
        let activeID = activeRecording?.recordID
        let snapshot = records.filter { $0.id != activeID }
        hasChangesNotInSearch = false
        // The field left out has to come back in by a patch once focus leaves it.
        changedSinceRebuildStarted = activeID.map { [$0] } ?? []
        recordLeftOutOfSearch = activeID
        Task { [weak self] in
            let (built, baseRecords, indexDuration, phrasesDuration) = await Task.detached(priority: .utility) {
                let clock = ContinuousClock()
                let indexStart = clock.now
                let index = TypingHistoryIndex(records: snapshot)
                let phrasesStart = clock.now
                let phrases = TypingHistoryPhrasePredictor(records: snapshot)
                let phrasesEnd = clock.now
                // Duplicate IDs should not exist; if they ever do, keep one rather than trap.
                let baseRecords = Dictionary(snapshot.map { ($0.id, $0) }, uniquingKeysWith: { _, later in later })
                return (
                    SearchStructures(index: index, phrases: phrases), baseRecords,
                    phrasesStart - indexStart, phrasesEnd - phrasesStart
                )
            }.value
            guard let self else { return }
            // Delete All, or a removal that had to leave search at once, ran while this was
            // building: its snapshot holds records that are gone.
            let isCurrent = generation == self.rebuildGeneration
            if isCurrent {
                self.base = (built, baseRecords)
                self.changedSinceBase = self.changedSinceRebuildStarted ?? []
                self.changedSinceRebuildStarted = nil
                self.publish(built)
            }
            CotabbyLogger.app.debug("Typing history search rebuilt", metadata: [
                "stage": .string("history-rebuild"),
                "records": .stringConvertible(snapshot.count),
                "index_ms": .stringConvertible(Self.milliseconds(indexDuration)),
                "phrases_ms": .stringConvertible(Self.milliseconds(phrasesDuration)),
                "coalesced_requests": .stringConvertible(coalescedRequests),
                "discarded": .stringConvertible(!isCurrent)
            ])
            self.apply(self.rebuildSchedule.rebuildFinished(now: .now))
            if isCurrent, !self.changedSinceBase.isEmpty {
                self.refreshSearch(.debounced)
            }
        }
    }

    private func publish(_ structures: SearchStructures?) {
        search = structures
        searchVersion += 1
        invalidateExamples()
    }

    /// Takes a record that was just removed out of search before returning, for text the user
    /// asked to forget (an app excluded mid-field, a field they emptied).
    ///
    /// Search is switched off rather than patched here, because a patch can re-read hundreds of
    /// records and this runs on the main actor. It comes back without the record as soon as the
    /// background patch lands, or a full build when too much changed to patch.
    private func removeFromSearchNow() {
        // Also discards a patch in flight, which may have read the record.
        publish(nil)
        if changedSinceRebuildStarted != nil {
            // The full build in flight took its snapshot while the record was still there, so it is
            // discarded, as Delete All does, and run again.
            rebuildGeneration += 1
            changedSinceRebuildStarted = nil
            requestRebuild(.immediate)
        }
        refreshSearch(.immediate)
    }

    /// What a patch of the last full build needs: the records changed since in their current
    /// versions (the field being typed in left out, as in a full build) and in the versions the
    /// build read. Nil before the first full build.
    private func patchInputs() -> PatchInputs? {
        guard let base else { return nil }
        hasChangesNotInSearch = false
        let activeID = activeRecording?.recordID
        recordLeftOutOfSearch = activeID
        var changed = changedSinceBase
        if let activeID { changed.insert(activeID) }
        let adding = records.filter { changed.contains($0.id) && $0.id != activeID }
        let removing = changed.compactMap { base.records[$0] }
        return PatchInputs(base: base.search, adding: adding, removing: removing)
    }

    nonisolated private struct PatchInputs: Sendable {
        let base: SearchStructures
        let adding: [TypingHistoryRecord]
        let removing: [TypingHistoryRecord]

        func patched() -> SearchStructures {
            base.patched(adding: adding, removing: removing)
        }
    }

    /// Notes that a record was added, edited, or removed, for the next patch.
    private func markChanged(_ recordID: UUID) {
        changedSinceBase.insert(recordID)
        changedSinceRebuildStarted?.insert(recordID)
        hasChangesNotInSearch = true
    }

    /// Makes the latest changes searchable: a patch over the last full build when that is small,
    /// otherwise a full build (`urgency` says how soon).
    private func refreshSearch(_ urgency: TypingHistoryRebuildSchedule.Urgency) {
        // A full build in flight lands with a patch of whatever changed while it ran.
        guard changedSinceRebuildStarted == nil else { return }
        guard base != nil, changedSinceBase.count <= Self.maximumPatchedRecords else {
            requestRebuild(urgency)
            return
        }
        guard !isPatching else {
            isPatchOwed = true
            return
        }
        startPatch()
    }

    /// Layers every record changed since the last full build over it, off the main actor. The
    /// field being typed in is left out, as in a full build. Replaces any earlier patch.
    private func startPatch() {
        guard let inputs = patchInputs() else { return }
        isPatching = true
        let version = searchVersion
        Task { [weak self] in
            let (patched, duration) = await Task.detached(priority: .utility) {
                let clock = ContinuousClock()
                let start = clock.now
                let patched = inputs.patched()
                return (patched, clock.now - start)
            }.value
            guard let self else { return }
            self.isPatching = false
            // Delete All, a newer full build, or a removal patched in at once replaced the search
            // this patch was made from.
            let isCurrent = version == self.searchVersion
            if isCurrent {
                self.publish(patched)
            }
            CotabbyLogger.app.debug("Typing history search patched", metadata: [
                "stage": .string("history-patch"),
                "added": .stringConvertible(inputs.adding.count),
                "removed": .stringConvertible(inputs.removing.count),
                "patch_ms": .stringConvertible(Self.milliseconds(duration)),
                "discarded": .stringConvertible(!isCurrent)
            ])
            if self.isPatchOwed {
                self.isPatchOwed = false
                self.refreshSearch(.debounced)
            }
        }
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds) * 1_000 + Int(duration.components.attoseconds / 1_000_000_000_000_000)
    }

    // MARK: - Recording

    /// Called for every focus snapshot. Cheap unless the field's text changed.
    ///
    /// `isAllowed` carries Cotabby's own availability rule (on, not paused, app or site not
    /// disabled; see `CotabbyAppEnvironment`), so history is only ever recorded where Cotabby itself
    /// is active. It is a closure because it builds a settings snapshot, and this runs on every
    /// focus change: it is only evaluated once recording is on and the field's text changed. Secure
    /// fields never reach here as supported, and are checked again below. Password managers are
    /// never recorded either (`TypingHistoryDefaultExclusions`), on top of the user's own list.
    func observe(_ snapshot: FocusSnapshot, isAllowed: () -> Bool) {
        guard status == .ready, preferences.isRecording,
              case .supported = snapshot.capability,
              let input = snapshot.context, !input.isSecure,
              !Self.isTerminal(input),
              !TypingHistoryDefaultExclusions.isExcluded(bundleIdentifier: input.bundleIdentifier),
              !preferences.excludedBundleIdentifiers.contains(input.bundleIdentifier)
        else {
            finishActiveRecording()
            return
        }

        // The focus sequence is left out on purpose: leaving a field and coming back starts a new
        // focus session, but it is the same document and should stay one record.
        let fieldKey = "\(input.bundleIdentifier)|\(input.processIdentifier)|\(input.elementIdentifier)"
        let text = input.precedingText + input.trailingText
        // Unchanged text in the same field is the common case on a 50 ms poll; answer it before
        // building the settings snapshot `isAllowed` needs.
        if activeRecording?.fieldKey == fieldKey, activeRecording?.rawText == text { return }
        guard isAllowed() else {
            finishActiveRecording()
            return
        }

        let typedLength = input.precedingText.count
        if let active = activeRecording, active.fieldKey == fieldKey, !holdsNewDocument(active, input: input, text: text) {
            activeRecording?.rawText = text
            activeRecording?.rawTypedLength = typedLength
            activeRecording?.windowTitle = input.windowTitle
            scheduleSave()
            return
        }
        // Another field, or this field now holds different writing (a sent chat message was
        // cleared, or another conversation's draft is showing): keep what was there as its own
        // record and start recording the new text.
        finishActiveRecording()
        activeRecording = resumedRecording(fieldKey: fieldKey, input: input, text: text)
            ?? ActiveRecording(
                fieldKey: fieldKey,
                recordID: UUID(),
                bundleIdentifier: input.bundleIdentifier,
                domain: SurfaceContextComposer.siteHost(from: input.focusedURLString),
                createdAt: Date(),
                rawText: text,
                rawTypedLength: typedLength,
                windowTitle: input.windowTitle
            )
    }

    /// Whether the active field's new `text` is different writing from what is being recorded.
    ///
    /// A field is reused for many pieces of writing: chat apps clear the composer when a message is
    /// sent, and some reuse one composer for every conversation. Updating the same record across
    /// those would overwrite each message with the next. Typing, deleting, or editing one spot
    /// leaves most of the text in place between two observations; sending or switching replaces it.
    ///
    /// A long document is different: focus capture cuts the text before the caret to its window
    /// (`FocusedInputSnapshot.textWindowUTF16`), whose start moves as the user types, and a
    /// caret jump shows another part of the same document, so comparing the two ends says nothing.
    /// There, only a new window title together with nothing of the old window left in the new one
    /// marks another document (a different note or file shown in the same view).
    private func holdsNewDocument(_ active: ActiveRecording, input: FocusedInputSnapshot, text: String) -> Bool {
        if TypingHistoryRecord.isWorthKeeping(active.rawText) {
            guard input.precedingTextMayBeTruncated else { return !Self.keepsMostOf(active.rawText, in: text) }
            return active.windowTitle != input.windowTitle && !Self.sharesContent(active.rawText, with: text)
        }
        // Nothing worth keeping is being recorded, for example just after a message was sent. If
        // the field shows the writing it held a moment ago again (Accessibility briefly reported it
        // empty), go back to that record rather than copying it into a new one.
        guard let recent = recentRecordings[active.fieldKey], recent.recordID != active.recordID else { return false }
        return text.hasPrefix(recent.rawText)
    }

    /// Terminals are never recorded: their text is shell commands and output, where secrets are
    /// common and nothing is the user's prose. That includes terminal screen fields (HerdrM,
    /// Ghostty), where Cotabby suggests but the field holds the whole screen, output included.
    private static func isTerminal(_ input: FocusedInputSnapshot) -> Bool {
        input.isIntegratedTerminal
            || AppSurfaceClassifier.classify(bundleIdentifier: input.bundleIdentifier) == .terminal
            || TerminalAppDetector.isTerminalScreenField(bundleIdentifier: input.bundleIdentifier)
    }

    /// Continues the record of a recently finished field when the user comes back to it, but only
    /// while the field still holds everything that record has. Accessibility element identifiers
    /// can be reused by a different field (a new compose window, an empty composer), and resuming
    /// into the wrong record would overwrite writing the user already did. Anything else starts a
    /// new record: at worst a near-copy of an edited document, never a lost one.
    private func resumedRecording(fieldKey: String, input: FocusedInputSnapshot, text: String) -> ActiveRecording? {
        guard var recent = recentRecordings[fieldKey], text.hasPrefix(recent.rawText) else { return nil }
        recent.rawText = text
        recent.rawTypedLength = input.precedingText.count
        recent.windowTitle = input.windowTitle
        return recent
    }

    /// Commits the active field to `records` and makes it searchable. Called when focus moves to
    /// another field, the field starts holding different writing, recording stops, or the app is no
    /// longer eligible.
    private func finishActiveRecording() {
        guard let finished = activeRecording else { return }
        let changed = materializeActiveRecording()
        // Only writing worth keeping can be resumed; remembering an emptied field would replace the
        // entry for the text it held before.
        if TypingHistoryRecord.isWorthKeeping(finished.rawText) {
            recentRecordings[finished.fieldKey] = finished
            if recentRecordings.count > Self.maximumRecentRecordings, let oldest = recentRecordings.values
                .min(by: { $0.createdAt < $1.createdAt }) {
                recentRecordings[oldest.fieldKey] = nil
            }
        }
        activeRecording = nil
        if changed { scheduleSave() }
        // Also when nothing changed just now: a background save may have committed this field's
        // edits already, or the latest build or patch left it out because it was being typed in.
        if hasChangesNotInSearch || recordLeftOutOfSearch == finished.recordID {
            // Usually a patch of the few records changed since the last full build; a full build,
            // when one is due, is debounced so a burst of field switches pays for one.
            refreshSearch(.debounced)
        }
    }

    /// Whether `new` keeps at least half of `old` in place: their common start plus common end.
    /// One edit between two observations (typing, deleting, a paste, fixing a word) keeps most of
    /// a text; a cleared field or a different text keeps little. Compares UTF-8 bytes because it
    /// runs on every change of a field that can hold thousands of characters.
    static func keepsMostOf(_ old: String, in new: String) -> Bool {
        let oldCount = old.utf8.count
        let newCount = new.utf8.count
        var prefix = 0
        var oldBytes = old.utf8.makeIterator()
        var newBytes = new.utf8.makeIterator()
        while let oldByte = oldBytes.next(), let newByte = newBytes.next(), oldByte == newByte {
            prefix += 1
        }
        var suffix = 0
        let suffixLimit = min(oldCount, newCount) - prefix
        var oldReversed = old.utf8.reversed().makeIterator()
        var newReversed = new.utf8.reversed().makeIterator()
        while suffix < suffixLimit, let oldByte = oldReversed.next(), let newByte = newReversed.next(), oldByte == newByte {
            suffix += 1
        }
        return (prefix + suffix) * 2 >= oldCount
    }

    /// Whether `new` still contains a piece from inside `old`. Typing in a long document moves the
    /// capture window's front by a small part of its size at a time
    /// (`FocusedInputSnapshot.textWindowStepUTF16`), so pieces from the middle of the old window are
    /// still in the new one; another document contains none of them. Only asked for long text, and
    /// only when the window title changed.
    static func sharesContent(_ old: String, with new: String) -> Bool {
        let probeLength = 48
        let oldLength = old.count
        guard oldLength > probeLength * 2 else { return new.contains(old) }
        for quarter in 1...3 {
            let start = old.index(old.startIndex, offsetBy: (oldLength - probeLength) * quarter / 4)
            if new.contains(old[start..<old.index(start, offsetBy: probeLength)]) { return true }
        }
        return false
    }

    /// Copies the active field's scrubbed text into `records`. Returns whether anything changed.
    @discardableResult
    private func materializeActiveRecording() -> Bool {
        guard let active = activeRecording else { return false }
        let split = active.rawText.index(active.rawText.startIndex, offsetBy: min(active.rawTypedLength, active.rawText.count))
        let (text, typedLength) = TypingHistoryScrubber.scrub(
            before: String(active.rawText[..<split]), after: String(active.rawText[split...])
        )
        let existingIndex = records.firstIndex { $0.id == active.recordID }
        guard TypingHistoryRecord.isWorthKeeping(text) else {
            // The user deleted the field's text down to nothing worth keeping.
            if let existingIndex {
                records.remove(at: existingIndex)
                recordCount = records.count
                changeCount += 1
                markChanged(active.recordID)
                removeFromSearchNow()
                return true
            }
            return false
        }
        if let existingIndex {
            guard records[existingIndex].text != text || records[existingIndex].typedLength != typedLength else {
                return false
            }
            records[existingIndex].text = text
            records[existingIndex].typedLength = typedLength
            records[existingIndex].updatedAt = Date()
        } else {
            records.append(TypingHistoryRecord(
                id: active.recordID, bundleIdentifier: active.bundleIdentifier, domain: active.domain,
                createdAt: active.createdAt, updatedAt: Date(), text: text, source: .recorded,
                typedLength: typedLength
            ))
            trimToCapacity()
        }
        recordCount = records.count
        changeCount += 1
        markChanged(active.recordID)
        return true
    }

    private func trimToCapacity() {
        guard records.count > recordCapacity else { return }
        records.sort { $0.updatedAt < $1.updatedAt }
        let excess = records.count - recordCapacity
        for record in records.prefix(excess) {
            markChanged(record.id)
        }
        records.removeFirst(excess)
    }

    /// Both example caches describe the index and preferences they were ranked under, so they
    /// are always dropped together when either changes.
    private func invalidateExamples() {
        exampleCache = nil
        shownExamples = nil
    }

    // MARK: - Import and deletion

    /// Imports a Cotypist `user_inputs.json` export. Entries whose text is already in history are
    /// skipped, so importing the same file twice adds nothing. An oversized file or export is
    /// refused before it is read or processed (`CotypistExportImporter.readExport`).
    func importCotypistExport(from url: URL) async {
        guard canImport else { return }
        importState = .importing
        let generation = persistenceGeneration
        do {
            let imported = try await Task.detached(priority: .userInitiated) {
                try CotypistExportImporter.records(fromExport: CotypistExportImporter.readExport(at: url))
            }.value
            // Delete All ran while the file was being read; adding the import now would partly undo it.
            guard generation == persistenceGeneration else {
                importState = .finished("Import cancelled because typing history was deleted.")
                return
            }
            let knownTexts = Set(records.map(\.text))
            let fresh = imported.filter { !knownTexts.contains($0.text) }
            importState = .finished(
                "Imported \(fresh.count) entries"
                    + (imported.count > fresh.count ? " (\(imported.count - fresh.count) were already in your history)." : ".")
            )
            guard !fresh.isEmpty else { return }
            records.append(contentsOf: fresh)
            trimToCapacity()
            recordCount = records.count
            changeCount += 1
            scheduleSave()
            requestRebuild(.immediate)
        } catch {
            importState = .finished(
                (error as? LocalizedError)?.errorDescription ?? "Import failed: \(error.localizedDescription)"
            )
        }
    }

    /// Removes every record, the encrypted file, and its Keychain key. Also the way out of an
    /// archive that can no longer be opened: deleting it lets recording start over.
    ///
    /// The debug logs and captures go first and regardless of how the archive deletion ends: they
    /// are copies of the same typing, and a Keychain failure is no reason to keep them.
    func deleteAll() {
        deletesDebugArtifacts()
        cancelScheduledSave()
        persistenceGeneration += 1
        do {
            // Waits for any save already writing, then deletes; saves captured earlier are dropped.
            try writer.destroy(generation: persistenceGeneration)
        } catch {
            // The archive or its key is still on disk. Keep showing what is stored and say why, so
            // Settings never reports a deletion that did not happen and the user can try again.
            // A save captured before this attempt was dropped as stale, and the file may already be
            // gone, so the kept records count as unsaved until written again.
            changeCount += 1
            deletionError = "Typing history couldn't be deleted: \(error.localizedDescription)"
            CotabbyLogger.app.error("Typing history could not be deleted: \(error)")
            return
        }
        activeRecording = nil
        recentRecordings = [:]
        records = []
        recordCount = 0
        savedChangeCount = changeCount
        search = nil
        base = nil
        searchVersion += 1
        changedSinceBase = []
        changedSinceRebuildStarted = nil
        hasChangesNotInSearch = false
        recordLeftOutOfSearch = nil
        isPatchOwed = false
        invalidateExamples()
        // Discards a rebuild in flight and forgets waiting requests; there is nothing to rebuild.
        rebuildGeneration += 1
        rebuildSchedule.cancelPending()
        rebuildWakeTask?.cancel()
        rebuildWakeTask = nil
        // An import still reading its file stays in progress; it notices the deletion itself and
        // reports that it was cancelled.
        if case .finished = importState {
            importState = .idle
        }
        deletionError = nil
        status = .ready
    }

    // MARK: - SuggestionHistoryProviding

    func historyExamples(for context: FocusedInputContext, engine: SuggestionEngineKind) -> [String] {
        guard preferences.isUsingHistory, engine != .openAICompatible, let index = search?.index else { return [] }
        let stableText = TypingHistoryQuery.stableText(from: context.precedingText)
        // The window title (an email subject, a document name) is the most stable topical signal a
        // field has, so it joins the query even before the first full block of words is typed.
        let queryText = [stableText, context.windowTitle ?? ""].joined(separator: " ")
        let cacheKey = "\(context.focusedInputIdentityKey)|\(queryText)"
        let candidates: [TypingHistoryIndex.Candidate]
        if let exampleCache, exampleCache.key == cacheKey {
            candidates = exampleCache.candidates
        } else {
            candidates = index.candidates(for: TypingHistoryQuery(
                text: queryText,
                bundleIdentifier: context.bundleIdentifier,
                domain: SurfaceContextComposer.siteHost(from: context.focusedURLString),
                currentFieldText: context.precedingText
            ))
            exampleCache = (cacheKey, candidates)
        }
        // The ranking holds for a whole block of words, but the field keeps growing inside the
        // block, so the check against echoing the user's own draft runs on the live text each time.
        let fresh = TypingHistoryIndex.examples(from: candidates, currentFieldText: context.precedingText)
        // Keep the examples already in the prompt while the new ranking still rates them among its
        // best few. Each change of the examples re-decodes that prompt section and everything after
        // it (~100 ms on a 4B-class model), and a block boundary often only reshuffles near-equal
        // matches; a passage that dropped out of the top candidates, or now echoes the draft, is
        // still replaced at once.
        let fieldKey = context.focusedInputIdentityKey
        var examples = fresh
        if let shown = shownExamples, shown.fieldKey == fieldKey, !shown.examples.isEmpty {
            let stillRanked = TypingHistoryIndex.examples(
                from: candidates, currentFieldText: context.precedingText, limit: Self.stickyExampleRankLimit
            )
            examples = Self.stableExamples(shown: shown.examples, ranked: stillRanked, fresh: fresh)
        }
        shownExamples = (fieldKey, examples)
        return examples
    }

    /// How far down the new ranking an example already in the prompt may fall and still be kept.
    private static let stickyExampleRankLimit = 6

    /// Keeps every shown example that is still ranked, in its position, and fills only the slots of
    /// examples that dropped out with the best fresh ones. The prompt then diverges at the first
    /// replaced example instead of at the start of the section, so less of it is re-decoded.
    static func stableExamples(shown: [String], ranked: [String], fresh: [String]) -> [String] {
        var replacements = fresh.filter { !shown.contains($0) }
        var result: [String] = []
        for example in shown {
            if ranked.contains(example) {
                result.append(example)
            } else if !replacements.isEmpty {
                result.append(replacements.removeFirst())
            }
        }
        while result.count < fresh.count, !replacements.isEmpty {
            result.append(replacements.removeFirst())
        }
        return result
    }

    func phraseContinuation(for request: SuggestionRequest, engine: SuggestionEngineKind) -> String? {
        guard preferences.isUsingHistory, engine != .openAICompatible, let phrases = search?.phrases else { return nil }
        // Text after the caret on the same line would be pushed along by an inserted phrase; leave
        // those mid-line positions to the model, which sees the trailing text.
        let restOfLine = request.context.trailingText.prefix { !$0.isNewline }
        guard restOfLine.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return phrases.continuation(
            after: request.context.precedingText,
            limits: TypingHistoryPhrasePredictor.Limits(
                maxWords: request.wordRange?.highWords ?? 8,
                allowsNewlines: request.isMultiLineEnabled
            )
        )
    }
}
