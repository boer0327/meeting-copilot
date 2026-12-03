import Foundation
import Observation
import PDFKit
import UniformTypeIdentifiers

/// One reference document imported into a meeting context pack (PDF, Markdown, or plain text).
struct ContextDocument: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var fileName: String
    var pageCount: Int?
    var text: String
    var isEnabled = true
    var addedAt = Date()

    var estimatedTokens: Int { max(1, text.count / 4) }
}

/// One reusable meeting-topic preset holding topic details, attached documents, and an optional distilled brief.
struct ContextPack: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var topic: String = ""
    var documents: [ContextDocument] = []
    var distilledBrief: String = ""
    var useDistilledBrief = false
}

/// Manages persistent company background, meeting topic packs, and PDF/text document extraction.
@MainActor
@Observable
final class ContextStore {
    enum ImportError: LocalizedError {
        case unreadable(String)
        case emptyPDF(String)
        case emptyFile(String)
        case unsupportedFormat(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "Couldn't read “\(name)”."
            case .emptyPDF(let name): "“\(name)” has no selectable text (it may be a scanned image PDF)."
            case .emptyFile(let name): "“\(name)” is empty."
            case .unsupportedFormat(let ext): "Unsupported file type “.\(ext)”. Export or convert to PDF, Markdown, or TXT."
            }
        }
    }

    private struct Snapshot: Codable {
        var companyBackground: String
        var packs: [ContextPack]
        var selectedPackID: UUID
    }

    nonisolated static let maxDocumentCharacters = 16_000
    nonisolated static let maxTranslationContextCharacters = 1_500
    nonisolated static let supportedTypes: [UTType] = {
        var types: [UTType] = [.pdf, .plainText]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        return types
    }()

    var companyBackground: String = "" { didSet { save() } }
    var packs: [ContextPack] { didSet { save() } }
    var selectedPackID: UUID { didSet { save() } }

    @ObservationIgnored private let storageURL: URL
    @ObservationIgnored private var isLoading = false

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? Self.defaultStorageURL()
        let defaultPack = ContextPack(name: "General Meeting")
        self.packs = [defaultPack]
        self.selectedPackID = defaultPack.id
        load()
    }

    var selectedPackIndex: Int {
        packs.firstIndex { $0.id == selectedPackID } ?? 0
    }

    var activePack: ContextPack {
        get { packs[selectedPackIndex] }
        set { packs[selectedPackIndex] = newValue }
    }

    var activeDocumentCount: Int {
        activePack.documents.filter(\.isEnabled).count
    }

    var hasContext: Bool {
        !companyBackground.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !activePack.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || activeDocumentCount > 0
            || !activePack.distilledBrief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Approximate token count of the context currently injected into copilot requests.
    var estimatedPromptTokens: Int {
        let count = promptContext().count
        return count == 0 ? 0 : max(1, count / 4)
    }

    // MARK: Pack management

    func addPack(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let pack = ContextPack(name: name.isEmpty ? "Meeting \(packs.count + 1)" : name)
        packs.append(pack)
        selectedPackID = pack.id
    }

    func deleteSelectedPack() {
        guard packs.count > 1 else {
            activePack.topic = ""
            activePack.documents = []
            activePack.distilledBrief = ""
            activePack.useDistilledBrief = false
            return
        }
        let idx = selectedPackIndex
        packs.remove(at: idx)
        selectedPackID = packs[min(idx, packs.count - 1)].id
    }

    // MARK: Document import

    func importFiles(from urls: [URL]) throws {
        for url in urls {
            let doc = try Self.extractDocument(from: url)
            activePack.documents.append(doc)
        }
    }

    func toggleDocument(_ id: UUID) {
        guard let idx = activePack.documents.firstIndex(where: { $0.id == id }) else { return }
        activePack.documents[idx].isEnabled.toggle()
    }

    func removeDocument(_ id: UUID) {
        activePack.documents.removeAll { $0.id == id }
    }

    /// Extracts text from PDF (via PDFKit) or UTF-8 text/Markdown files.
    static func extractDocument(from url: URL) throws -> ContextDocument {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()

        if ext == "pdf" {
            guard let pdf = PDFDocument(url: url) else { throw ImportError.unreadable(name) }
            var pages: [String] = []
            for i in 0..<pdf.pageCount {
                guard let raw = pdf.page(at: i)?.string else { continue }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    pages.append("[Page \(i + 1)]\n\(trimmed)")
                }
            }
            let combined = pages.joined(separator: "\n\n")
            guard !combined.isEmpty else { throw ImportError.emptyPDF(name) }
            return ContextDocument(fileName: name, pageCount: pdf.pageCount, text: combined)
        }

        if ext == "txt" || ext == "md" || ext == "markdown" || ext == "text" || ext.isEmpty {
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
                throw ImportError.unreadable(name)
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw ImportError.emptyFile(name) }
            return ContextDocument(fileName: name, pageCount: nil, text: trimmed)
        }

        throw ImportError.unsupportedFormat(ext)
    }

    // MARK: Prompt formatting

    /// Builds the full structured context injected into copilot requests.
    func promptContext(maxDocChars: Int = maxDocumentCharacters) -> String {
        var sections: [String] = []

        let company = companyBackground.trimmingCharacters(in: .whitespacesAndNewlines)
        if !company.isEmpty {
            sections.append("<company_background>\n\(company)\n</company_background>")
        }

        let pack = activePack
        let topic = pack.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !topic.isEmpty {
            sections.append("<meeting_topic>\n\(topic)\n</meeting_topic>")
        }

        let brief = pack.distilledBrief.trimmingCharacters(in: .whitespacesAndNewlines)
        if pack.useDistilledBrief && !brief.isEmpty {
            sections.append("<distilled_brief>\n\(brief)\n</distilled_brief>")
        } else {
            let docText = formattedDocuments(pack.documents.filter(\.isEnabled), maxChars: maxDocChars)
            if !docText.isEmpty {
                sections.append("<reference_documents>\n\(docText)\n</reference_documents>")
            }
        }

        return sections.joined(separator: "\n\n")
    }

    /// Raw text of enabled documents for the distillation request.
    func rawDocumentsForDistillation(maxChars: Int = 48_000) -> String {
        formattedDocuments(activePack.documents.filter(\.isEnabled), maxChars: maxChars)
    }

    /// Short background summary for latency-sensitive sentence translation.
    func compactTranslationContext() -> String {
        var parts: [String] = []
        let company = companyBackground.trimmingCharacters(in: .whitespacesAndNewlines)
        if !company.isEmpty { parts.append("Company: \(company)") }
        let topic = activePack.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !topic.isEmpty { parts.append("Topic: \(topic)") }
        let brief = activePack.distilledBrief.trimmingCharacters(in: .whitespacesAndNewlines)
        if !brief.isEmpty { parts.append(brief) }
        let joined = parts.joined(separator: "\n")
        if joined.count <= Self.maxTranslationContextCharacters { return joined }
        return String(joined.prefix(Self.maxTranslationContextCharacters)) + "…"
    }

    private func formattedDocuments(_ docs: [ContextDocument], maxChars: Int) -> String {
        guard !docs.isEmpty else { return "" }
        var remaining = maxChars
        var blocks: [String] = []
        for doc in docs where remaining > 0 {
            let header = "## \(doc.fileName)\n"
            let bodyBudget = max(0, remaining - header.count)
            guard bodyBudget > 0 else { break }
            if doc.text.count <= bodyBudget {
                blocks.append(header + doc.text)
                remaining -= header.count + doc.text.count + 2
            } else {
                blocks.append(header + String(doc.text.prefix(bodyBudget)) + "\n[…truncated to fit context budget]")
                remaining = 0
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    // MARK: Distillation parsing & glossary merge

    nonisolated static func parseDistillOutput(_ output: String) -> (brief: String, glossary: String) {
        let brief = extractTag("brief", from: output) ?? output.trimmingCharacters(in: .whitespacesAndNewlines)
        let glossary = extractTag("glossary", from: output) ?? ""
        return (brief, glossary)
    }

    nonisolated static func mergeGlossary(existing: String, additions: String) -> String {
        let existingLines = existing.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var seenKeys = Set(existingLines.map { line in
            (line.split(separator: "=", maxSplits: 1).first.map(String.init) ?? line)
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
        })
        var merged = existingLines
        for raw in additions.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line.contains("=") else { continue }
            let key = (line.split(separator: "=", maxSplits: 1).first.map(String.init) ?? line)
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            if !key.isEmpty && seenKeys.insert(key).inserted {
                merged.append(line)
            }
        }
        return merged.joined(separator: "\n")
    }

    nonisolated private static func extractTag(_ tag: String, from text: String) -> String? {
        let open = "<\(tag)>"
        let close = "</\(tag)>"
        guard let start = text.range(of: open)?.upperBound,
              let end = text.range(of: close, range: start..<text.endIndex)?.lowerBound
        else { return nil }
        return text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Persistence

    private static func defaultStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL.temporaryDirectory
        return base.appending(path: "MeetingCopilot/context.json")
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              !snapshot.packs.isEmpty
        else { return }
        isLoading = true
        defer { isLoading = false }
        companyBackground = snapshot.companyBackground
        packs = snapshot.packs
        selectedPackID = snapshot.packs.contains(where: { $0.id == snapshot.selectedPackID })
            ? snapshot.selectedPackID
            : snapshot.packs[0].id
    }

    private func save() {
        guard !isLoading else { return }
        let snapshot = Snapshot(companyBackground: companyBackground, packs: packs, selectedPackID: selectedPackID)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: storageURL, options: .atomic)
    }
}
