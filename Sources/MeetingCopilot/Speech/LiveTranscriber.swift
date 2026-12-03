@preconcurrency import AVFoundation
import Speech
import Synchronization

/// Live, on-device transcription of one audio stream with SpeechAnalyzer + SpeechTranscriber.
/// Emits volatile (in-progress) text as words arrive, then the final text for each phrase.
final class LiveTranscriber: @unchecked Sendable {
    enum Event: Sendable {
        case volatile(String)
        case final(String)
        case error(String)
    }

    enum Failure: LocalizedError {
        case unsupported(Locale)
        case noAudioFormat(Locale)
        var errorDescription: String? {
            switch self {
            case .unsupported(let locale):
                "On-device speech recognition doesn't support \(locale.identifier) on this Mac."
            case .noAudioFormat(let locale):
                "No audio format is available to transcribe \(locale.identifier)."
            }
        }
    }

    let events: AsyncStream<Event>
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let converter: BufferConverter
    private let collecting: Task<Void, Never>

    private init(
        analyzer: SpeechAnalyzer, input: AsyncStream<AnalyzerInput>.Continuation,
        converter: BufferConverter, events: AsyncStream<Event>, collecting: Task<Void, Never>
    ) {
        self.analyzer = analyzer
        self.input = input
        self.converter = converter
        self.events = events
        self.collecting = collecting
    }

    static func module(for locale: Locale) -> SpeechTranscriber {
        // volatileResults: words appear as they're spoken. fastResults: lower latency finals.
        SpeechTranscriber(
            locale: locale, transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    /// Downloads the on-device speech model for `locale` if it isn't installed yet.
    static func ensureModel(for locale: Locale, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Locale {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw Failure.unsupported(locale)
        }
        let module = module(for: supported)
        if await AssetInventory.status(forModules: [module]) != .installed,
           let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            let observation = progress.map { report in
                request.progress.observe(\.fractionCompleted) { p, _ in report(p.fractionCompleted) }
            }
            try await request.downloadAndInstall()
            observation?.invalidate()
        }
        return supported
    }

    static func start(locale: Locale) async throws -> LiveTranscriber {
        let transcriber = module(for: locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure.noAudioFormat(locale)
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)

        let (input, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let (events, emit) = AsyncStream<Event>.makeStream()
        let collecting = Task {
            defer { emit.finish() }
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if result.isFinal {
                        emit.yield(.volatile(""))
                        if !text.isEmpty { emit.yield(.final(text)) }
                    } else {
                        emit.yield(.volatile(text))
                    }
                }
            } catch {
                emit.yield(.error(error.localizedDescription))
            }
        }
        do {
            try await analyzer.start(inputSequence: input)
        } catch {
            continuation.finish()
            await analyzer.cancelAndFinishNow()
            collecting.cancel()
            throw error
        }
        return LiveTranscriber(
            analyzer: analyzer, input: continuation, converter: BufferConverter(output: format),
            events: events, collecting: collecting)
    }

    /// Feeds captured audio in any format; it is converted to the analyzer's format here.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converted = converter.convert(buffer) else { return }
        input.yield(AnalyzerInput(buffer: converted))
    }

    func finish() async {
        input.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await collecting.value
    }
}

/// Converts capture buffers (e.g. 48 kHz stereo float) to the speech analyzer's format (e.g. 16 kHz mono).
/// Rebuilds itself when the input format changes (new output device, AirPods…).
final class BufferConverter: @unchecked Sendable {
    private let output: AVAudioFormat
    private let state = Mutex<(converter: AVAudioConverter?, input: AVAudioFormat?)>((nil, nil))

    init(output: AVAudioFormat) {
        self.output = output
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        state.withLock { state in
            if state.input != buffer.format {
                state.converter = AVAudioConverter(from: buffer.format, to: output)
                state.converter?.downmix = true
                state.converter?.primeMethod = .none
                state.input = buffer.format
            }
            guard let converter = state.converter else { return nil }
            let ratio = output.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
            var consumed = false
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                if consumed {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                inputStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, out.frameLength > 0 else { return nil }
            return out
        }
    }
}

/// Peak-ish loudness of the last buffer, for the level meters (0…1).
final class LevelMeter: @unchecked Sendable {
    private let value = Mutex<Float>(0)

    var level: Float { value.withLock { $0 } }

    func measure(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let frames = Int(buffer.frameLength)
        var sum: Float = 0
        let samples = data[0]
        let stride = buffer.stride
        for i in 0..<frames {
            let s = samples[i * stride]
            sum += s * s
        }
        let rms = (sum / Float(frames)).squareRoot()
        // Map roughly -50 dB…0 dB to 0…1.
        let db = 20 * log10(max(rms, 1e-6))
        let mapped = max(0, min(1, (db + 50) / 50))
        value.withLock { $0 = max(mapped, $0 * 0.85) }
    }

    func decay() {
        value.withLock { $0 *= 0.85 }
    }
}
