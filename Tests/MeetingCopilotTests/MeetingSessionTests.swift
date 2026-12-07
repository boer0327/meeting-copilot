import Foundation
import XCTest
@testable import MeetingCopilotCore

@MainActor
final class MeetingSessionTests: XCTestCase {
    private var suitesToClean: [String] = []
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = try TestFixtures.makeTempDirectory()
    }

    override func tearDown() async throws {
        for suite in suitesToClean {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        suitesToClean = []
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    private func makeSession(client: MockLLMClient, storeURL: URL? = nil) -> (MeetingSession, AppSettings, ContextStore) {
        let (settings, _, suite) = TestFixtures.makeIsolatedSettings()
        suitesToClean.append(suite)
        settings.readerLanguageCode = "zh-Hans"
        settings.spokenLocaleID = "en-US"
        let context = ContextStore(storageURL: tempDir.appending(path: "context.json"))
        // Isolated per test unless the test wants to inspect the file itself.
        let store = storeURL ?? tempDir.appending(path: "session-\(UUID().uuidString).json")
        let session = MeetingSession(settings: settings, context: context, clientFactory: { client }, storeURL: store)
        return (session, settings, context)
    }

    private func waitUntil(_ timeoutSeconds: Double = 2.0, condition: @escaping @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func testVolatileEventsAndEchoSuppression() async {
        let mock = MockLLMClient(steps: [
            MockLLMClient.Step(chunks: ["你好"]),
            MockLLMClient.Step(chunks: ["我们的路线图"]),
        ])
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = false
        session.simulateTapActive = true

        session.handleTranscriptEvent(.volatile("hello world"), from: .them)
        XCTAssertEqual(session.volatileThem, "hello world")

        session.handleTranscriptEvent(.final("We should review the Q1 product roadmap today"), from: .them)
        XCTAssertEqual(session.segments.count, 1)

        // Mic echo repeating "Them" (>= 60% word overlap) should be dropped
        session.handleTranscriptEvent(.final("review the Q1 product roadmap today"), from: .me)
        XCTAssertEqual(session.segments.count, 1)

        // Distinct "Me" utterance should be kept
        session.handleTranscriptEvent(.final("I agree let us check pricing next"), from: .me)
        XCTAssertEqual(session.segments.count, 2)

        // Error event surfaces banner
        session.handleTranscriptEvent(.error("Speech failed"), from: .them)
        XCTAssertEqual(session.errorMessage, "Speech failed")
    }

    func testTranslateScopeAndRetryAndRefusal() async {
        let mock = MockLLMClient(steps: [
            MockLLMClient.Step(chunks: ["你们", "好"]),
            MockLLMClient.Step(error: LLMError.stream(provider: "AI", message: "timeout")),
            MockLLMClient.Step(chunks: ["重试成功"]),
            MockLLMClient.Step(refused: true),
        ])
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = true
        settings.translateScope = .themOnly

        // "Me" should NOT be translated when scope == .themOnly
        session.handleTranscriptEvent(.final("Hi everyone"), from: .me)
        XCTAssertEqual(session.segments.count, 1)
        XCTAssertEqual(session.segments[0].translationState, .none)
        XCTAssertEqual(mock.requests.count, 0)

        // "Them" IS translated
        session.handleTranscriptEvent(.final("Hello all"), from: .them)
        await waitUntil { session.segments.count == 2 && session.segments[1].translationState == .done }
        XCTAssertEqual(session.segments[1].translation, "你们好")

        // Second "Them" fails, then retry succeeds
        session.handleTranscriptEvent(.final("Can you hear me?"), from: .them)
        await waitUntil { session.segments.count == 3 && session.segments[2].translationState == .failed }
        XCTAssertNotNil(session.errorMessage)

        session.errorMessage = nil
        session.retryTranslation(session.segments[2].id)
        await waitUntil { session.segments[2].translationState == .done }
        XCTAssertEqual(session.segments[2].translation, "重试成功")

        // Refusal sets friendly message
        session.handleTranscriptEvent(.final("Something sensitive"), from: .them)
        await waitUntil { session.segments.count == 4 && session.segments[3].translationState == .done }
        XCTAssertTrue(session.segments[3].translation.contains("unavailable"))
    }

    func testTranslationConcurrencyIsThrottled() async {
        // Five rapid "Them" utterances, each translation taking 80ms. The throttle must keep
        // at most maxConcurrentTranslations requests in flight while still translating all of them.
        let steps = (0..<5).map { _ in MockLLMClient.Step(chunks: ["译"], delayMillis: 80) }
        let mock = MockLLMClient(steps: steps)
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = true
        session.simulateTapActive = true

        for i in 1...5 {
            session.handleTranscriptEvent(.final("utterance number \(i)"), from: .them)
        }
        XCTAssertEqual(session.segments.count, 5)

        await waitUntil(5) {
            session.segments.allSatisfy { $0.translationState == .done }
        }
        XCTAssertEqual(mock.requests.count, 5)
        XCTAssertTrue(session.segments.allSatisfy { $0.translation == "译" })
        XCTAssertLessThanOrEqual(
            mock.peakConcurrentStreams, MeetingSession.maxConcurrentTranslations,
            "More than \(MeetingSession.maxConcurrentTranslations) translations ran concurrently")
        // With 5 slow requests and a cap of 3, throttling should actually engage (peak < 5).
        XCTAssertLessThan(mock.peakConcurrentStreams, 5)
    }

    func testInterimTranslationOfLongVolatileSpeech() async {
        let mock = MockLLMClient(steps: [
            MockLLMClient.Step(chunks: ["我们", "应该"]),
            MockLLMClient.Step(chunks: ["回顾路线图"]),
        ])
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = true
        session.simulateTapActive = true

        // Short fragments don't trigger an interim translation.
        session.handleTranscriptEvent(.volatile("Yeah"), from: .them)
        session.checkInterimTranslation()
        XCTAssertEqual(mock.requests.count, 0)

        // Long in-progress speech triggers a live translation.
        session.handleTranscriptEvent(.volatile("We should review the Q1 product roadmap today"), from: .them)
        session.checkInterimTranslation()
        await waitUntil { !session.interimThemTranslation.isEmpty }
        XCTAssertEqual(session.interimThemTranslation, "我们应该")

        // The finished phrase clears the interim translation and gets its own final translation.
        session.handleTranscriptEvent(.volatile(""), from: .them)
        session.handleTranscriptEvent(.final("We should review the Q1 product roadmap today"), from: .them)
        XCTAssertEqual(session.interimThemTranslation, "")
        await waitUntil { session.segments.count == 1 && session.segments[0].translationState == .done }
        XCTAssertEqual(session.segments[0].translation, "回顾路线图")
    }

    func testTurnBasedCopilotRefreshAfterThemPauses() async {
        let mock = MockLLMClient(steps: [
            MockLLMClient.Step(chunks: ["**Suggested reply:** Sure, let's walk through it."]),
            MockLLMClient.Step(chunks: ["**Suggested reply:** On pricing, we start at $99."]),
        ])
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = false
        session.assistantTurnPause = 0.15

        // Nothing has been said yet: no refresh.
        session.checkTurnBasedRefresh()
        XCTAssertEqual(mock.requests.count, 0)

        // Right after Them's phrase, the pause has not elapsed yet.
        session.handleTranscriptEvent(.final("So what are your thoughts on the roadmap?"), from: .them)
        session.checkTurnBasedRefresh()
        XCTAssertEqual(mock.requests.count, 0)

        // Once Them has been quiet long enough, the turn-based refresh fires.
        try? await Task.sleep(for: .milliseconds(200))
        // Still actively speaking mid-sentence: must NOT fire prematurely.
        session.handleTranscriptEvent(.volatile("Wait let me finish"), from: .them)
        session.checkTurnBasedRefresh()
        XCTAssertEqual(mock.requests.count, 0)

        session.handleTranscriptEvent(.volatile(""), from: .them)
        session.checkTurnBasedRefresh()
        await waitUntil { !session.assistantBusy && !session.assistantText.isEmpty }
        XCTAssertEqual(mock.requests.count, 1)

        // No further refresh until Them speaks again.
        session.checkTurnBasedRefresh()
        XCTAssertEqual(mock.requests.count, 1)

        // A new turn triggers exactly one more refresh.
        session.handleTranscriptEvent(.final("And what about pricing?"), from: .them)
        try? await Task.sleep(for: .milliseconds(200))
        session.checkTurnBasedRefresh()
        await waitUntil { mock.requests.count == 2 }
        XCTAssertEqual(mock.requests.count, 2)
    }

    func testAssistantOutputSplitsIntoSuggestionsAndNotes() async {
        let mock = MockLLMClient(steps: [
            MockLLMClient.Step(chunks: [
                "**Now:** They asked about pricing.\n**Suggested reply:** We start at $99/seat.\n"
                    + "**Ask:** What size is your team?\n**Notes:** • Pricing discussed\n• $99/seat mentioned",
            ]),
            // Intent-driven private question: the instruction, not the button title, is asked.
            MockLLMClient.Step(chunks: ["Sure — happy to align on the roadmap."]),
        ])
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = false

        session.handleTranscriptEvent(.final("What are your thoughts on pricing?"), from: .them)
        session.refreshAssistant()
        await waitUntil { !session.assistantBusy && !session.assistantText.isEmpty }

        XCTAssertTrue(session.assistantSections.live.contains("They asked about pricing."))
        XCTAssertTrue(session.assistantSections.live.contains("What size is your team?"))
        XCTAssertFalse(session.assistantSections.live.contains("$99/seat mentioned"))
        XCTAssertEqual(session.assistantSections.suggestedReply, "We start at $99/seat.")
        XCTAssertEqual(session.assistantSections.notes, "• Pricing discussed\n• $99/seat mentioned")

        // A reply-intent button asks with the canned instruction but shows the short title.
        session.ask(ReplyIntent.agree.instruction, title: ReplyIntent.agree.title)
        await waitUntil { !session.answerBusy && !session.answer.isEmpty }
        XCTAssertEqual(session.question, "Agree")
        XCTAssertTrue(mock.requests[1].blocks.last?.contains("agrees with what they just said") ?? false)
    }

    func testMultiTurnQuestionHistoryAndRefusal() async {
        let mock = MockLLMClient(steps: [
            MockLLMClient.Step(chunks: ["First answer"]),
            MockLLMClient.Step(chunks: ["Second answer"]),
            MockLLMClient.Step(refused: true),
        ])
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = false

        session.handleTranscriptEvent(.final("What is your pricing?"), from: .them)
        session.ask("What is your pricing?")
        await waitUntil { !session.answerBusy && session.answer == "First answer" }
        XCTAssertEqual(session.qaHistory.count, 1)

        // A follow-up keeps the history and carries the earlier Q&A into the request.
        session.ask("And the discount?")
        await waitUntil { !session.answerBusy && session.qaHistory.count == 2 && session.qaHistory[1].answer == "Second answer" }
        let secondRequest = mock.requests[1]
        XCTAssertTrue(secondRequest.blocks.contains("Q: What is your pricing?"))
        XCTAssertTrue(secondRequest.blocks.contains("A: First answer"))
        // The question being answered is asked, not repeated in the history.
        XCTAssertFalse(secondRequest.blocks.contains("Q: And the discount?"))

        // A refusal surfaces a friendly message instead of an empty answer.
        session.ask("Anything else?")
        await waitUntil { !session.answerBusy && session.qaHistory.count == 3 }
        XCTAssertTrue(session.qaHistory[2].answer.contains("declined"))

        // The export includes the private Q&A section.
        let md = session.transcriptMarkdown
        XCTAssertTrue(md.contains("## Private Q&A"))
        XCTAssertTrue(md.contains("**Q:** And the discount?"))
    }

    func testRollingSummaryFoldsOldTranscriptBlocks() async {
        let mock = MockLLMClient(steps: [
            MockLLMClient.Step(chunks: ["• Early pricing decisions"]),
            MockLLMClient.Step(chunks: ["ok"]),  // assistant refresh after the fold
        ])
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = false
        session.rollupThreshold = 6
        session.rollupKeepRecent = 2

        // Each commit turns the new phrases into one block, like periodic copilot refreshes do.
        for i in 1...7 {
            session.handleTranscriptEvent(.final("utterance \(i)"), from: .them)
            session.commitTranscript()
        }

        // The rollup folds the first 5 blocks into one summary, keeping the 2 most recent.
        await waitUntil { !session.rollingSummary.isEmpty }
        XCTAssertEqual(session.rollingSummary, "• Early pricing decisions")
        XCTAssertEqual(session.transcriptBlocks.count, 3)
        XCTAssertTrue(session.transcriptBlocks[0].contains("Early pricing decisions"))
        XCTAssertTrue(session.transcriptBlocks[1].contains("utterance 6"))
        XCTAssertTrue(session.transcriptBlocks[2].contains("utterance 7"))

        // The rollup request folded the older blocks, with no previous summary yet.
        let rollupReq = mock.requests[0]
        XCTAssertTrue(rollupReq.system.contains("running summary"))
        XCTAssertTrue(rollupReq.blocks[0].contains("utterance 1"))
        XCTAssertFalse(rollupReq.blocks[0].contains("utterance 6"))
        XCTAssertFalse(rollupReq.blocks[0].contains("<previous_summary>"))

        // The next assistant request sees the folded transcript.
        session.refreshAssistant()
        await waitUntil { session.assistantText == "ok" }
        let transcript = mock.requests[1].blocks.joined(separator: "\n")
        XCTAssertTrue(transcript.contains("Early pricing decisions"))
        XCTAssertFalse(transcript.contains("utterance 1"))

        // Second rollup: <previous_summary> carries the earlier summary without duplicating it inside <older_transcript>.
        mock.enqueue(MockLLMClient.Step(chunks: ["• Pricing and timeline settled"]))
        for i in 8...11 {
            session.handleTranscriptEvent(.final("utterance \(i)"), from: .them)
            session.commitTranscript()
        }
        await waitUntil { session.rollingSummary == "• Pricing and timeline settled" }
        let secondRollup = mock.requests[2]
        XCTAssertTrue(secondRollup.blocks[0].contains("<previous_summary>\n• Early pricing decisions\n</previous_summary>"))
        XCTAssertFalse(secondRollup.blocks[0].contains("Summary of the earlier meeting:"))
    }

    func testPostMeetingSummaryInReaderLanguage() async {
        let mock = MockLLMClient(steps: [
            MockLLMClient.Step(chunks: ["You do."]),  // the private question
            MockLLMClient.Step(chunks: ["**Summary:** Pricing was settled.\n**Action items:** • Send the contract"]),
        ])
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = false

        // Nothing to summarize yet.
        session.summarizeMeeting()
        XCTAssertEqual(mock.requests.count, 0)

        session.handleTranscriptEvent(.final("Let's settle on $99 per seat"), from: .them)
        session.handleTranscriptEvent(.final("Agreed, send the contract"), from: .me)
        session.ask("Who owns the contract?")
        await waitUntil { !session.answerBusy && session.answer == "You do." }

        session.summarizeMeeting()
        await waitUntil { !session.summaryBusy && !session.postMeetingSummary.isEmpty }
        XCTAssertTrue(session.postMeetingSummary.contains("Action items"))

        // The summary request is in the reader language and carries transcript + private Q&A.
        let req = mock.requests[1]
        XCTAssertTrue(req.system.contains("in Chinese (Simplified)"))
        XCTAssertTrue(req.blocks[0].contains("<transcript>"))
        XCTAssertTrue(req.blocks[0].contains("Let's settle on $99 per seat"))
        XCTAssertTrue(req.blocks[0].contains("<private_questions_during_the_meeting>"))
        XCTAssertTrue(req.blocks[0].contains("Who owns the contract?"))
        XCTAssertTrue(session.transcriptMarkdown.contains("## Meeting summary"))
        XCTAssertTrue(session.transcriptMarkdown.contains("Pricing was settled."))
    }

    func testCopilotRefreshAskContextDistillAndExport() async throws {
        let mock = MockLLMClient(steps: [
            // 1. Translation for segment 0
            MockLLMClient.Step(chunks: ["我们的定价是多少？"]),
            // 2. Copilot refresh
            MockLLMClient.Step(chunks: ["**Now:** Asking about pricing.\n**Suggested reply:** We start at $99/seat."]),
            // 3. Private Q&A
            MockLLMClient.Step(chunks: ["Mention the annual discount."]),
            // 4. Distill context
            MockLLMClient.Step(chunks: ["<brief>\n• $99/seat\n</brief>\n<glossary>\nAnnual Plan = 年付方案\n</glossary>"]),
        ])
        let (session, settings, context) = makeSession(client: mock)
        context.companyBackground = "Acme SaaS"
        context.activePack.topic = "Pricing call"
        settings.glossary = "Seat = 席位"

        session.handleTranscriptEvent(.final("What is your pricing?"), from: .them)
        await waitUntil { session.segments.first?.translationState == .done }

        session.refreshAssistant()
        await waitUntil { !session.assistantBusy && !session.assistantText.isEmpty }
        XCTAssertTrue(session.assistantText.contains("Asking about pricing"))
        XCTAssertNotNil(session.assistantUpdated)

        // Verify prompt caching & context injection on copilot request
        let copilotReq = mock.requests[1]
        XCTAssertTrue(copilotReq.cacheSystem)
        XCTAssertNotNil(copilotReq.cacheBreakpoint)
        XCTAssertTrue(copilotReq.system.contains("Acme SaaS"))
        XCTAssertTrue(copilotReq.system.contains("Pricing call"))

        session.ask("How should I handle discounts?")
        await waitUntil { !session.answerBusy && !session.answer.isEmpty }
        XCTAssertEqual(session.question, "How should I handle discounts?")
        XCTAssertEqual(session.answer, "Mention the annual discount.")

        session.distillContext()
        await waitUntil { !session.distillBusy && !context.activePack.distilledBrief.isEmpty }
        XCTAssertTrue(context.activePack.useDistilledBrief)
        XCTAssertTrue(settings.glossary.contains("Annual Plan = 年付方案"))

        let md = session.transcriptMarkdown
        XCTAssertTrue(md.contains("# Meeting transcript"))
        XCTAssertTrue(md.contains("What is your pricing?"))
        XCTAssertTrue(md.contains("> 我们的定价是多少？"))
        XCTAssertTrue(md.contains("## Copilot notes"))
    }

    func testClearCancelsInFlightTasksWithoutErrorBanner() async {
        let mock = MockLLMClient(steps: [
            MockLLMClient.Step(chunks: ["慢速翻译"], delayMillis: 500),
        ])
        let (session, settings, _) = makeSession(client: mock)
        settings.translateEnabled = true

        session.handleTranscriptEvent(.final("Please wait a moment"), from: .them)
        XCTAssertEqual(session.segments.count, 1)

        session.clear()
        try? await Task.sleep(for: .milliseconds(80))

        XCTAssertTrue(session.segments.isEmpty)
        XCTAssertNil(session.errorMessage)
        XCTAssertFalse(session.assistantBusy)
        XCTAssertFalse(session.answerBusy)
    }

    func testSessionPersistenceRoundTripAndClearDeletes() async {
        let storeURL = tempDir.appending(path: "persist.json")
        let mock = MockLLMClient(steps: [])

        // First session: capture phrases and a private question, then save.
        let (session, settings, _) = makeSession(client: mock, storeURL: storeURL)
        settings.persistSession = true
        session.handleTranscriptEvent(.final("What is your pricing?"), from: .them)
        session.handleTranscriptEvent(.final("We start at $99."), from: .me)
        session.ask("Who follows up?")
        await waitUntil { !session.answerBusy }
        mock.enqueue(MockLLMClient.Step(chunks: ["**Summary:** Settled on $99."]))
        session.summarizeMeeting()
        await waitUntil { !session.summaryBusy && !session.postMeetingSummary.isEmpty }
        session.persistSession()
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path))

        // A fresh session on the same file (like an app restart) restores the meeting.
        let (restored, _, _) = makeSession(client: mock, storeURL: storeURL)
        XCTAssertEqual(restored.segments.count, 2)
        XCTAssertEqual(restored.segments[0].text, "What is your pricing?")
        XCTAssertEqual(restored.segments[0].speaker, .them)
        XCTAssertEqual(restored.segments[1].speaker, .me)
        XCTAssertEqual(restored.qaHistory.count, 1)
        XCTAssertEqual(restored.qaHistory[0].question, "Who follows up?")
        XCTAssertEqual(restored.postMeetingSummary, "**Summary:** Settled on $99.")
        XCTAssertNotNil(restored.restoredAt)

        // Clearing forgets the saved copy, so a restart can't bring it back.
        restored.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path))
        XCTAssertTrue(restored.segments.isEmpty)
        XCTAssertNil(restored.restoredAt)
    }

    func testPersistSessionRespectsSettingAndIgnoresCorruptFile() async throws {
        let storeURL = tempDir.appending(path: "persist-off.json")
        let (session, settings, _) = makeSession(client: MockLLMClient(), storeURL: storeURL)
        settings.persistSession = false
        session.handleTranscriptEvent(.final("Secret plans"), from: .them)
        session.persistSession()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path))

        // A corrupt saved file is ignored instead of crashing or half-restoring.
        let corruptURL = tempDir.appending(path: "corrupt.json")
        try "not json".write(to: corruptURL, atomically: true, encoding: .utf8)
        let (broken, _, _) = makeSession(client: MockLLMClient(), storeURL: corruptURL)
        XCTAssertTrue(broken.segments.isEmpty)
        XCTAssertNil(broken.restoredAt)
    }
}
