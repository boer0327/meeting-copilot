import Foundation

/// One streamed request, independent of the provider.
struct LLMRequest: Sendable {
    var model: String
    var system: String
    /// The user message, in parts. Providers that support it cache the prefix up to `cacheBreakpoint`.
    var blocks: [String]
    /// Index of the last block of the stable, append-only prefix (the transcript so far).
    var cacheBreakpoint: Int?
    /// Whether to cache the `system` prompt (used when large context docs or running transcripts are attached).
    var cacheSystem: Bool = false
    /// Reasoning effort ("low", "medium"…). Used by Claude only; other providers keep their own default.
    var effort: String
    var maxTokens: Int
}

struct LLMResult: Sendable {
    /// The provider's safety system declined (Claude `refusal`, OpenAI `content_filter`).
    var refused = false
}

protocol LLMClient: Sendable {
    func stream(_ request: LLMRequest, onText: @escaping @Sendable (String) async -> Void) async throws -> LLMResult
}

enum LLMError: LocalizedError {
    case missingKey(provider: String)
    case missingModel
    case invalidURL(String)
    case http(provider: String, status: Int, message: String)
    case stream(provider: String, message: String)

    var errorDescription: String? {
        switch self {
        case .missingKey(let provider): "Add your \(provider) API key in Settings (⌘,)."
        case .missingModel: "Choose a model name in Settings (⌘,)."
        case .invalidURL(let url): "The API base URL “\(url)” isn't valid. Check it in Settings (⌘,)."
        case .http(let provider, 401, _): "The \(provider) API key was rejected. Check it in Settings (⌘,)."
        case .http(let provider, let status, let message): "\(provider) API error \(status): \(message)"
        case .stream(let provider, let message): "\(provider) API error: \(message)"
        }
    }
}

/// Server-sent events helpers shared by both clients.
enum SSE {
    /// The JSON payload of a `data:` line, or nil for other lines.
    static func payload(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        return line.dropFirst(5).trimmingCharacters(in: .whitespaces)
    }

    static func json(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Reads a non-200 response body and pulls out the error message.
    static func errorMessage(from bytes: URLSession.AsyncBytes) async -> String {
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > 20_000 { break }
            }
        } catch {}
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
                return message
            }
            if let message = object["error"] as? String { return message }
            if let message = object["message"] as? String { return message }
        }
        let text = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "no details" : text
    }
}
