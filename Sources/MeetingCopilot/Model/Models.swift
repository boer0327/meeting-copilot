import Foundation

public enum Speaker: String, Sendable {
    case me, them
    var label: String { self == .me ? "Me" : "Them" }
}

public struct Segment: Identifiable, Sendable {
    enum TranslationState: Sendable { case none, pending, done, failed }

    public let id = UUID()
    let speaker: Speaker
    var text: String
    let time: Date
    var translation = ""
    var translationState = TranslationState.none
}

struct ReaderLanguage: Hashable, Identifiable {
    var code: String
    var name: String
    var id: String { code }

    static let all: [ReaderLanguage] = [
        ("en", "English"), ("zh-Hans", "Chinese (Simplified)"), ("zh-Hant", "Chinese (Traditional)"),
        ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("ja", "Japanese"), ("ko", "Korean"),
        ("pt", "Portuguese"), ("it", "Italian"), ("ru", "Russian"), ("ar", "Arabic"), ("hi", "Hindi"),
        ("nl", "Dutch"), ("pl", "Polish"), ("tr", "Turkish"), ("uk", "Ukrainian"), ("vi", "Vietnamese"),
        ("th", "Thai"), ("id", "Indonesian"), ("sv", "Swedish"),
    ].map { ReaderLanguage(code: $0.0, name: $0.1) }

    /// The entry matching the Mac's preferred language, else English.
    static var systemDefault: ReaderLanguage {
        let preferred = Locale.preferredLanguages.first ?? "en"
        return all.first { preferred.hasPrefix($0.code) }
            ?? all.first { preferred.hasPrefix(String($0.code.prefix(2))) }
            ?? all[0]
    }
}

struct ClaudeModel: Hashable, Identifiable {
    var id: String
    var name: String

    static let all: [ClaudeModel] = [
        ClaudeModel(id: "claude-opus-5-5", name: "Claude Opus 5.5 — best quality"),
        ClaudeModel(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5 — faster"),
        ClaudeModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5 — fastest, cheapest"),
    ]
}

extension Locale {
    /// e.g. "English (United States)", for prompts.
    var englishName: String {
        Locale(identifier: "en").localizedString(forIdentifier: identifier) ?? identifier
    }

    /// e.g. "English (United States)" in the Mac's own language, for menus.
    var displayName: String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }
}

/// Which side(s) of the conversation get translated.
enum TranslateScope: String, CaseIterable, Identifiable {
    case both
    case themOnly
    var id: String { rawValue }
    var name: String { self == .both ? "Them and Me" : "Them only" }
}
