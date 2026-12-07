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

    /// The default reader language: Simplified Chinese (this app's primary use case).
    static let defaultCode = "zh-Hans"

    static var defaultLanguage: ReaderLanguage {
        all.first { $0.code == defaultCode } ?? all[0]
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

/// One private question the user asked the copilot during the meeting, with its answer.
/// The answer streams in, so exchanges live in an array the session can append to.
struct QAExchange: Identifiable {
    let id = UUID()
    let question: String
    var answer = ""
    let time: Date
}

/// One-tap reply stances for the copilot panel. Each turns into a private question with a
/// ready-made instruction, so the user can shape the suggested reply without typing.
enum ReplyIntent: String, CaseIterable, Identifiable {
    case agree, pushBack, clarify, buyTime

    var id: String { rawValue }

    var title: String {
        switch self {
        case .agree: "Agree"
        case .pushBack: "Push back"
        case .clarify: "Ask to clarify"
        case .buyTime: "Buy time"
        }
    }

    var instruction: String {
        switch self {
        case .agree: """
            Draft a short reply that agrees with what they just said, adding one concrete supporting \
            point from the transcript.
            """
        case .pushBack: """
            Draft a short, respectful reply that pushes back on their last point, with one specific \
            reason or counterexample from the transcript.
            """
        case .clarify: """
            Draft one or two sharp questions asking them to clarify something ambiguous or incomplete \
            in their last point.
            """
        case .buyTime: """
            Draft a short reply that buys time without committing — for example asking for details in \
            writing or promising a follow-up — while staying polite and specific.
            """
        }
    }
}
