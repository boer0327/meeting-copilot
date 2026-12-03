import Foundation
import XCTest
@testable import MeetingCopilotCore

/// Opt-in live integration tests against a local OpenAI-compatible server (e.g. `inkling-2-mini`).
/// Skipped automatically unless `MEETING_TEST_BASE_URL` and `MEETING_TEST_MODEL` are set in the environment
/// or in an untracked `.env.test` file at the repository root.
final class LocalLLMIntegrationTests: XCTestCase {
    private func requireConfig() throws -> (baseURL: String, model: String, apiKey: String) {
        guard let config = TestFixtures.loadLocalLLMConfig() else {
            throw XCTSkip("Set MEETING_TEST_BASE_URL and MEETING_TEST_MODEL (or create .env.test) to run live LLM tests.")
        }
        return config
    }

    func testLiveChineseTranslationAndCopilotAndDistill() async throws {
        let config = try requireConfig()
        let client = OpenAICompatibleClient(baseURL: config.baseURL, apiKey: config.apiKey)

        // 1. Translation to Simplified Chinese
        let translationRequest = LLMRequest(
            model: config.model,
            system: Prompts.translationSystem(
                target: "Chinese (Simplified)",
                notes: "Product architecture review",
                glossary: "Zero Trust = 零信任"),
            blocks: [Prompts.translationUser(
                current: Segment(speaker: .them, text: "We should enforce Zero Trust authentication before Q2.", time: Date()),
                earlier: [])],
            cacheBreakpoint: nil,
            effort: "low",
            maxTokens: 256)

        let chinese = StreamCollector()
        let translationResult = try await client.stream(translationRequest) { chunk in
            chinese.append(chunk)
        }
        XCTAssertFalse(translationResult.refused)
        let chineseText = chinese.value
        XCTAssertFalse(chineseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertTrue(chineseText.contains("零信任") || chineseText.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) },
                      "Expected Chinese translation output, got: \(chineseText)")

        // 2. Copilot suggestion grounded in context
        let copilotRequest = LLMRequest(
            model: config.model,
            system: Prompts.assistantSystem(
                readerLanguage: "Chinese (Simplified)",
                spokenLanguage: "English",
                notes: "I am the security lead.",
                context: "<company_background>\nAcme Cloud offers Enterprise SSO and Zero Trust Gateway.\n</company_background>"),
            blocks: [
                "Meeting transcript so far:",
                "[10:00:00] Them: Do we support SSO for enterprise customers?",
                Prompts.assistantRefresh,
            ],
            cacheBreakpoint: 1,
            cacheSystem: true,
            effort: "medium",
            maxTokens: 512)

        let copilotOut = StreamCollector()
        let copilotResult = try await client.stream(copilotRequest) { chunk in
            copilotOut.append(chunk)
        }
        XCTAssertFalse(copilotResult.refused)
        XCTAssertFalse(copilotOut.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        // 3. Context distillation
        let distillRequest = LLMRequest(
            model: config.model,
            system: Prompts.distillSystem(readerLanguage: "Chinese (Simplified)", spokenLanguage: "English"),
            blocks: [Prompts.distillUser(
                company: "Acme Cloud",
                topic: "Enterprise SSO rollout",
                documents: "Acme Cloud supports SAML 2.0, OIDC, and Zero Trust Gateway with 99.99% SLA.")],
            cacheBreakpoint: nil,
            effort: "low",
            maxTokens: 512)

        let distillOut = StreamCollector()
        _ = try await client.stream(distillRequest) { chunk in
            distillOut.append(chunk)
        }
        let parsed = ContextStore.parseDistillOutput(distillOut.value)
        XCTAssertFalse(parsed.brief.isEmpty)
    }
}
