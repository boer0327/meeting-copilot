import AppKit
import Foundation
import PDFKit
import Synchronization
import XCTest
@testable import MeetingCopilotCore

final class StreamCollector: @unchecked Sendable {
    private let buffer = Mutex("")

    func append(_ chunk: String) {
        buffer.withLock { $0 += chunk }
    }

    var value: String {
        buffer.withLock { $0 }
    }
}

final class MockLLMClient: LLMClient, @unchecked Sendable {
    struct Step: Sendable {
        var chunks: [String] = []
        var refused = false
        var error: Error?
        var delayMillis: UInt64 = 0
    }

    private let state = Mutex<(requests: [LLMRequest], steps: [Step])>(([], []))
    /// Tracks how many streams overlap, to assert throttling.
    private let inflight = Mutex<(current: Int, peak: Int)>((0, 0))

    var peakConcurrentStreams: Int { inflight.withLock { $0.peak } }

    init(steps: [Step] = []) {
        state.withLock { $0.steps = steps }
    }

    func enqueue(_ step: Step) {
        state.withLock { $0.steps.append(step) }
    }

    var requests: [LLMRequest] {
        state.withLock { $0.requests }
    }

    func stream(_ request: LLMRequest, onText: @escaping @Sendable (String) async -> Void) async throws -> LLMResult {
        inflight.withLock {
            $0.current += 1
            $0.peak = max($0.peak, $0.current)
        }
        defer { inflight.withLock { $0.current -= 1 } }
        let step: Step = state.withLock { s in
            s.requests.append(request)
            return s.steps.isEmpty ? Step(chunks: ["ok"]) : s.steps.removeFirst()
        }
        if step.delayMillis > 0 {
            try await Task.sleep(for: .milliseconds(step.delayMillis))
        }
        try Task.checkCancellation()
        if let error = step.error {
            throw error
        }
        for chunk in step.chunks {
            try Task.checkCancellation()
            await onText(chunk)
        }
        return LLMResult(refused: step.refused)
    }
}

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handlerStore = Mutex<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)

    static func setHandler(_ handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        handlerStore.withLock { $0 = handler }
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handlerStore.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

enum TestFixtures {
    static func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "MeetingCopilotTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    static func makeIsolatedSettings() -> (AppSettings, UserDefaults, String) {
        let suite = "MeetingCopilotTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = AppSettings(defaults: defaults, persistKeysToKeychain: false)
        return (settings, defaults, suite)
    }

    static func writePDF(pages: [String], to url: URL) throws {
        let doc = PDFDocument()
        for (index, text) in pages.enumerated() {
            let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            let data = NSMutableData()
            var mediaBox = bounds
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
            else {
                throw NSError(domain: "TestFixtures", code: 1)
            }
            ctx.beginPDFPage(nil)
            if !text.isEmpty {
                let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsCtx
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 14)
                ]
                NSString(string: text).draw(in: CGRect(x: 40, y: 40, width: 520, height: 700), withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
            ctx.endPDFPage()
            ctx.closePDF()

            if let singlePageDoc = PDFDocument(data: data as Data), let page = singlePageDoc.page(at: 0) {
                doc.insert(page, at: index)
            }
        }
        guard doc.write(to: url) else {
            throw NSError(domain: "TestFixtures", code: 2)
        }
    }

    static func bodyData(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    /// Loads live LLM test config from process env or an untracked `.env.test` file in the repo root.
    static func loadLocalLLMConfig() -> (baseURL: String, model: String, apiKey: String)? {
        var env = ProcessInfo.processInfo.environment
        let repoRoot = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let envFile = repoRoot.appending(path: ".env.test")
        if let raw = try? String(contentsOf: envFile, encoding: .utf8) {
            for line in raw.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                let parts = trimmed.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = String(parts[0]).trimmingCharacters(in: .whitespaces)
                let val = String(parts[1]).trimmingCharacters(in: .whitespaces)
                if env[key] == nil || env[key]?.isEmpty == true {
                    env[key] = val
                }
            }
        }
        guard let baseURL = env["MEETING_TEST_BASE_URL"], !baseURL.isEmpty,
              let model = env["MEETING_TEST_MODEL"], !model.isEmpty
        else { return nil }
        return (baseURL, model, env["MEETING_TEST_API_KEY"] ?? "")
    }
}
