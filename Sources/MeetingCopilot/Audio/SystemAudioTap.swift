// Adapted from Carbon (https://github.com/AlexDemzz/carbon), MIT License, © 2026 Alexandre Joly.
@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import Synchronization

/// The "Them" stream: a Core Audio process tap on the meeting app's processes (or, with no app chosen,
/// on everything the Mac plays except us), read through a private tap-only aggregate device.
///
/// Needs the "System Audio Recording" permission (NSAudioCaptureUsageDescription) — no screen recording.
final class SystemAudioTap: @unchecked Sendable {
    enum Failure: LocalizedError {
        case coreAudio(step: String, status: OSStatus)
        var errorDescription: String? {
            switch self {
            case .coreAudio(let step, let status): "Couldn't capture the call's audio (\(step), error \(status))."
            }
        }
    }

    static let aggregateName = "MeetingCopilot Them"

    private enum Target: Equatable {
        case app([AudioObjectID])
        case global
    }

    private struct Running {
        var description: CATapDescription?
        var target = Target.global
        var tap = AudioObjectID(kAudioObjectUnknown)
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        var ioProc: AudioDeviceIOProcID?
        var devices: Set<AudioObjectID> = []
        var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
        var processListener: AudioObjectPropertyListenerBlock?
        var deviceListener: AudioObjectPropertyListenerBlock?
    }

    private let app: MeetingApp?
    private let running = Mutex(Running())
    private let queue = DispatchQueue(label: "meetingcopilot.system-audio-tap")
    /// The IOProc alone, so it never waits behind listener work.
    private let ioQueue = DispatchQueue(label: "meetingcopilot.system-audio-tap.io")

    init(app: MeetingApp?) {
        self.app = app
    }

    func start(_ onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try running.withLock { running in
            do {
                running.onBuffer = onBuffer
                try startTap(&running)
                try startAggregate(&running)
                listen(&running)
            } catch {
                tearDown(&running)
                throw error
            }
        }
    }

    func stop() {
        var stopped = running.withLock { running in
            defer { running = Running() }
            return running
        }
        tearDown(&stopped)
    }

    // MARK: Tap

    /// The app's processes, or a global tap while the app has none yet (it retargets once they appear).
    private func currentTarget() -> Target {
        guard let app else { return .global }
        let processes = AudioProcesses.owned(by: app).sorted()
        return processes.isEmpty ? .global : .app(processes)
    }

    private static func excludeSelf() -> [AudioObjectID] {
        AudioProcesses.ownProcess().map { [$0] } ?? []
    }

    private func startTap(_ running: inout Running) throws {
        let target = currentTarget()
        let description: CATapDescription
        switch target {
        case .app(let processes): description = CATapDescription(stereoMixdownOfProcesses: processes)
        case .global: description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.excludeSelf())
        }
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check("createTap", AudioHardwareCreateProcessTap(description, &running.tap))
        running.description = description
        running.target = target
    }

    /// Points the running tap at `target` without rebuilding anything.
    private func retarget(_ running: inout Running, to target: Target) {
        guard let description = running.description, target != running.target else { return }
        switch target {
        case .app(let processes):
            description.processes = processes
            description.isExclusive = false
        case .global:
            description.processes = Self.excludeSelf()
            description.isExclusive = true
        }
        var object = Unmanaged.passUnretained(description).toOpaque()
        var address = AudioProcesses.address(kAudioTapPropertyDescription)
        let status = AudioObjectSetPropertyData(
            running.tap, &address, 0, nil, UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &object)
        if status == noErr { running.target = target }
    }

    // MARK: Aggregate

    private func startAggregate(_ running: inout Running) throws {
        guard let description = running.description, let onBuffer = running.onBuffer else { return }
        var streamDescription = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioProcesses.address(kAudioTapPropertyFormat)
        try check("readFormat", AudioObjectGetPropertyData(running.tap, &address, 0, nil, &size, &streamDescription))
        guard let format = AVAudioFormat(streamDescription: &streamDescription) else {
            throw Failure.coreAudio(step: "readFormat", status: kAudioHardwareUnsupportedOperationError)
        }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: Self.aggregateName,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
            ],
        ]
        try check("createAggregate", AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &running.aggregate))

        try check(
            "createIOProc",
            AudioDeviceCreateIOProcIDWithBlock(&running.ioProc, running.aggregate, ioQueue) { _, input, _, _, _ in
                // The callback's buffers are only valid during the call: hand on a copy.
                guard let wrapped = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
                      wrapped.frameLength > 0,
                      let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: wrapped.frameLength)
                else { return }
                copy.frameLength = wrapped.frameLength
                let from = UnsafeMutableAudioBufferListPointer(wrapped.mutableAudioBufferList)
                let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
                for (source, destination) in zip(from, to) {
                    guard let data = source.mData, let target = destination.mData else { continue }
                    memcpy(target, data, Int(min(source.mDataByteSize, destination.mDataByteSize)))
                }
                onBuffer(copy)
            })
        try check("startDevice", AudioDeviceStart(running.aggregate, running.ioProc))
        running.devices = otherDevices()
    }

    private func stopAggregate(_ running: inout Running) {
        if let ioProc = running.ioProc {
            AudioDeviceStop(running.aggregate, ioProc)
            AudioDeviceDestroyIOProcID(running.aggregate, ioProc)
        }
        if running.aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(running.aggregate) }
        running.ioProc = nil
        running.aggregate = AudioObjectID(kAudioObjectUnknown)
    }

    private func otherDevices() -> Set<AudioObjectID> {
        Set(AudioProcesses.devices().filter {
            AudioProcesses.string(kAudioObjectPropertyName, of: $0) != Self.aggregateName
        })
    }

    // MARK: Listeners

    private func listen(_ running: inout Running) {
        let processListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.processesChanged() }
        var processes = AudioProcesses.address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioProcesses.system, &processes, queue, processListener)
        running.processListener = processListener

        let deviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.devicesChanged() }
        var devices = AudioProcesses.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioProcesses.system, &devices, queue, deviceListener)
        running.deviceListener = deviceListener
    }

    /// The meeting app started or stopped an audio process (e.g. joined a call): follow it.
    private func processesChanged() {
        guard app != nil else { return }
        running.withLock { running in
            guard running.tap != kAudioObjectUnknown else { return }
            retarget(&running, to: currentTarget())
        }
    }

    /// Headphones plugged in, AirPods connected…: rebuild the aggregate on the new output.
    private func devicesChanged() {
        running.withLock { running in
            guard running.tap != kAudioObjectUnknown, otherDevices() != running.devices else { return }
            stopAggregate(&running)
            do {
                try startAggregate(&running)
            } catch {
                stopAggregate(&running)
                running.devices = otherDevices()
            }
        }
    }

    private func tearDown(_ running: inout Running) {
        if let listener = running.processListener {
            var address = AudioProcesses.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(AudioProcesses.system, &address, queue, listener)
        }
        if let listener = running.deviceListener {
            var address = AudioProcesses.address(kAudioHardwarePropertyDevices)
            AudioObjectRemovePropertyListenerBlock(AudioProcesses.system, &address, queue, listener)
        }
        stopAggregate(&running)
        if running.tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(running.tap) }
        running = Running()
    }

    private func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw Failure.coreAudio(step: step, status: status) }
    }
}
