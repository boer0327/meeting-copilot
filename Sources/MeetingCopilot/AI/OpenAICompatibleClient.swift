import Foundation

/// Streaming client for any OpenAI-compatible Chat Completions API
/// (OpenAI, DeepSeek, Qwen, Gemini, Groq, OpenRouter, Mistral, Ollama, LM Studio…).
struct OpenAICompatibleClient: LLMClient {
    static let provider = "AI provider"

    let baseURL: String
    let apiKey: String
    var session: URLSession = .shared

    static func url(_ base: String, _ path: String) throws -> URL {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URL(string: trimmed), url.scheme == "https" || url.scheme == "http", url.host() != nil else {
            throw LLMError.invalidURL(trimmed)
        }
        // Accept a base URL pasted with the endpoint already on it.
        if url.path().hasSuffix("/chat/completions") {
            url = url.deletingLastPathComponent().deletingLastPathComponent()
        }
        return url.appending(path: path)
    }

    private static func request(_ url: URL, apiKey: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // Local servers (Ollama, LM Studio) need no key.
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
        return request
    }

    func stream(_ request: LLMRequest, onText: @escaping @Sendable (String) async -> Void) async throws -> LLMResult {
        guard !request.model.trimmingCharacters(in: .whitespaces).isEmpty else { throw LLMError.missingModel }

        // One user message; providers with automatic prefix caching (OpenAI, DeepSeek…) reuse the
        // unchanged transcript prefix between copilot refreshes.
        let model = request.model.trimmingCharacters(in: .whitespaces)
        // Reasoning models (o1, o3, o4-mini, gpt-5 series) require max_completion_tokens.
        let baseModel = (model.split(separator: "/").last.map(String.init) ?? model).lowercased()
        let isReasoningModel = baseModel.hasPrefix("o1") || baseModel.hasPrefix("o3") || baseModel.hasPrefix("o4")
            || baseModel.hasPrefix("gpt-5")
        var body: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": [
                ["role": "system", "content": request.system],
                ["role": "user", "content": request.blocks.joined(separator: "\n\n")],
            ],
        ]
        if isReasoningModel {
            body["max_completion_tokens"] = request.maxTokens
        } else {
            body["max_tokens"] = request.maxTokens
        }
        var urlRequest = Self.request(try Self.url(baseURL, "chat/completions"), apiKey: apiKey)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "accept")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await session.bytes(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw LLMError.http(provider: Self.provider, status: status, message: await SSE.errorMessage(from: bytes))
        }

        var result = LLMResult()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let payload = SSE.payload(line) else { continue }
            if payload == "[DONE]" { break }
            guard let event = SSE.json(payload) else { continue }

            if let error = event["error"] as? [String: Any] {
                throw LLMError.stream(provider: Self.provider, message: error["message"] as? String ?? "stream error")
            }
            guard let choice = (event["choices"] as? [[String: Any]])?.first else { continue }
            // Only the answer is shown; reasoning fields some providers stream (`reasoning_content`…) are ignored.
            if let delta = choice["delta"] as? [String: Any], let text = delta["content"] as? String, !text.isEmpty {
                await onText(text)
            }
            if choice["finish_reason"] as? String == "content_filter" { result.refused = true }
        }
        return result
    }

    /// The model IDs the server offers (`GET /models`), for the Settings picker.
    static func listModels(baseURL: String, apiKey: String, session: URLSession = .shared) async throws -> [String] {
        let request = Self.request(try url(baseURL, "models"), apiKey: apiKey)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (SSE.json(String(decoding: data, as: UTF8.self))?["error"] as? [String: Any])?["message"]
                as? String ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw LLMError.http(provider: provider, status: status, message: message)
        }
        let object = SSE.json(String(decoding: data, as: UTF8.self))
        let entries = (object?["data"] as? [[String: Any]]) ?? (object?["models"] as? [[String: Any]]) ?? []
        return entries.compactMap { $0["id"] as? String }.sorted()
    }
}
