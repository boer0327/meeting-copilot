// Adapted from Carbon (https://github.com/AlexDemzz/carbon), MIT License, © 2026 Alexandre Joly.
@preconcurrency import AVFoundation
import Synchronization

/// The "Me" stream: the default input device through AVAudioEngine, rebuilt when the input device changes.
final class MicrophoneSource: @unchecked Sendable {
    private struct Running {
        var engine: AVAudioEngine?
        var observer: (any NSObjectProtocol)?
        var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    }

    private let running = Mutex(Running())

    static func requestAccess() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start(_ onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try running.withLock { running in
            running.onBuffer = onBuffer
            do {
                try Self.startEngine(&running)
            } catch {
                running = Running()
                throw error
            }
            running.observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
            ) { [weak self] notification in
                self?.rebuild(after: notification)
            }
        }
    }

    func stop() {
        let observer = running.withLock { running in
            defer { running = Running() }
            running.engine?.inputNode.removeTap(onBus: 0)
            running.engine?.stop()
            return running.observer
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func rebuild(after notification: Notification) {
        running.withLock { running in
            guard let engine = running.engine, notification.object as? AVAudioEngine === engine else { return }
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            try? Self.startEngine(&running)
        }
    }

    private static func startEngine(_ running: inout Running) throws {
        guard let onBuffer = running.onBuffer else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 10), format: format) { buffer, _ in
            onBuffer(buffer)
        }
        engine.prepare()
        try engine.start()
        running.engine = engine
    }
}
