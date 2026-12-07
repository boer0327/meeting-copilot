import Foundation

/// One persistable meeting phrase.
struct SavedSegment: Codable {
    var speaker: String
    var text: String
    var time: Date
    var translation: String
}

/// One persistable private Q&A exchange.
struct SavedQuestion: Codable {
    var question: String
    var answer: String
    var time: Date
}

/// Everything worth keeping from a meeting: the transcript with translations, the private
/// Q&A, the latest copilot notes, and any rolling summary of a long meeting.
struct SessionSnapshot: Codable {
    var savedAt: Date
    var segments: [SavedSegment]
    var qaHistory: [SavedQuestion]
    var assistantText: String
    var rollingSummary: String
    var postMeetingSummary: String?
}

/// Keeps the most recent meeting as a single local JSON file so it survives a restart.
/// The file lives in Application Support; it is never uploaded anywhere.
struct SessionStore {
    let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "MeetingCopilot", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            self.fileURL = base.appending(path: "last-meeting.json")
        }
    }

    func save(_ snapshot: SessionSnapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    /// Returns nil when there is no saved meeting or the file is unreadable/corrupt.
    func load() -> SessionSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SessionSnapshot.self, from: data)
    }

    func delete() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}