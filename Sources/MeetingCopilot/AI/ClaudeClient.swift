import Foundation

/// Streaming client for the Claude Messages API (raw HTTPS + server-sent events;
/// there is no official Swift SDK).
struct ClaudeClient: LLMClient {
    static let provider = "Anthropic"
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"

    let apiKey: String
    var session: URLSession = .shared

    /// Models that accept server-side refusal fallbacks (`fallbacks: "default"`). Haiku has none.
    private static func supportsFallbacks(_ model: String) -> Bool {
        model.hasPrefix("claude-opus") || model.hasPrefix("claude-sonnet") || model.hasPrefix("claude-fable")
    }

    func stream(_ request: LLMRequest, onText: @escaping @Sendable (String) async -> Void) async throws -> LLMResult {
        guard !apiKey.isEmpty else { throw LLMError.missingKey(provider: Self.provider) }

        var content: [[String: Any]] = request.blocks.map { ["type": "text", "text": $0] }
        if let breakpoint = request.cacheBreakpoint, content.indices.contains(breakpoint) {
            // Cache the transcript so far; the next request extends this prefix.
            content[breakpoint]["cache_control"] = ["type": "ephemeral"]
        }
        var systemBlock: [String: Any] = ["type": "text", "text": request.system]
        if request.cacheSystem || request.cacheBreakpoint != nil {
            // Cache heavy context documents + system instructions alongside the transcript prefix.
            systemBlock["cache_control"] = ["type": "ephemeral"]
        }
        var body: [String: Any] = [
            "model": request.model,
            "max_tokens": request.maxTokens,
            "stream": true,
            "system": [systemBlock],
            "messages": [["role": "user", "content": content]],
            "output_config": ["effort": request.effort],
        ]
        var urlRequest = URLRequest(url: Self.endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 120
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if Self.supportsFallbacks(request.model) {
            // If a safety classifier declines, the API retries on Anthropic's recommended fallback model.
            body["fallbacks"] = "default"
            urlRequest.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await session.bytes(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw LLMError.http(provider: Self.provider, status: status, message: await SSE.errorMessage(from: bytes))
        }

        var result = LLMResult()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let payload = SSE.payload(line), let event = SSE.json(payload),
                  let type = event["type"] as? String
            else { continue }

            switch type {
            case "content_block_delta":
                // Only text is shown; thinking deltas (if any) are ignored.
                if let delta = event["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String {
                    await onText(text)
                }
            case "message_delta":
                if (event["delta"] as? [String: Any])?["stop_reason"] as? String == "refusal" {
                    result.refused = true
                }
            case "error":
                let message = (event["error"] as? [String: Any])?["message"] as? String ?? "stream error"
                throw LLMError.stream(provider: Self.provider, message: message)
            default:
                break
            }
        }
        return result
    }
}
