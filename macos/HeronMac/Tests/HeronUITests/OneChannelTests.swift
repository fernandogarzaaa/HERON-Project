import AVFoundation
import XCTest
@testable import HeronUI

/// The echo canceller delivers the microphone on many channels. Recognition must still get the voice.
final class OneChannelTests: XCTestCase {
    func test_aVoiceOnEightChannelsReachesRecognitionAsOne() throws {
        let buffer = try tone(channels: 8, interleaved: false)
        let one = try XCTUnwrap(OneChannel.of(buffer))
        XCTAssertEqual(one.format.channelCount, 1)
        XCTAssertEqual(one.format.sampleRate, 48_000)
        XCTAssertEqual(one.frameLength, buffer.frameLength)
        XCTAssertGreaterThan(try loudnessForRecognition(one), 0.06)
    }

    func test_theFirstChannelIsTakenOutOfInterleavedSoundToo() throws {
        let one = try XCTUnwrap(OneChannel.of(try tone(channels: 2, interleaved: true, onlyFirst: true)))
        XCTAssertEqual(try XCTUnwrap(one.floatChannelData)[0][1], sin(0.05) * 0.1, accuracy: 0.0001)
        XCTAssertGreaterThan(try loudnessForRecognition(one), 0.06)
    }

    func test_soundOnOneChannelIsPassedOnAsItIs() throws {
        let buffer = try tone(channels: 1, interleaved: false)
        XCTAssertTrue(OneChannel.of(buffer) === buffer)
    }

    func test_livePracticeHearsAVoiceOnEightChannels() throws {
        let source = RehearsalBuffer()
        XCTAssertTrue(source.capture(try tone(channels: 8, interleaved: false)), "a voice, not silence")
        let heard = try RehearsalBuffer.playback(try source.read())
        XCTAssertGreaterThan(heard.map(abs).max() ?? 0, 0.08)
    }

    /// What is left of the sound in the format speech recognition works with.
    private func loudnessForRecognition(_ buffer: AVAudioPCMBuffer) throws -> Double {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false))
        let converter = try XCTUnwrap(AVAudioConverter(from: buffer.format, to: format))
        let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength))
        var given = false
        var failure: NSError?
        converter.convert(to: out, error: &failure) { _, state in
            defer { given = true }
            state.pointee = given ? .endOfStream : .haveData
            return given ? nil : buffer
        }
        XCTAssertNil(failure)
        let samples = UnsafeBufferPointer(start: try XCTUnwrap(out.int16ChannelData)[0], count: Int(out.frameLength))
        let power = samples.reduce(0.0) { $0 + pow(Double($1) / 32_768, 2) }
        return (power / Double(max(samples.count, 1))).squareRoot()
    }

    private func tone(channels: UInt32, interleaved: Bool, onlyFirst: Bool = false) throws -> AVAudioPCMBuffer {
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: interleaved, channelLayout: layout)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let data = try XCTUnwrap(buffer.floatChannelData)
        for frame in 0..<4_800 {
            for channel in 0..<Int(channels) {
                let value = onlyFirst && channel > 0 ? 0 : sin(Float(frame) * 0.05) * 0.1
                if interleaved { data[0][frame * Int(channels) + channel] = value } else { data[channel][frame] = value }
            }
        }
        return buffer
    }
}
