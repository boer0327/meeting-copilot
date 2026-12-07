import AppKit
import Foundation
import Observation

/// One live meeting: captures audio, transcribes it on-device, translates each finished phrase with Claude,
/// and keeps the copilot panel up to date.
@MainActor
@Observable
public final class MeetingSession {
    // Transcript
    public private(set) var segments: [Segment] = []
    private(set) var volatileThem = ""
    private(set) var volatileMe = ""
    /// Best-effort live translation of the in-progress "Them" utterance (see `checkInterimTranslation`).
    private(set) var interimThemTranslation = ""

    // State
    public private(set) var isRunning = false
    private(set) var isStarting = false
    private(set) var status = "Ready"
    var errorMessage: String?
    private(set) var themLevel: Float = 0
    private(set) var meLevel: Float = 0

    // Copilot
    private(set) var assistantText = ""
    /// The latest copilot output split by its fixed layout, so the UI can show live suggestions
    /// separately from the cumulative notes.
    private(set) var assistantSections: (live: String, suggestedReply: String, notes: String) = ("", "", "")
    private(set) var assistantBusy = false
    private(set) var assistantUpdated: Date?
    /// Private Q&A during the meeting, oldest first; the last item is the one in flight, if any.
    private(set) var qaHistory: [QAExchange] = []
    /// Post-meeting summary with action items, generated on demand in the reader language.
    private(set) var postMeetingSummary = ""
    private(set) var summaryBusy = false
    /// Convenience mirrors of the latest exchange, for simple bindings and tests.
    var question: String { qaHistory.last?.question ?? "" }
    var answer: String { qaHistory.last?.answer ?? "" }
    private(set) var answerBusy = false
    private(set) var distillBusy = false

    let settings: AppSettings
    let context: ContextStore

    @ObservationIgnored private var tap: SystemAudioTap?
    @ObservationIgnored private var mic: MicrophoneSource?
    @ObservationIgnored private var themTranscriber: LiveTranscriber?
    @ObservationIgnored private var meTranscriber: LiveTranscriber?
    @ObservationIgnored private let themMeter = LevelMeter()
    @ObservationIgnored private let meMeter = LevelMeter()
    @ObservationIgnored private var consumeTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var meterLoop: Task<Void, Never>?
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Translation throttling: at most `maxConcurrentTranslations` requests in flight; the rest queue up.
    @ObservationIgnored private var activeTranslationIDs: Set<UUID> = []
    @ObservationIgnored private var queuedTranslationIDs: [UUID] = []
    /// Per-segment task generation, so a superseded (cancelled) task doesn't release a reused slot.
    @ObservationIgnored private var translationGeneration: [UUID: Int] = [:]
    nonisolated static let maxConcurrentTranslations = 3
    @ObservationIgnored private var assistantTask: Task<Void, Never>?
    @ObservationIgnored private var askTask: Task<Void, Never>?
    @ObservationIgnored private var distillTask: Task<Void, Never>?
    @ObservationIgnored private var summaryTask: Task<Void, Never>?
    @ObservationIgnored private var summaryDraft = ""
    /// Interim translation state: the volatile text the last interim run translated, and when.
    @ObservationIgnored private var interimTask: Task<Void, Never>?
    @ObservationIgnored private var interimGeneration = 0
    @ObservationIgnored private var lastInterimSource = ""
    @ObservationIgnored private var lastInterimRun = Date.distantPast
    @ObservationIgnored private var sessionDirty = false
    @ObservationIgnored private var spokenLocale = Locale(identifier: "en-US")
    @ObservationIgnored private var mySpokenLocale = Locale(identifier: "en-US")

    /// The transcript as append-only content blocks, so each copilot request reuses the cached prefix.
    @ObservationIgnored private(set) var transcriptBlocks: [String] = []
    /// Long-meeting rollup: once the blocks pass `rollupThreshold`, the older ones are folded
    /// into `rollingSummary` by the assistant model; the recent blocks stay verbatim.
    @ObservationIgnored private(set) var rollingSummary = ""
    @ObservationIgnored private var rollupDraft = ""
    @ObservationIgnored private var rollupTask: Task<Void, Never>?
    @ObservationIgnored var rollupThreshold = 50
    @ObservationIgnored var rollupKeepRecent = 20
    @ObservationIgnored private var committedSegments = 0
    @ObservationIgnored private var assistantDirty = false
    @ObservationIgnored private var lastAssistantRun = Date.distantPast
    /// When "Them" last finished a phrase — drives the turn-based copilot refresh.
    @ObservationIgnored private var lastThemFinish = Date.distantPast
    /// Silence after Them's phrase that counts as "the turn ended" (internal so tests can shorten it).
    @ObservationIgnored var assistantTurnPause: TimeInterval = 1.8
    @ObservationIgnored private var assistantDraft = ""
    @ObservationIgnored private var distillDraft = ""

    @ObservationIgnored private let makeClient: @MainActor () -> any LLMClient
    @ObservationIgnored private let store: SessionStore
    /// When a previous meeting was restored from disk at launch; nil in a fresh session.
    private(set) var restoredAt: Date?
    @ObservationIgnored var simulateTapActive = false

    public convenience init(settings: AppSettings) {
        self.init(settings: settings, context: nil, clientFactory: nil)
    }

    init(
        settings: AppSettings,
        context: ContextStore? = nil,
        clientFactory: (@MainActor () -> any LLMClient)? = nil,
        storeURL: URL? = nil
    ) {
        self.settings = settings
        self.context = context ?? ContextStore()
        self.makeClient = clientFactory ?? { settings.client }
        self.store = SessionStore(fileURL: storeURL)
        // Bring back the last meeting so it can be exported or summarized after a restart.
        if let snapshot = store.load(), !snapshot.segments.isEmpty {
            restore(from: snapshot)
        }
    }

    /// Restores a saved meeting into this (stopped) session.
    private func restore(from snapshot: SessionSnapshot) {
        segments = snapshot.segments.map { saved in
            var segment = Segment(
                speaker: Speaker(rawValue: saved.speaker) ?? .them,
                text: saved.text, time: saved.time)
            segment.translation = saved.translation
            if !saved.translation.isEmpty { segment.translationState = .done }
            return segment
        }
        qaHistory = snapshot.qaHistory.map {
            QAExchange(question: $0.question, answer: $0.answer, time: $0.time)
        }
        assistantText = snapshot.assistantText
        assistantSections = Prompts.parseAssistantLayout(snapshot.assistantText)
        rollingSummary = snapshot.rollingSummary
        postMeetingSummary = snapshot.postMeetingSummary ?? ""
        // Preserve any rolling summary across restore; otherwise re-commit restored segments lazily.
        if !snapshot.rollingSummary.isEmpty, segments.count > rollupKeepRecent {
            let tailStart = segments.count - rollupKeepRecent
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"
            let tailLines = segments[tailStart...].map { "[\(formatter.string(from: $0.time))] \($0.speaker.label): \($0.text)" }
            transcriptBlocks = ["Summary of the earlier meeting:\n" + snapshot.rollingSummary, tailLines.joined(separator: "\n")]
            committedSegments = segments.count
        } else {
            transcriptBlocks = []
            committedSegments = 0
        }
        restoredAt = snapshot.savedAt
    }

    // MARK: Start / stop

    func start() async {
        guard !isRunning, !isStarting else { return }
        // A restored meeting is history, not part of the new one: start from a clean slate.
        if restoredAt != nil { resetTranscriptState() }
        isStarting = true
        errorMessage = nil
        defer { isStarting = false }

        if let problem = settings.setupProblem {
            errorMessage = problem + " Transcription still works without it."
        }
        do {
            status = "Preparing on-device speech model…"
            spokenLocale = try await LiveTranscriber.ensureModel(
                for: Locale(identifier: settings.spokenLocaleID)
            ) { fraction in
                Task { @MainActor [weak self] in
                    self?.status = "Downloading speech model… \(Int(fraction * 100))%"
                }
            }

            // Them: the call's audio.
            let them = try await LiveTranscriber.start(locale: spokenLocale)
            themTranscriber = them
            consume(them.events, from: .them)
            let tap = SystemAudioTap(app: settings.meetingApp)
            let themMeter = themMeter
            try tap.start { buffer in
                themMeter.measure(buffer)
                them.append(buffer)
            }
            self.tap = tap

            // Me: the microphone. The user may speak a different language than the meeting.
            if settings.micEnabled {
                if await MicrophoneSource.requestAccess() {
                    var myLocale = spokenLocale
                    let myLocaleID = settings.effectiveMySpokenLocaleID
                    if myLocaleID != settings.spokenLocaleID {
                        status = "Preparing on-device speech model for your language…"
                        myLocale = try await LiveTranscriber.ensureModel(
                            for: Locale(identifier: myLocaleID)
                        ) { fraction in
                            Task { @MainActor [weak self] in
                                self?.status = "Downloading speech model… \(Int(fraction * 100))%"
                            }
                        }
                    }
                    mySpokenLocale = myLocale
                    let me = try await LiveTranscriber.start(locale: myLocale)
                    meTranscriber = me
                    consume(me.events, from: .me)
                    let mic = MicrophoneSource()
                    let meMeter = meMeter
                    try mic.start { buffer in
                        meMeter.measure(buffer)
                        me.append(buffer)
                    }
                    self.mic = mic
                } else {
                    errorMessage = "Microphone access is off, so only the other side is transcribed. "
                        + "Allow it in System Settings › Privacy & Security › Microphone."
                }
            }

            isRunning = true
            let source = settings.meetingApp?.name ?? "all system audio"
            if mic != nil, mySpokenLocale != spokenLocale {
                status = "Listening to \(source) · \(spokenLocale.displayName) · you speak \(mySpokenLocale.displayName)"
            } else {
                status = "Listening to \(source) · \(spokenLocale.displayName)"
            }
            startLoops()
        } catch {
            errorMessage = error.localizedDescription
            await stopCapture()
            status = "Ready"
        }
    }

    func stop() async {
        guard isRunning else { return }
        status = "Finishing…"
        await stopCapture(finalUpdate: true)
        status = "Stopped"
    }

    private func stopCapture(finalUpdate: Bool = false) async {
        tap?.stop()
        mic?.stop()
        tap = nil
        mic = nil
        // Flush the last phrases still being recognized.
        await themTranscriber?.finish()
        await meTranscriber?.finish()
        themTranscriber = nil
        meTranscriber = nil
        // Wait briefly for consume tasks to process the final events, then cancel the meter loop.
        let pendingConsume = consumeTasks
        await withTimeout(seconds: 2) {
            for task in pendingConsume { await task.value }
        }
        pendingConsume.forEach { $0.cancel() }
        consumeTasks = []
        meterLoop?.cancel()
        meterLoop = nil
        resetInterimTranslation()
        volatileThem = ""
        volatileMe = ""
        themLevel = 0
        meLevel = 0
        isRunning = false
        persistSession()
        // Let in-flight translations finish; trigger a final copilot update if anything is pending.
        if finalUpdate && assistantDirty && settings.assistantAuto {
            refreshAssistant()
        }
    }

    public func clear() {
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        activeTranslationIDs = []
        queuedTranslationIDs = []
        assistantTask?.cancel(); assistantTask = nil
        askTask?.cancel(); askTask = nil
        rollupTask?.cancel(); rollupTask = nil
        summaryTask?.cancel(); summaryTask = nil
        consumeTasks.forEach { $0.cancel() }
        consumeTasks = []
        meterLoop?.cancel(); meterLoop = nil
        resetInterimTranslation()
        assistantBusy = false
        answerBusy = false
        summaryBusy = false
        resetTranscriptState()
        // Clearing also forgets the saved copy, so a restart can't bring it back.
        store.delete()
    }

    /// Wipes transcript, copilot, Q&A and summary state (kept when a meeting merely stops).
    private func resetTranscriptState() {
        segments = []
        transcriptBlocks = []
        rollingSummary = ""
        rollupDraft = ""
        committedSegments = 0
        assistantText = ""
        assistantSections = ("", "", "")
        assistantUpdated = nil
        qaHistory = []
        postMeetingSummary = ""
        summaryDraft = ""
        assistantDirty = false
        lastThemFinish = Date.distantPast
        restoredAt = nil
        sessionDirty = false
    }

    /// Saves the current transcript to the local store. Called when a meeting stops and
    /// periodically while one runs, so a crash still leaves a recoverable meeting.
    func persistSession() {
        guard settings.persistSession, !segments.isEmpty else { return }
        let snapshot = SessionSnapshot(
            savedAt: Date(),
            segments: segments.map {
                SavedSegment(speaker: $0.speaker.rawValue, text: $0.text, time: $0.time, translation: $0.translation)
            },
            qaHistory: qaHistory.map { SavedQuestion(question: $0.question, answer: $0.answer, time: $0.time) },
            assistantText: assistantText,
            rollingSummary: rollingSummary,
            postMeetingSummary: postMeetingSummary.isEmpty ? nil : postMeetingSummary)
        store.save(snapshot)
        sessionDirty = false
    }

    // MARK: Transcription

    private func consume(_ events: AsyncStream<LiveTranscriber.Event>, from speaker: Speaker) {
        consumeTasks.append(Task { @MainActor [weak self] in
            for await event in events {
                self?.handleTranscriptEvent(event, from: speaker)
            }
        })
    }

    func handleTranscriptEvent(_ event: LiveTranscriber.Event, from speaker: Speaker) {
        switch event {
        case .volatile(let text):
            if speaker == .them {
                volatileThem = text
                if text.isEmpty { resetInterimTranslation() }
            } else {
                volatileMe = text
            }
        case .final(let text):
            if speaker == .them { resetInterimTranslation() }
            finished(text, from: speaker)
        case .error(let message):
            errorMessage = message
        }
    }

    /// Cancels any in-flight interim translation and clears its state (a finished phrase takes over).
    private func resetInterimTranslation() {
        interimTask?.cancel()
        interimTask = nil
        interimGeneration += 1
        interimThemTranslation = ""
        lastInterimSource = ""
    }

    private func finished(_ text: String, from speaker: Speaker) {
        // Without headphones the mic hears the call too: drop "Me" phrases that repeat what "Them" just said.
        if speaker == .me, isEcho(text) { return }
        var segment = Segment(speaker: speaker, text: text, time: Date())
        let shouldTranslate = settings.translateEnabled
            && (settings.translateScope == .both || speaker == .them)
        if shouldTranslate { segment.translationState = .pending }
        segments.append(segment)
        assistantDirty = true
        sessionDirty = true
        if speaker == .them { lastThemFinish = Date() }
        if shouldTranslate { translate(segment.id) }
    }

    private func isEcho(_ text: String) -> Bool {
        guard tap != nil || simulateTapActive else { return false }
        let mine = Self.words(text)
        guard !mine.isEmpty else { return true }
        let cutoff = Date().addingTimeInterval(-20)
        let recentThem = segments.reversed().prefix(while: { $0.time > cutoff })
            .filter { $0.speaker == .them }.map(\.text) + [volatileThem]
        let theirs = Set(recentThem.flatMap(Self.words))
        let overlap = Double(mine.filter(theirs.contains).count) / Double(mine.count)
        return overlap >= 0.6
    }

    private static func words(_ text: String) -> [String] {
        // Splits on spaces and punctuation; CJK text without spaces falls back to characters.
        let lowered = text.lowercased()
        let tokens = lowered.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if tokens.count <= 1, lowered.count > 4 { return lowered.filter { $0.isLetter }.map { String($0) } }
        return tokens
    }

    // MARK: Translation

    /// Queues a translation, throttled to `maxConcurrentTranslations` in flight so rapid
    /// back-and-forth speech can't exhaust the provider's rate limit.
    private func translate(_ id: UUID) {
        guard segments.contains(where: { $0.id == id }) else { return }
        guard !activeTranslationIDs.contains(id), !queuedTranslationIDs.contains(id) else { return }
        if activeTranslationIDs.count < Self.maxConcurrentTranslations {
            startTranslation(id)
        } else {
            queuedTranslationIDs.append(id)
        }
    }

    /// Releases a translation slot and starts the next queued translation, if any.
    private func translationFinished(_ id: UUID) {
        activeTranslationIDs.remove(id)
        guard !queuedTranslationIDs.isEmpty else { return }
        let next = queuedTranslationIDs.removeFirst()
        startTranslation(next)
    }

    private func startTranslation(_ id: UUID) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        let current = segments[index]
        let earlier = Array(segments[max(0, index - 6)..<index])
        let client = makeClient()
        let request = LLMRequest(
            model: settings.activeTranslationModel,
            system: Prompts.translationSystem(
                target: settings.readerLanguage.name,
                notes: settings.meetingNotes,
                glossary: settings.glossary,
                context: context.compactTranslationContext()),
            blocks: [Prompts.translationUser(current: current, earlier: earlier)],
            cacheBreakpoint: nil, effort: "low", maxTokens: 2048)

        activeTranslationIDs.insert(id)
        let generation = (translationGeneration[id] ?? 0) + 1
        translationGeneration[id] = generation
        tasks[id] = Task { @MainActor [weak self] in
            do {
                let result = try await client.stream(request) { text in
                    await MainActor.run { self?.appendTranslation(text, to: id) }
                }
                self?.finishTranslation(id, refused: result.refused)
            } catch {
                if self?.isCancellation(error) ?? false {
                    // Cancelled (e.g. Clear Transcript): reset to untranslated, not failed.
                    if let index = self?.segments.firstIndex(where: { $0.id == id }) {
                        self?.segments[index].translationState = .none
                    }
                } else {
                    self?.failTranslation(id, error)
                }
            }
            if !Task.isCancelled { self?.tasks[id] = nil }
            // Only release the slot if this task is still the current one for the segment
            // (a retry may have superseded it).
            if self?.translationGeneration[id] == generation {
                self?.translationFinished(id)
            }
        }
    }

    /// Re-runs the translation for a failed segment.
    func retryTranslation(_ id: UUID) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        // Drop any stale task/slot for this segment, then re-enqueue through the throttle.
        tasks[id]?.cancel()
        tasks[id] = nil
        translationGeneration[id, default: 0] += 1
        activeTranslationIDs.remove(id)
        queuedTranslationIDs.removeAll { $0 == id }
        segments[index].translation = ""
        segments[index].translationState = .pending
        translate(id)
    }

    private func appendTranslation(_ text: String, to id: UUID) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        segments[index].translation += text
    }

    private func finishTranslation(_ id: UUID, refused: Bool) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        segments[index].translation = segments[index].translation.trimmingCharacters(in: .whitespacesAndNewlines)
        if refused { segments[index].translation = "(translation unavailable — the provider declined)" }
        segments[index].translationState = .done
        sessionDirty = true
    }

    private func failTranslation(_ id: UUID, _ error: Error) {
        if let index = segments.firstIndex(where: { $0.id == id }) {
            segments[index].translationState = .failed
        }
        errorMessage = error.localizedDescription
    }

    // MARK: Interim translation

    nonisolated static let minInterimChars = 15
    nonisolated static let minInterimGrowth = 20
    nonisolated static let interimInterval: TimeInterval = 3.0

    /// Starts a best-effort live translation of the in-progress "Them" utterance, so long continuous
    /// speech gets translated before the speaker pauses. Gated on length and growth so short fragments
    /// ("Yeah", "So") don't each cost an API call. Internal for tests.
    func checkInterimTranslation(now: Date = Date()) {
        guard settings.translateEnabled else { return }
        let text = volatileThem
        guard text.count >= Self.minInterimChars, text != lastInterimSource else { return }
        let grown = text.count - lastInterimSource.count
        let waitedLongEnough = now.timeIntervalSince(lastInterimRun) >= Self.interimInterval && grown >= 4
        guard grown >= Self.minInterimGrowth || waitedLongEnough else { return }
        runInterimTranslation(text)
    }

    private func runInterimTranslation(_ text: String) {
        lastInterimSource = text
        lastInterimRun = Date()
        interimThemTranslation = ""
        interimTask?.cancel()
        interimGeneration += 1
        let generation = interimGeneration
        let current = Segment(speaker: .them, text: text, time: Date())
        let earlier = Array(segments.suffix(4))
        let client = makeClient()
        let request = LLMRequest(
            model: settings.activeTranslationModel,
            system: Prompts.translationSystem(
                target: settings.readerLanguage.name,
                notes: settings.meetingNotes,
                glossary: settings.glossary,
                context: context.compactTranslationContext()),
            blocks: [Prompts.translationUser(current: current, earlier: earlier)],
            cacheBreakpoint: nil, effort: "low", maxTokens: 2048)

        interimTask = Task { @MainActor [weak self] in
            do {
                _ = try await client.stream(request) { chunk in
                    await MainActor.run {
                        guard let self, self.interimGeneration == generation, !Task.isCancelled else { return }
                        self.interimThemTranslation += chunk
                    }
                }
            } catch {
                // Best effort: interim translation stays silent on errors; the final translation follows.
            }
        }
    }

    // MARK: Copilot

    private func startLoops() {
        meterLoop = Task { @MainActor [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                themMeter.decay()
                meMeter.decay()
                themLevel = themMeter.level
                meLevel = meMeter.level
                checkTurnBasedRefresh()
                tick += 1
                if tick % 600 == 0, sessionDirty { persistSession() }  // every minute when changed, crash insurance
                if tick % 10 == 0 {
                    checkInterimTranslation()
                    if settings.assistantAuto, assistantDirty, !assistantBusy,
                       Date().timeIntervalSince(lastAssistantRun) >= settings.assistantInterval {
                        refreshAssistant()
                    }
                }
            }
        }
    }

    /// Adds every phrase finished since the last request as one new transcript block.
    /// Internal (not private) so tests can drive the rollup pipeline.
    func commitTranscript() {
        guard committedSegments < segments.count else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let lines = segments[committedSegments...].map { "[\(formatter.string(from: $0.time))] \($0.speaker.label): \($0.text)" }
        transcriptBlocks.append(lines.joined(separator: "\n"))
        committedSegments = segments.count
        maybeRollupTranscript()
    }

    /// Long meetings would grow the transcript blocks without bound. Past a threshold, fold the
    /// older blocks into a rolling summary with the assistant model, keeping the most recent
    /// blocks verbatim. On failure the transcript is left as-is (nothing is lost) and the next
    /// commit retries.
    private func maybeRollupTranscript() {
        guard transcriptBlocks.count > rollupThreshold, rollupTask == nil else { return }
        let keepRecent = min(rollupKeepRecent, transcriptBlocks.count)
        let foldCount = transcriptBlocks.count - keepRecent
        guard foldCount > 0 else { return }
        let previous = rollingSummary
        let olderStart = previous.isEmpty ? 0 : 1
        let older = Array(transcriptBlocks[olderStart..<foldCount])
        guard !older.isEmpty else { return }
        let client = makeClient()
        rollupDraft = ""
        let request = LLMRequest(
            model: settings.activeAssistantModel,
            system: Prompts.rollupSystem,
            blocks: [Prompts.rollupUser(previous: previous, older: older)],
            cacheBreakpoint: nil,
            effort: "low",
            maxTokens: 1024)

        rollupTask = Task { @MainActor [weak self] in
            do {
                _ = try await client.stream(request) { text in
                    await MainActor.run { self?.rollupDraft += text }
                }
                guard let self, !Task.isCancelled else { return }
                let summary = self.rollupDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !summary.isEmpty else { return }
                self.rollingSummary = summary
                // `foldCount...` is the recent window plus anything appended while summarizing.
                guard self.transcriptBlocks.count >= foldCount else { return }
                let tail = Array(self.transcriptBlocks[foldCount...])
                self.transcriptBlocks = ["Summary of the earlier meeting:\n" + summary] + tail
            } catch {
                // Keep the full transcript rather than lose content; the next commit retries.
            }
            if !Task.isCancelled { self?.rollupTask = nil }
        }
    }

    /// The copilot request: the transcript (a cacheable, append-only prefix), then the instruction.
    private func assistantRequest(instruction: String, history: [String] = []) -> LLMRequest {
        var blocks = transcriptBlocks.isEmpty
            ? ["(Nothing has been said in the meeting yet.)"]
            : ["Meeting transcript so far:"] + transcriptBlocks
        let breakpoint = transcriptBlocks.isEmpty ? nil : blocks.count - 1
        blocks.append(contentsOf: history)
        blocks.append(instruction)
        // When the user speaks a different language than the meeting, suggested replies should be
        // in the language the user actually speaks.
        let userSpoken = mic != nil && mySpokenLocale != spokenLocale ? mySpokenLocale.englishName : nil
        return LLMRequest(
            model: settings.activeAssistantModel,
            system: Prompts.assistantSystem(
                readerLanguage: settings.readerLanguage.name,
                spokenLanguage: spokenLocale.englishName,
                notes: settings.meetingNotes,
                context: context.promptContext(),
                userSpokenLanguage: userSpoken),
            blocks: blocks,
            cacheBreakpoint: breakpoint,
            cacheSystem: context.hasContext || !transcriptBlocks.isEmpty,
            effort: "medium",
            maxTokens: 4096)
    }

    /// Distills the active pack's company background, topic, and enabled documents into a compact brief + glossary.
    func distillContext() {
        guard !distillBusy else { return }
        let docs = context.rawDocumentsForDistillation()
        let company = context.companyBackground
        let topic = context.activePack.topic
        guard !docs.isEmpty || !company.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }

        let targetPackID = context.activePack.id
        let spokenName = Locale(identifier: settings.spokenLocaleID).englishName
        let client = makeClient()
        let request = LLMRequest(
            model: settings.activeAssistantModel,
            system: Prompts.distillSystem(
                readerLanguage: settings.readerLanguage.name,
                spokenLanguage: spokenName),
            blocks: [Prompts.distillUser(company: company, topic: topic, documents: docs)],
            cacheBreakpoint: nil,
            effort: "low",
            maxTokens: 2048)

        distillBusy = true
        distillDraft = ""
        distillTask?.cancel()
        distillTask = Task { @MainActor [weak self] in
            do {
                let result = try await client.stream(request) { text in
                    await MainActor.run { self?.distillDraft += text }
                }
                guard let self, !Task.isCancelled else { return }
                if result.refused {
                    self.errorMessage = "The provider declined to distill the context documents."
                } else {
                    let parsed = ContextStore.parseDistillOutput(self.distillDraft)
                    if let idx = self.context.packs.firstIndex(where: { $0.id == targetPackID }) {
                        self.context.packs[idx].distilledBrief = parsed.brief
                        self.context.packs[idx].useDistilledBrief = !parsed.brief.isEmpty
                    }
                    if !parsed.glossary.isEmpty {
                        self.settings.glossary = ContextStore.mergeGlossary(
                            existing: self.settings.glossary, additions: parsed.glossary)
                    }
                }
            } catch {
                if !(self?.isCancellation(error) ?? false) {
                    self?.errorMessage = error.localizedDescription
                }
            }
            if !Task.isCancelled {
                self?.distillBusy = false
                self?.distillTask = nil
            }
        }
    }

    /// Turn-based trigger: once Them has been quiet for `assistantTurnPause` after finishing a
    /// phrase, refresh the copilot so suggestions match the turn that just ended. The periodic
    /// `assistantInterval` poll stays as a fallback (e.g. after "Me" speaks, or long silences).
    func checkTurnBasedRefresh(now: Date = Date()) {
        guard settings.assistantAuto, assistantDirty, !assistantBusy,
              volatileThem.isEmpty, volatileMe.isEmpty,
              lastThemFinish > lastAssistantRun,
              now.timeIntervalSince(lastThemFinish) >= assistantTurnPause else { return }
        refreshAssistant()
    }

    func refreshAssistant() {
        guard !assistantBusy else { return }
        commitTranscript()
        guard !transcriptBlocks.isEmpty else { return }
        assistantBusy = true
        assistantDirty = false
        lastAssistantRun = Date()
        let client = makeClient()
        let request = assistantRequest(instruction: Prompts.assistantRefresh)

        assistantDraft = ""
        assistantTask?.cancel()
        assistantTask = Task { @MainActor [weak self] in
            do {
                let result = try await client.stream(request) { text in
                    await MainActor.run {
                        guard let self else { return }
                        self.assistantDraft += text
                        self.assistantText = self.assistantDraft  // Replace the old notes once the new ones start arriving.
                        self.assistantSections = Prompts.parseAssistantLayout(self.assistantDraft)
                    }
                }
                if result.refused {
                    let refusal = "(The provider declined to answer this update.)"
                    self?.assistantText = refusal
                    self?.assistantSections = Prompts.parseAssistantLayout(refusal)
                }
                self?.assistantUpdated = Date()
                self?.sessionDirty = true
            } catch {
                if !(self?.isCancellation(error) ?? false) { self?.errorMessage = error.localizedDescription }
            }
            if !Task.isCancelled {
                self?.assistantBusy = false
                self?.assistantTask = nil
            }
        }
    }

    func ask(_ text: String, title: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !answerBusy else { return }
        commitTranscript()
        qaHistory.append(QAExchange(question: title ?? trimmed, time: Date()))
        let exchangeID = qaHistory[qaHistory.count - 1].id
        answerBusy = true
        let client = makeClient()
        // Earlier Q&A gives the copilot multi-turn context, so follow-up questions work.
        var history: [String] = []
        if qaHistory.count > 1 {
            history.append("Earlier private questions you already answered in this meeting:")
            for exchange in qaHistory.dropLast() {
                history.append("Q: \(exchange.question)")
                history.append("A: \(exchange.answer)")
            }
        }
        let request = assistantRequest(instruction: Prompts.assistantQuestion(trimmed), history: history)

        askTask?.cancel()
        askTask = Task { @MainActor [weak self] in
            do {
                let result = try await client.stream(request) { text in
                    await MainActor.run {
                        // Keyed by id: `clear()` may have replaced the array mid-stream.
                        guard let self,
                              let position = self.qaHistory.firstIndex(where: { $0.id == exchangeID }) else { return }
                        self.qaHistory[position].answer += text
                    }
                }
                if result.refused, let self {
                    if let position = self.qaHistory.firstIndex(where: { $0.id == exchangeID }) {
                        self.qaHistory[position].answer = "(The provider declined to answer this question.)"
                    }
                }
                self?.sessionDirty = true
            } catch {
                if !(self?.isCancellation(error) ?? false) { self?.errorMessage = error.localizedDescription }
            }
            if !Task.isCancelled {
                self?.answerBusy = false
                self?.askTask = nil
            }
        }
    }

    // MARK: Helpers

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    private func withTimeout(seconds: Double, _ body: @escaping @Sendable () async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await body() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)) }
            await group.next()
            group.cancelAll()
        }
    }

    // MARK: Post-meeting summary

    /// Generates the post-meeting summary and action items in the reader language. On demand,
    /// once the meeting is over (or during a long pause); works on whatever has been transcribed.
    func summarizeMeeting() {
        guard !summaryBusy, !segments.isEmpty else { return }
        summaryBusy = true
        postMeetingSummary = ""
        summaryDraft = ""
        let client = makeClient()
        let request = LLMRequest(
            model: settings.activeAssistantModel,
            system: Prompts.postMeetingSummarySystem(readerLanguage: settings.readerLanguage.name),
            blocks: [Prompts.postMeetingSummaryUser(transcript: summaryTranscript(), qa: summaryQA())],
            cacheBreakpoint: nil,
            effort: "medium",
            maxTokens: 2048)

        summaryTask?.cancel()
        summaryTask = Task { @MainActor [weak self] in
            do {
                let result = try await client.stream(request) { text in
                    await MainActor.run {
                        guard let self else { return }
                        self.summaryDraft += text
                        self.postMeetingSummary = self.summaryDraft
                    }
                }
                if result.refused, let self {
                    self.postMeetingSummary = "(The provider declined to summarize this meeting.)"
                }
                self?.sessionDirty = true
            } catch {
                if !(self?.isCancellation(error) ?? false) { self?.errorMessage = error.localizedDescription }
            }
            if !Task.isCancelled {
                self?.summaryBusy = false
                self?.summaryTask = nil
            }
        }
    }

    private static let maxSummaryTranscriptCharacters = 60_000

    private func summaryTranscript() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        var lines: [String] = []
        for segment in segments {
            var line = "[\(formatter.string(from: segment.time))] \(segment.speaker.label): \(segment.text)\n"
            if !segment.translation.isEmpty { line += "  (\(segment.translation))\n" }
            lines.append(line)
        }
        let full = lines.joined()
        guard full.count > Self.maxSummaryTranscriptCharacters else { return full }

        // For very long calls, keep the tail verbatim and prepend any rolling summary.
        var tail = ""
        for line in lines.reversed() {
            if tail.count + line.count > Self.maxSummaryTranscriptCharacters { break }
            tail = line + tail
        }
        if !rollingSummary.isEmpty {
            return "Summary of earlier meeting:\n\(rollingSummary)\n\nRecent transcript:\n\(tail)"
        }
        return "[…earlier transcript truncated]\n" + tail
    }

    private func summaryQA() -> String {
        qaHistory.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n")
    }

    // MARK: Export

    var transcriptMarkdown: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        var text = "# Meeting transcript\n\n"
        for segment in segments {
            text += "**[\(formatter.string(from: segment.time))] \(segment.speaker.label):** \(segment.text)\n"
            if !segment.translation.isEmpty { text += "> \(segment.translation)\n" }
            text += "\n"
        }
        if !assistantText.isEmpty { text += "## Copilot notes\n\n\(assistantText)\n" }
        if !postMeetingSummary.isEmpty { text += "\n## Meeting summary\n\n\(postMeetingSummary)\n" }
        if !qaHistory.isEmpty {
            text += "\n## Private Q&A\n\n"
            for exchange in qaHistory {
                text += "**Q:** \(exchange.question)\n\n**A:** \(exchange.answer)\n\n"
            }
        }
        return text
    }

    public func copyTranscript() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcriptMarkdown, forType: .string)
    }
}
