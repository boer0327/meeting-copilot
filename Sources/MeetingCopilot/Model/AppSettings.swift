import Foundation
import Observation
import Security

enum AIProvider: String, CaseIterable, Identifiable {
    case anthropic
    case openAICompatible
    var id: String { rawValue }
    var name: String { self == .anthropic ? "Claude (Anthropic)" : "OpenAI-compatible" }
}

/// Well-known OpenAI-compatible endpoints. Any other server works through a custom base URL.
struct OpenAIPreset: Identifiable, Hashable {
    var name: String
    var baseURL: String
    var id: String { baseURL }

    static let all: [OpenAIPreset] = [
        OpenAIPreset(name: "OpenAI", baseURL: "https://api.openai.com/v1"),
        OpenAIPreset(name: "DeepSeek", baseURL: "https://api.deepseek.com/v1"),
        OpenAIPreset(name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai"),
        OpenAIPreset(name: "Alibaba Qwen (international)", baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"),
        OpenAIPreset(name: "Alibaba Qwen (China)", baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1"),
        OpenAIPreset(name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1"),
        OpenAIPreset(name: "Groq", baseURL: "https://api.groq.com/openai/v1"),
        OpenAIPreset(name: "Mistral", baseURL: "https://api.mistral.ai/v1"),
        OpenAIPreset(name: "Together AI", baseURL: "https://api.together.xyz/v1"),
        OpenAIPreset(name: "Ollama (on this Mac)", baseURL: "http://localhost:11434/v1"),
        OpenAIPreset(name: "LM Studio (on this Mac)", baseURL: "http://localhost:1234/v1"),
    ]
}

/// User preferences, persisted in UserDefaults (and API keys in the Keychain).
@MainActor
@Observable
public final class AppSettings {
    private let defaults: UserDefaults
    private let persistKeysToKeychain: Bool

    /// The language people speak in the meeting (on-device speech recognition locale).
    var spokenLocaleID: String { didSet { defaults.set(spokenLocaleID, forKey: "spokenLocaleID") } }
    /// The language the user speaks into the microphone. "" = same as `spokenLocaleID`.
    var mySpokenLocaleID: String { didSet { defaults.set(mySpokenLocaleID, forKey: "mySpokenLocaleID") } }
    /// The effective locale the user speaks (falls back to the meeting's language).
    var effectiveMySpokenLocaleID: String { mySpokenLocaleID.isEmpty ? spokenLocaleID : mySpokenLocaleID }
    /// The language the user reads: translations and copilot notes are written in it.
    var readerLanguageCode: String { didSet { defaults.set(readerLanguageCode, forKey: "readerLanguageCode") } }
    var translateEnabled: Bool { didSet { defaults.set(translateEnabled, forKey: "translateEnabled") } }
    var micEnabled: Bool { didSet { defaults.set(micEnabled, forKey: "micEnabled") } }
    /// "" = all system audio.
    var meetingAppBundleID: String { didSet { defaults.set(meetingAppBundleID, forKey: "meetingAppBundleID") } }
    var assistantAuto: Bool { didSet { defaults.set(assistantAuto, forKey: "assistantAuto") } }
    /// Seconds between automatic copilot refreshes (only when something new was said).
    var assistantInterval: Double { didSet { defaults.set(assistantInterval, forKey: "assistantInterval") } }
    var meetingNotes: String { didSet { defaults.set(meetingNotes, forKey: "meetingNotes") } }
    /// Glossary / terminology to keep consistent in translations (one term per line).
    var glossary: String { didSet { defaults.set(glossary, forKey: "glossary") } }
    /// Which side(s) get translated.
    var translateScope: TranslateScope { didSet { defaults.set(translateScope.rawValue, forKey: "translateScope") } }
    /// Hide the window from screen sharing (Zoom/Teams/Meet).
    var hideDuringScreenShare: Bool { didSet { defaults.set(hideDuringScreenShare, forKey: "hideDuringScreenShare") } }
    /// Keep the last meeting's transcript on disk (local only) so it can be restored after a restart.
    var persistSession: Bool { didSet { defaults.set(persistSession, forKey: "persistSession") } }
    public var alwaysOnTop: Bool { didSet { defaults.set(alwaysOnTop, forKey: "alwaysOnTop") } }
    /// Point size of the transcript, translations and copilot text.
    public var textSize: Double { didSet { defaults.set(textSize, forKey: "textSize") } }
    public static let textSizes: ClosedRange<Double> = 12...40
    public static let defaultTextSize: Double = 18

    public func adjustTextSize(by step: Double) {
        textSize = min(max(textSize + step, Self.textSizes.lowerBound), Self.textSizes.upperBound)
    }

    // MARK: AI provider

    var provider: AIProvider { didSet { defaults.set(provider.rawValue, forKey: "provider") } }

    // Claude
    var translationModel: String { didSet { defaults.set(translationModel, forKey: "translationModel") } }
    var assistantModel: String { didSet { defaults.set(assistantModel, forKey: "assistantModel") } }
    var anthropicKey: String {
        didSet {
            if persistKeysToKeychain { Keychain.save(anthropicKey, account: Keychain.anthropic) }
        }
    }

    // OpenAI-compatible
    var openAIBaseURL: String {
        didSet {
            defaults.set(openAIBaseURL, forKey: "openAIBaseURL")
            guard persistKeysToKeychain else { return }
            // Each server keeps its own key: switching back to a provider brings its key back.
            let key = Keychain.load(account: Keychain.openAI(openAIBaseURL)) ?? ""
            if key != openAIKey { openAIKey = key }
        }
    }
    var openAIKey: String {
        didSet {
            if persistKeysToKeychain { Keychain.save(openAIKey, account: Keychain.openAI(openAIBaseURL)) }
        }
    }
    var openAITranslationModel: String { didSet { defaults.set(openAITranslationModel, forKey: "openAITranslationModel") } }
    var openAIAssistantModel: String { didSet { defaults.set(openAIAssistantModel, forKey: "openAIAssistantModel") } }

    public convenience init() {
        self.init(defaults: .standard, persistKeysToKeychain: true)
    }

    init(defaults: UserDefaults, persistKeysToKeychain: Bool) {
        self.defaults = defaults
        self.persistKeysToKeychain = persistKeysToKeychain
        let d = defaults
        spokenLocaleID = d.string(forKey: "spokenLocaleID") ?? Locale.current.identifier(.bcp47)
        mySpokenLocaleID = d.string(forKey: "mySpokenLocaleID") ?? ""
        // Default to Simplified Chinese: this app's primary use is translating meetings into Chinese,
        // regardless of the Mac's UI language.
        readerLanguageCode = d.string(forKey: "readerLanguageCode") ?? ReaderLanguage.defaultCode
        translateEnabled = d.object(forKey: "translateEnabled") as? Bool ?? true
        micEnabled = d.object(forKey: "micEnabled") as? Bool ?? true
        meetingAppBundleID = d.string(forKey: "meetingAppBundleID") ?? ""
        assistantAuto = d.object(forKey: "assistantAuto") as? Bool ?? true
        assistantInterval = d.object(forKey: "assistantInterval") as? Double ?? 20
        meetingNotes = d.string(forKey: "meetingNotes") ?? ""
        glossary = d.string(forKey: "glossary") ?? ""
        translateScope = TranslateScope(rawValue: d.string(forKey: "translateScope") ?? "") ?? .both
        hideDuringScreenShare = d.object(forKey: "hideDuringScreenShare") as? Bool ?? true
        persistSession = d.object(forKey: "persistSession") as? Bool ?? true
        alwaysOnTop = d.object(forKey: "alwaysOnTop") as? Bool ?? false
        textSize = d.object(forKey: "textSize") as? Double ?? Self.defaultTextSize

        provider = AIProvider(rawValue: d.string(forKey: "provider") ?? "") ?? .anthropic
        translationModel = d.string(forKey: "translationModel") ?? "claude-haiku-5-5"
        assistantModel = d.string(forKey: "assistantModel") ?? "claude-opus-5-5"
        if persistKeysToKeychain {
            anthropicKey = Keychain.load(account: Keychain.anthropic)
                ?? ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? ""
        } else {
            anthropicKey = ""
        }

        let baseURL = d.string(forKey: "openAIBaseURL") ?? OpenAIPreset.all[0].baseURL
        openAIBaseURL = baseURL
        openAIKey = persistKeysToKeychain ? (Keychain.load(account: Keychain.openAI(baseURL)) ?? "") : ""
        openAITranslationModel = d.string(forKey: "openAITranslationModel") ?? ""
        openAIAssistantModel = d.string(forKey: "openAIAssistantModel") ?? ""
    }

    var readerLanguage: ReaderLanguage {
        ReaderLanguage.all.first { $0.code == readerLanguageCode } ?? ReaderLanguage.all[0]
    }

    var meetingApp: MeetingApp? {
        MeetingApp.known.first { $0.bundleID == meetingAppBundleID }
    }

    // MARK: What the session uses

    var client: any LLMClient {
        switch provider {
        case .anthropic: ClaudeClient(apiKey: anthropicKey)
        case .openAICompatible: OpenAICompatibleClient(baseURL: openAIBaseURL, apiKey: openAIKey)
        }
    }

    var activeTranslationModel: String {
        provider == .anthropic ? translationModel : openAITranslationModel
    }

    /// The copilot model; with an OpenAI-compatible server, falls back to the translation model when left empty.
    var activeAssistantModel: String {
        guard provider == .openAICompatible else { return assistantModel }
        let model = openAIAssistantModel.trimmingCharacters(in: .whitespaces)
        return model.isEmpty ? openAITranslationModel : model
    }

    /// Why requests can't be made yet, if anything is missing.
    var setupProblem: String? {
        switch provider {
        case .anthropic:
            return anthropicKey.isEmpty ? LLMError.missingKey(provider: ClaudeClient.provider).localizedDescription : nil
        case .openAICompatible:
            do {
                _ = try OpenAICompatibleClient.url(openAIBaseURL, "chat/completions")
            } catch {
                return error.localizedDescription
            }
            if openAITranslationModel.trimmingCharacters(in: .whitespaces).isEmpty {
                return LLMError.missingModel.localizedDescription
            }
            if isCloudEndpoint && openAIKey.trimmingCharacters(in: .whitespaces).isEmpty {
                return LLMError.missingKey(provider: OpenAICompatibleClient.provider).localizedDescription
            }
            return nil
        }
    }

    /// True for non-local endpoints (localhost and private LAN servers like Ollama/LM Studio need no key).
    var isCloudEndpoint: Bool {
        guard let host = URL(string: openAIBaseURL)?.host()?.lowercased() else { return true }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return false
        }
        return !Self.isPrivateIPv4(host)
    }

    private static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        return false
    }

    var providerSummary: String {
        switch provider {
        case .anthropic: return "Claude"
        case .openAICompatible:
            let host = URL(string: openAIBaseURL)?.host() ?? openAIBaseURL
            let preset = OpenAIPreset.all.first { $0.baseURL == openAIBaseURL }?.name ?? host
            return "\(preset) · \(activeTranslationModel)"
        }
    }
}

/// Stores API keys as generic passwords in the login Keychain.
enum Keychain {
    private static let service = "MeetingCopilot"
    static let anthropic = "anthropic-api-key"

    /// One key per OpenAI-compatible server, keyed by host (and port, for local servers).
    static func openAI(_ baseURL: String) -> String {
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespaces)), let host = url.host() else {
            return "openai:\(baseURL)"
        }
        return "openai:\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load(account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    static func save(_ key: String, account: String) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        SecItemDelete(query(account) as CFDictionary)
        guard !key.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
}
