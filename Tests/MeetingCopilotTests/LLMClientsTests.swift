import Foundation
import XCTest
@testable import MeetingCopilotCore

final class LLMClientsTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.setHandler(nil)
        super.tearDown()
    }

    // MARK: SSE helpers

    func testSSEPayloadParsing() {
        XCTAssertEqual(SSE.payload("data: {\"a\":1}"), "{\"a\":1}")
        XCTAssertEqual(SSE.payload("data:   [DONE]  "), "[DONE]")
        XCTAssertNil(SSE.payload("event: message_delta"))
        XCTAssertNil(SSE.payload(": keep-alive"))
        XCTAssertNil(SSE.payload(""))
    }

    func testSSEJsonParsing() {
        let obj = SSE.json("{\"key\": \"val\", \"n\": 2}")
        XCTAssertEqual(obj?["key"] as? String, "val")
        XCTAssertEqual(obj?["n"] as? Int, 2)
        XCTAssertNil(SSE.json("not json"))
        XCTAssertNil(SSE.json("[1, 2, 3]"))
    }

    func testLLMErrorDescriptions() {
        XCTAssertEqual(LLMError.missingKey(provider: "Anthropic").errorDescription,
                       "Add your Anthropic API key in Settings (⌘,).")
        XCTAssertEqual(LLMError.missingModel.errorDescription,
                       "Choose a model name in Settings (⌘,).")
        XCTAssertEqual(LLMError.invalidURL("bad").errorDescription,
                       "The API base URL “bad” isn't valid. Check it in Settings (⌘,).")
        XCTAssertEqual(LLMError.http(provider: "Anthropic", status: 401, message: "bad key").errorDescription,
                       "The Anthropic API key was rejected. Check it in Settings (⌘,).")
        XCTAssertEqual(LLMError.http(provider: "Anthropic", status: 429, message: "rate limit").errorDescription,
                       "Anthropic API error 429: rate limit")
        XCTAssertEqual(LLMError.stream(provider: "Anthropic", message: "boom").errorDescription,
                       "Anthropic API error: boom")
    }

    // MARK: ClaudeClient

    func testClaudeClientRequiresKey() async {
        let client = ClaudeClient(apiKey: "", session: MockURLProtocol.makeSession())
        let req = LLMRequest(model: "claude-haiku-5-5", system: "sys", blocks: ["hi"], cacheBreakpoint: nil, effort: "low", maxTokens: 128)
        do {
            _ = try await client.stream(req) { _ in }
            XCTFail("Expected missingKey error")
        } catch let error as LLMError {
            if case .missingKey(let provider) = error {
                XCTAssertEqual(provider, "Anthropic")
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testClaudeClientStreamsHeadersCachingAndFallback() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-test")
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), ClaudeClient.apiVersion)
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "server-side-fallback-2026-07-01")

            let bodyData = try XCTUnwrap(TestFixtures.bodyData(of: request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "claude-opus-5-5")
            XCTAssertEqual(json["fallbacks"] as? String, "default")

            let system = try XCTUnwrap(json["system"] as? [[String: Any]])
            XCTAssertEqual((system[0]["cache_control"] as? [String: String])?["type"], "ephemeral")

            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            let content = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
            XCTAssertEqual((content[0]["cache_control"] as? [String: String])?["type"], "ephemeral")
            XCTAssertNil(content[1]["cache_control"])

            let sse = [
                "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"secret\"}}",
                "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"你好\"}}",
                "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"世界\"}}",
                "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}",
            ].joined(separator: "\n") + "\n"
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(sse.utf8))
        }

        let client = ClaudeClient(apiKey: "sk-test", session: MockURLProtocol.makeSession())
        let req = LLMRequest(
            model: "claude-opus-5-5",
            system: "sys",
            blocks: ["transcript", "refresh"],
            cacheBreakpoint: 0,
            cacheSystem: true,
            effort: "medium",
            maxTokens: 512)
        let collector = StreamCollector()
        let result = try await client.stream(req) { chunk in
            collector.append(chunk)
        }
        XCTAssertEqual(collector.value, "你好世界")
        XCTAssertFalse(result.refused)
    }

    func testClaudeClientRefusalAndHaikuOmitsFallback() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "anthropic-beta"))
            let bodyData = try XCTUnwrap(TestFixtures.bodyData(of: request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertNil(json["fallbacks"])
            let system = try XCTUnwrap(json["system"] as? [[String: Any]])
            XCTAssertNil(system[0]["cache_control"])

            let sse = "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"refusal\"}}\n"
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(sse.utf8))
        }

        let client = ClaudeClient(apiKey: "sk-test", session: MockURLProtocol.makeSession())
        let req = LLMRequest(model: "claude-haiku-5-5", system: "sys", blocks: ["hi"], cacheBreakpoint: nil, effort: "low", maxTokens: 128)
        let result = try await client.stream(req) { _ in }
        XCTAssertTrue(result.refused)
    }

    func testClaudeClientHTTPError() async {
        MockURLProtocol.setHandler { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{\"error\":{\"message\":\"invalid x-api-key\"}}".utf8))
        }
        let client = ClaudeClient(apiKey: "bad", session: MockURLProtocol.makeSession())
        let req = LLMRequest(model: "claude-haiku-5-5", system: "sys", blocks: ["hi"], cacheBreakpoint: nil, effort: "low", maxTokens: 128)
        do {
            _ = try await client.stream(req) { _ in }
            XCTFail("Expected HTTP 401")
        } catch let error as LLMError {
            if case .http(_, let status, _) = error {
                XCTAssertEqual(status, 401)
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    // MARK: OpenAICompatibleClient

    func testOpenAIURLNormalizationAndValidation() throws {
        XCTAssertEqual(
            try OpenAICompatibleClient.url("https://api.openai.com/v1", "chat/completions").absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            try OpenAICompatibleClient.url("https://api.openai.com/v1/chat/completions", "chat/completions").absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertThrowsError(try OpenAICompatibleClient.url("api.openai.com/v1", "chat/completions"))
        XCTAssertThrowsError(try OpenAICompatibleClient.url("ftp://localhost:11434/v1", "chat/completions"))
    }

    func testOpenAIClientStandardVsReasoningTokenParam() async throws {
        // Standard local model: omits auth header, sends max_tokens
        MockURLProtocol.setHandler { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "authorization"))
            let bodyData = try XCTUnwrap(TestFixtures.bodyData(of: request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "inkling-2-mini")
            XCTAssertEqual(json["max_tokens"] as? Int, 2048)
            XCTAssertNil(json["max_completion_tokens"])

            let sse = [
                "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"hmm\",\"content\":\"你好\"},\"finish_reason\":null}]}",
                "data: {\"choices\":[{\"delta\":{\"content\":\"！\"},\"finish_reason\":\"stop\"}]}",
                "data: [DONE]",
            ].joined(separator: "\n") + "\n"
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(sse.utf8))
        }

        let localClient = OpenAICompatibleClient(baseURL: "http://localhost:11434/v1", apiKey: "", session: MockURLProtocol.makeSession())
        let out = StreamCollector()
        let res = try await localClient.stream(
            LLMRequest(model: "inkling-2-mini", system: "sys", blocks: ["hi"], cacheBreakpoint: nil, effort: "low", maxTokens: 2048)
        ) { text in
            out.append(text)
        }
        XCTAssertEqual(out.value, "你好！")
        XCTAssertFalse(res.refused)

        // Reasoning model via provider prefix: sends Bearer auth and max_completion_tokens
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer sk-or")
            let bodyData = try XCTUnwrap(TestFixtures.bodyData(of: request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(json["max_completion_tokens"] as? Int, 4096)
            XCTAssertNil(json["max_tokens"])

            let sse = "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"content_filter\"}]}\n"
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(sse.utf8))
        }
        let orClient = OpenAICompatibleClient(baseURL: "https://openrouter.ai/api/v1", apiKey: "sk-or", session: MockURLProtocol.makeSession())
        let res2 = try await orClient.stream(
            LLMRequest(model: "openai/o3-mini", system: "sys", blocks: ["hi"], cacheBreakpoint: nil, effort: "medium", maxTokens: 4096)
        ) { _ in }
        XCTAssertTrue(res2.refused)
    }

    func testOpenAIClientListModels() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.absoluteString, "http://localhost:11434/v1/models")
            let payload = "{\"data\":[{\"id\":\"qwen-plus\"},{\"id\":\"inkling-2-mini\"}]}"
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }
        let models = try await OpenAICompatibleClient.listModels(
            baseURL: "http://localhost:11434/v1", apiKey: "", session: MockURLProtocol.makeSession())
        XCTAssertEqual(models, ["inkling-2-mini", "qwen-plus"])
    }
}
