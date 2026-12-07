import Foundation
import XCTest
@testable import MeetingCopilotCore

@MainActor
final class AppSettingsTests: XCTestCase {
    private var suitesToClean: [String] = []

    override func tearDown() {
        for suite in suitesToClean {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        suitesToClean = []
        super.tearDown()
    }

    private func makeSettings() -> AppSettings {
        let (settings, _, suite) = TestFixtures.makeIsolatedSettings()
        suitesToClean.append(suite)
        return settings
    }

    func testDefaultsAndTextSizeClamping() {
        let settings = makeSettings()
        XCTAssertEqual(settings.translationModel, "claude-haiku-5-5")
        XCTAssertEqual(settings.assistantModel, "claude-opus-5-5")
        XCTAssertEqual(settings.readerLanguageCode, ReaderLanguage.defaultCode)
        XCTAssertEqual(settings.readerLanguage.code, ReaderLanguage.defaultCode)
        // "You speak" defaults to following the meeting's spoken language.
        XCTAssertEqual(settings.mySpokenLocaleID, "")
        XCTAssertEqual(settings.effectiveMySpokenLocaleID, settings.spokenLocaleID)
        settings.mySpokenLocaleID = "zh-CN"
        XCTAssertEqual(settings.effectiveMySpokenLocaleID, "zh-CN")
        XCTAssertTrue(settings.hideDuringScreenShare)
        XCTAssertEqual(settings.translateScope, .both)
        XCTAssertEqual(settings.textSize, AppSettings.defaultTextSize)

        settings.adjustTextSize(by: 100)
        XCTAssertEqual(settings.textSize, AppSettings.textSizes.upperBound)
        settings.adjustTextSize(by: -100)
        XCTAssertEqual(settings.textSize, AppSettings.textSizes.lowerBound)
    }

    func testActiveModelsAndAssistantFallback() {
        let settings = makeSettings()
        settings.provider = .anthropic
        XCTAssertEqual(settings.activeTranslationModel, "claude-haiku-5-5")
        XCTAssertEqual(settings.activeAssistantModel, "claude-opus-5-5")

        settings.provider = .openAICompatible
        settings.openAITranslationModel = "inkling-2-mini"
        settings.openAIAssistantModel = "   "
        XCTAssertEqual(settings.activeTranslationModel, "inkling-2-mini")
        XCTAssertEqual(settings.activeAssistantModel, "inkling-2-mini")

        settings.openAIAssistantModel = "qwen-max"
        XCTAssertEqual(settings.activeAssistantModel, "qwen-max")
    }

    func testCloudEndpointDetectionAndSetupValidation() {
        let settings = makeSettings()
        settings.provider = .anthropic
        XCTAssertNotNil(settings.setupProblem)
        settings.anthropicKey = "sk-ant-test"
        XCTAssertNil(settings.setupProblem)

        settings.provider = .openAICompatible
        settings.openAIBaseURL = "not-a-url"
        XCTAssertEqual(settings.setupProblem, LLMError.invalidURL("not-a-url").localizedDescription)

        settings.openAIBaseURL = "http://localhost:11434/v1"
        XCTAssertFalse(settings.isCloudEndpoint)
        XCTAssertEqual(settings.setupProblem, LLMError.missingModel.localizedDescription)

        settings.openAITranslationModel = "inkling-2-mini"
        XCTAssertNil(settings.setupProblem)

        for localHost in ["http://127.0.0.1:1234/v1", "http://192.168.1.25:11434/v1", "http://10.0.0.8:8000/v1", "http://172.16.5.2:8000/v1", "http://mac-studio.local:11434/v1"] {
            settings.openAIBaseURL = localHost
            XCTAssertFalse(settings.isCloudEndpoint, "Expected local for \(localHost)")
            XCTAssertNil(settings.setupProblem)
        }

        settings.openAIBaseURL = "https://api.deepseek.com/v1"
        XCTAssertTrue(settings.isCloudEndpoint)
        XCTAssertEqual(settings.setupProblem, LLMError.missingKey(provider: OpenAICompatibleClient.provider).localizedDescription)

        settings.openAIKey = "sk-ds"
        XCTAssertNil(settings.setupProblem)
        XCTAssertEqual(settings.providerSummary, "DeepSeek · inkling-2-mini")
    }

    func testKeychainAccountKeying() {
        XCTAssertEqual(Keychain.openAI("https://api.openai.com/v1"), "openai:api.openai.com")
        XCTAssertEqual(Keychain.openAI("http://localhost:11434/v1"), "openai:localhost:11434")
    }
}
