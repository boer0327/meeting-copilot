import Foundation
import XCTest
@testable import MeetingCopilotCore

@MainActor
final class MeetingContextTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = try TestFixtures.makeTempDirectory()
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testPDFAndMarkdownExtraction() throws {
        let pdfURL = tempDir.appending(path: "brief.pdf")
        try TestFixtures.writePDF(pages: ["Acme Corp Overview", "Q1 Revenue Target $5M"], to: pdfURL)

        let mdURL = tempDir.appending(path: "agenda.md")
        try "# Agenda\n1. Timeline\n2. Pricing".write(to: mdURL, atomically: true, encoding: .utf8)

        let emptyPDF = tempDir.appending(path: "empty.pdf")
        try TestFixtures.writePDF(pages: [""], to: emptyPDF)

        let unsupported = tempDir.appending(path: "deck.docx")
        try Data("fake".utf8).write(to: unsupported)

        let pdfDoc = try ContextStore.extractDocument(from: pdfURL)
        XCTAssertEqual(pdfDoc.fileName, "brief.pdf")
        XCTAssertEqual(pdfDoc.pageCount, 2)
        XCTAssertTrue(pdfDoc.text.contains("[Page 1]"))
        XCTAssertTrue(pdfDoc.text.contains("Acme Corp Overview"))
        XCTAssertTrue(pdfDoc.text.contains("[Page 2]"))
        XCTAssertTrue(pdfDoc.text.contains("Q1 Revenue Target $5M"))

        let mdDoc = try ContextStore.extractDocument(from: mdURL)
        XCTAssertNil(mdDoc.pageCount)
        XCTAssertTrue(mdDoc.text.contains("1. Timeline"))

        XCTAssertThrowsError(try ContextStore.extractDocument(from: emptyPDF))
        XCTAssertThrowsError(try ContextStore.extractDocument(from: unsupported))
    }

    func testContextStorePersistencePacksAndPromptFormatting() throws {
        let storage = tempDir.appending(path: "context.json")
        let store = ContextStore(storageURL: storage)
        XCTAssertFalse(store.hasContext)

        store.companyBackground = "Acme Cloud builds distributed SQL databases."
        store.addPack(named: "Enterprise Pitch")
        store.activePack.topic = "Close annual contract with CTO."

        let docURL = tempDir.appending(path: "pricing.txt")
        try String(repeating: "Tier A $100/seat. ", count: 20).write(to: docURL, atomically: true, encoding: .utf8)
        try store.importFiles(from: [docURL])

        XCTAssertTrue(store.hasContext)
        XCTAssertEqual(store.activeDocumentCount, 1)
        XCTAssertGreaterThan(store.estimatedPromptTokens, 10)

        let fullPrompt = store.promptContext(maxDocChars: 80)
        XCTAssertTrue(fullPrompt.contains("<company_background>"))
        XCTAssertTrue(fullPrompt.contains("<meeting_topic>"))
        XCTAssertTrue(fullPrompt.contains("<reference_documents>"))
        XCTAssertTrue(fullPrompt.contains("truncated"))

        // Brief mode overrides raw documents
        store.activePack.distilledBrief = "• Tier A is $100/seat."
        store.activePack.useDistilledBrief = true
        let briefPrompt = store.promptContext()
        XCTAssertTrue(briefPrompt.contains("<distilled_brief>"))
        XCTAssertFalse(briefPrompt.contains("<reference_documents>"))

        // Toggle document off
        let docID = try XCTUnwrap(store.activePack.documents.first?.id)
        store.toggleDocument(docID)
        XCTAssertEqual(store.activeDocumentCount, 0)

        // Reload from disk verifies persistence
        let reloaded = ContextStore(storageURL: storage)
        XCTAssertEqual(reloaded.companyBackground, store.companyBackground)
        XCTAssertEqual(reloaded.packs.count, 2)
        XCTAssertEqual(reloaded.activePack.name, "Enterprise Pitch")
        XCTAssertEqual(reloaded.activePack.documents.count, 1)

        reloaded.deleteSelectedPack()
        XCTAssertEqual(reloaded.packs.count, 1)
    }

    func testCompactTranslationContextTruncation() {
        let storage = tempDir.appending(path: "context.json")
        let store = ContextStore(storageURL: storage)
        store.companyBackground = String(repeating: "A", count: 2_000)
        let compact = store.compactTranslationContext()
        XCTAssertLessThanOrEqual(compact.count, ContextStore.maxTranslationContextCharacters + 1)
        XCTAssertTrue(compact.hasSuffix("…"))
    }

    func testDistillParsingAndGlossaryMerge() {
        let raw = """
        <brief>
        • Cloud database vendor
        • Focus on SLA 99.99%
        </brief>

        <glossary>
        SLA = 服务等级协议
        Distributed SQL = 分布式 SQL
        invalid line without equals
        </glossary>
        """
        let parsed = ContextStore.parseDistillOutput(raw)
        XCTAssertTrue(parsed.brief.contains("Cloud database vendor"))
        XCTAssertTrue(parsed.glossary.contains("SLA = 服务等级协议"))

        let merged = ContextStore.mergeGlossary(
            existing: "sla = 服务级别协议\nLatency = 延迟",
            additions: parsed.glossary)
        let lines = merged.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines.contains("sla = 服务级别协议"))
        XCTAssertTrue(lines.contains("Latency = 延迟"))
        XCTAssertTrue(lines.contains("Distributed SQL = 分布式 SQL"))
    }
}
