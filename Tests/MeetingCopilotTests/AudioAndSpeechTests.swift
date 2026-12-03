@preconcurrency import AVFoundation
import XCTest
@testable import MeetingCopilotCore

final class AudioAndSpeechTests: XCTestCase {
    func testBufferConverterResamplesAndDownmixes() throws {
        let inputFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let outputFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let converter = BufferConverter(output: outputFormat)

        let frameCount: AVAudioFrameCount = 4_800 // 0.1s at 48kHz
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        if let ch0 = buffer.floatChannelData?[0], let ch1 = buffer.floatChannelData?[1] {
            for i in 0..<Int(frameCount) {
                let sample = sinf(Float(i) * 0.05) * 0.5
                ch0[i] = sample
                ch1[i] = sample
            }
        }

        let converted = try XCTUnwrap(converter.convert(buffer))
        XCTAssertEqual(converted.format.sampleRate, 16_000)
        XCTAssertEqual(converted.format.channelCount, 1)
        XCTAssertGreaterThan(converted.frameLength, 0)

        // Format change (e.g. 44.1kHz mono) rebuilds converter cleanly
        let altFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let altBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: altFormat, frameCapacity: 4_410))
        altBuffer.frameLength = 4_410
        let convertedAlt = try XCTUnwrap(converter.convert(altBuffer))
        XCTAssertEqual(convertedAlt.format.sampleRate, 16_000)
    }

    func testLevelMeterMeasureAndDecay() throws {
        let meter = LevelMeter()
        XCTAssertEqual(meter.level, 0)

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        buffer.frameLength = 512
        if let samples = buffer.floatChannelData?[0] {
            for i in 0..<512 {
                samples[i] = 0.5
            }
        }

        meter.measure(buffer)
        let peak = meter.level
        XCTAssertGreaterThan(peak, 0.5)
        XCTAssertLessThanOrEqual(peak, 1.0)

        meter.decay()
        XCTAssertLessThan(meter.level, peak)
    }

    func testAudioProcessesAndKnownApps() {
        let bundleIDs = MeetingApp.known.map(\.bundleID)
        XCTAssertEqual(Set(bundleIDs).count, bundleIDs.count)
        XCTAssertNotNil(AudioProcesses.ownProcess())
        _ = AudioProcesses.ids()
        _ = AudioProcesses.devices()
    }
}
