import Foundation
import XCTest
@testable import MeetingCopilotCore

final class PromptsAndModelsTests: XCTestCase {
    func testTranslationSystemIncludesOptionalSectionsOnlyWhenNonEmpty() {
        let minimal = Prompts.translationSystem(target: "Chinese (Simplified)")
        XCTAssertTrue(minimal.contains("Chinese (Simplified)"))
        XCTAssertFalse(minimal.contains("<background>"))
        XCTAssertFalse(minimal.contains("<glossary>"))
        XCTAssertFalse(minimal.contains("<context>"))

        let full = Prompts.translationSystem(
            target: "Chinese (Simplified)",
            notes: "PM sync",
            glossary: "Q1 launch = Q1 发布",
            context: "Company: Acme")
        XCTAssertTrue(full.contains("<background>\nPM sync\n</background>"))
        XCTAssertTrue(full.contains("<glossary>\nQ1 launch = Q1 发布\n</glossary>"))
        XCTAssertTrue(full.contains("<context>\nCompany: Acme\n</context>"))
    }

    func testTranslationUserIncludesEarlierTranslations() {
        var earlierSeg = Segment(speaker: .them, text: "Let's check the roadmap.", time: Date())
        earlierSeg.translation = "我们来看一下路线图。"
        let current = Segment(speaker: .me, text: "Sounds good.", time: Date())

        let prompt = Prompts.translationUser(current: current, earlier: [earlierSeg])
        XCTAssertTrue(prompt.contains("<earlier>"))
        XCTAssertTrue(prompt.contains("Them: Let's check the roadmap."))
        XCTAssertTrue(prompt.contains("  → 我们来看一下路线图。"))
        XCTAssertTrue(prompt.contains("<current speaker=\"Me\">\nSounds good.\n</current>"))
    }

    func testAssistantAndDistillPrompts() {
        let sys = Prompts.assistantSystem(
            readerLanguage: "Chinese (Simplified)",
            spokenLanguage: "English",
            notes: "Role: Tech Lead",
            context: "<company_background>\nAcme AI\n</company_background>")
        XCTAssertTrue(sys.contains("**Now:**"))
        XCTAssertTrue(sys.contains("**Suggested reply:**"))
        XCTAssertTrue(sys.contains("<company_background>\nAcme AI\n</company_background>"))
        XCTAssertTrue(sys.contains("<background>\nRole: Tech Lead\n</background>"))

        let distillSys = Prompts.distillSystem(readerLanguage: "Chinese (Simplified)", spokenLanguage: "English")
        XCTAssertTrue(distillSys.contains("<brief>"))
        XCTAssertTrue(distillSys.contains("<glossary>"))

        let distillUser = Prompts.distillUser(company: "Acme", topic: "Pricing", documents: "Tier A = $99")
        XCTAssertTrue(distillUser.contains("<company_background>\nAcme\n</company_background>"))
        XCTAssertTrue(distillUser.contains("<meeting_topic>\nPricing\n</meeting_topic>"))
        XCTAssertTrue(distillUser.contains("<documents>\nTier A = $99\n</documents>"))
    }

    func testModelsAndLocales() {
        XCTAssertEqual(Speaker.me.label, "Me")
        XCTAssertEqual(Speaker.them.label, "Them")
        XCTAssertEqual(TranslateScope.both.name, "Them and Me")
        XCTAssertEqual(TranslateScope.themOnly.name, "Them only")
        XCTAssertTrue(ReaderLanguage.all.contains { $0.code == "zh-Hans" })
        XCTAssertTrue(ReaderLanguage.all.contains { $0.code == "zh-Hant" })
        XCTAssertFalse(ClaudeModel.all.isEmpty)
        XCTAssertFalse(Locale(identifier: "en-US").englishName.isEmpty)

        // Reply intents each carry a distinct, non-empty instruction.
        XCTAssertEqual(ReplyIntent.allCases.count, 4)
        XCTAssertEqual(Set(ReplyIntent.allCases.map(\.instruction)).count, 4)
    }

    func testParseAssistantLayoutSplitsLiveSuggestionsAndNotes() {
        let full = """
        **Now:** They asked about pricing.
        **Suggested reply:** We start at $99/seat.
        **Ask:** What size is your team?
        **Notes:** • Pricing discussed
        • $99/seat mentioned
        """
        let parsed = Prompts.parseAssistantLayout(full)
        XCTAssertTrue(parsed.live.contains("They asked about pricing."))
        XCTAssertTrue(parsed.live.contains("What size is your team?"))
        XCTAssertFalse(parsed.live.contains("$99/seat mentioned"))
        XCTAssertEqual(parsed.suggestedReply, "We start at $99/seat.")
        XCTAssertEqual(parsed.notes, "• Pricing discussed\n• $99/seat mentioned")

        // Missing sections are simply absent.
        let partial = "**Now:** Roadmap review.\n**Notes:** • Launch moved to Q3"
        let partialParsed = Prompts.parseAssistantLayout(partial)
        XCTAssertEqual(partialParsed.live, "**Now:** Roadmap review.")
        XCTAssertEqual(partialParsed.suggestedReply, "")
        XCTAssertEqual(partialParsed.notes, "• Launch moved to Q3")

        // Text without labels is treated entirely as live suggestions.
        let unlabeled = Prompts.parseAssistantLayout("Just some plain advice.")
        XCTAssertEqual(unlabeled.live, "Just some plain advice.")
        XCTAssertEqual(unlabeled.suggestedReply, "")
        XCTAssertEqual(unlabeled.notes, "")

        // Empty input stays empty everywhere.
        let empty = Prompts.parseAssistantLayout("")
        XCTAssertEqual(empty.live, "")
        XCTAssertEqual(empty.suggestedReply, "")
        XCTAssertEqual(empty.notes, "")

        // Colon outside bold markers is also recognized.
        let outsideColon = "**Now**: Discussing SLAs.\n**Suggested reply**: We guarantee 99.99%.\n**Notes**: • SLA target 99.99%"
        let outsideParsed = Prompts.parseAssistantLayout(outsideColon)
        XCTAssertEqual(outsideParsed.live, "**Now:** Discussing SLAs.")
        XCTAssertEqual(outsideParsed.suggestedReply, "We guarantee 99.99%.")
        XCTAssertEqual(outsideParsed.notes, "• SLA target 99.99%")
    }

    func testPostMeetingSummaryPrompt() {
        let sys = Prompts.postMeetingSummarySystem(readerLanguage: "Chinese (Simplified)")
        XCTAssertTrue(sys.contains("in Chinese (Simplified)"))
        XCTAssertTrue(sys.contains("**Action items:**"))

        let user = Prompts.postMeetingSummaryUser(transcript: "Them: hi", qa: "")
        XCTAssertTrue(user.contains("<transcript>\nThem: hi\n</transcript>"))
        XCTAssertFalse(user.contains("<private_questions_during_the_meeting>"))

        let withQA = Prompts.postMeetingSummaryUser(transcript: "t", qa: "Q: x\nA: y")
        XCTAssertTrue(withQA.contains("Q: x"))
        XCTAssertTrue(withQA.contains("<private_questions_during_the_meeting>"))
    }

    func testRollupUserIncludesPreviousSummaryOnlyWhenPresent() {
        let withPrevious = Prompts.rollupUser(previous: "• Old fact", older: ["[10:00:01] Them: hi"])
        XCTAssertTrue(withPrevious.contains("<previous_summary>\n• Old fact\n</previous_summary>"))
        XCTAssertTrue(withPrevious.contains("<older_transcript>\n[10:00:01] Them: hi\n</older_transcript>"))

        let without = Prompts.rollupUser(previous: "  ", older: ["[10:00:02] Me: hello"])
        XCTAssertFalse(without.contains("<previous_summary>"))
        XCTAssertTrue(without.contains("<older_transcript>"))
    }

    func testAssistantPromptBilingualSuggestionLanguage() {
        // Same language as the meeting: suggestions follow the meeting language.
        let same = Prompts.assistantSystem(
            readerLanguage: "Chinese (Simplified)", spokenLanguage: "English", notes: "")
        XCTAssertTrue(same.contains("language the meeting is being held in (English)"))
        XCTAssertFalse(same.contains("but the user speaks"))

        // Bilingual: the user speaks Chinese in an English meeting — suggestions in Chinese.
        let bilingual = Prompts.assistantSystem(
            readerLanguage: "Chinese (Simplified)", spokenLanguage: "English", notes: "",
            userSpokenLanguage: "Chinese (Simplified)")
        XCTAssertTrue(bilingual.contains("but the user speaks Chinese (Simplified)"))
        XCTAssertTrue(bilingual.contains("write it in Chinese (Simplified)"))
        XCTAssertTrue(bilingual.contains("followed by a English translation in parentheses"))
    }
}
