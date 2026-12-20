import Foundation
import XCTest
@testable import AirPodsTranslator
#if os(iOS)
import AVFAudio
#endif

final class HeadsetEnhancementTests: XCTestCase {
    private func response(at frequency: Double, rate: Int) -> Double {
        var filter = HeadsetHighPass(sampleRate: Double(rate))
        var power = 0.0, original = 0.0
        for i in 0..<(rate / 2) {
            let input = sin(2 * Double.pi * frequency * Double(i) / Double(rate)) * 0.2
            let output = Double(filter.process(Float(input)))
            if i >= rate / 10 {
                power += output * output
                original += input * input
            }
        }
        return sqrt(power / original)
    }

    func testSuppressesRumbleWithoutMutingVoiceBand() {
        for rate in [8_000, 16_000, 24_000, 44_100, 48_000] {
            XCTAssertLessThan(response(at: 30, rate: rate), 0.20)
            XCTAssertGreaterThan(response(at: 120, rate: rate), 0.90)
            XCTAssertGreaterThan(response(at: 1_000, rate: rate), 0.99)
        }
    }

    func testConstantOffsetAndInvalidDataDoNotPrimeSpeechOrPoisonLaterAudio() {
        var filter = HeadsetHighPass(sampleRate: 16_000)
        for _ in 0..<320 { XCTAssertEqual(filter.process(0.1), 0) }
        XCTAssertEqual(filter.process(.nan), 0)
        XCTAssertEqual(filter.process(.infinity), 0)
        XCTAssertEqual(filter.process(-0.2), 0)
        XCTAssertGreaterThan(filter.process(0.3), 0.4)
        for value in [Float(1), -1, 1, -1] { XCTAssertLessThanOrEqual(abs(filter.process(value)), 1) }
    }

    // Two low-amplitude harmonics with a slow envelope. This is a digital
    // signal regression, not an accuracy measurement with a human speaker.
    private func weakSignal(_ index: Int) -> Float {
        let t = Double(index) / 16_000
        let amplitude = (32_000..<37_120).contains(index)
            ? 0.00036 : 0.00054 * (1 + 0.07 * sin(2 * Double.pi * 4 * t))
        let phase = 2 * Double.pi * 200 * t
        return Float(amplitude * (sin(phase) + sin(2 * phase)))
    }

    private func voicedFrames(_ samples: [Float]) -> [Bool] {
        var gate = HeadsetGate()
        var result: [Bool] = []
        for start in stride(from: 0, through: samples.count - 320, by: 320) {
            let frame = Array(samples[start..<(start + 320)])
            let power = frame.reduce(Float(0)) { $0 + $1 * $1 }
            result.append(gate.accepts(frame, rms: sqrt(power / 320)))
        }
        return result
    }

    func testQuietUtteranceDoesNotBecomeItsOwnNoiseFloorAcrossBlockSizes() {
        for size in [160, 320, 640, 1_024, 1_600, 2_048, 3_200] {
            var filter = HeadsetHighPass(sampleRate: 16_000)
            var gain = HeadsetGain()
            var rendered: [Float] = []
            for start in stride(from: 0, to: 53_120, by: size) {
                let count = min(size, 53_120 - start)
                for slice in HeadsetGain.ranges(frames: count, sampleRate: 16_000) {
                    var level = HeadsetChannelLevel()
                    var filtered: [Float] = []
                    for i in slice {
                        let value = filter.process(weakSignal(start + i))
                        level.add(value)
                        filtered.append(value)
                    }
                    let seconds = Double(slice.count) / 16_000
                    let ramp = gain.update(rms: level.rms, peak: level.peak, seconds: seconds,
                                           inSpeechBand: level.inSpeechBand(seconds: seconds))
                    XCTAssertLessThanOrEqual(max(ramp.start, ramp.end), 6)
                    let step = (ramp.end - ramp.start) / Float(max(slice.count - 1, 1))
                    for (index, value) in filtered.enumerated() {
                        rendered.append(value * (ramp.start + Float(index) * step))
                    }
                }
            }
            let frames = voicedFrames(rendered)
            XCTAssertEqual(frames.count, 166)
            XCTAssertGreaterThanOrEqual(frames.prefix(100).filter { $0 }.count, 94, "Block \(size)")
            XCTAssertLessThanOrEqual(frames[100..<116].filter { $0 }.count, 2, "Block \(size)")
            XCTAssertGreaterThanOrEqual(frames.suffix(50).filter { $0 }.count, 48, "Block \(size)")
        }
    }

    func testGainWindowsCoverEverySampleWithoutDuplicatesOrVeryShortTails() {
        for rate in [8_000, 16_000, 24_000, 44_100, 48_000] {
            for length in [1, 159, 320, 321, 1_024, 2_048, 4_097] {
                let windows = HeadsetGain.ranges(frames: length, sampleRate: Double(rate))
                XCTAssertEqual(windows.flatMap { Array($0) }, Array(0..<length))
                XCTAssertTrue(windows.allSatisfy { !$0.isEmpty && $0.count <= rate / 50 })
                if windows.count > 1 { XCTAssertTrue(windows.allSatisfy { $0.count >= rate / 100 }) }
            }
        }
    }

    func testNormalAudioHissAndAnOppositeChannelPeakCannotInheritBoost() {
        var gain = HeadsetGain()
        XCTAssertGreaterThan(gain.update(rms: 0.001, peak: 0.004, seconds: 0.1).end, 1)
        let normal = gain.update(rms: 0.05, peak: 0.11, seconds: 0.02)
        XCTAssertEqual(normal.start, 1)
        XCTAssertEqual(normal.end, 1)
        XCTAssertGreaterThan(gain.update(rms: 0.001, peak: 0.004, seconds: 0.1).end, 1)
        var hiss = HeadsetChannelLevel()
        for i in 0..<320 {
            if i.isMultiple(of: 8) { hiss.add(0.002) }
            else { hiss.add(i.isMultiple(of: 2) ? 0.0005 : -0.0005) }
        }
        XCTAssertGreaterThan(hiss.peak, hiss.rms * 1.6)
        XCTAssertFalse(hiss.inSpeechBand(seconds: 0.02))
        let quiet = gain.update(rms: hiss.rms, peak: hiss.peak, seconds: 0.02,
                                inSpeechBand: hiss.inSpeechBand(seconds: 0.02))
        XCTAssertEqual(quiet.start, 1)
        XCTAssertEqual(quiet.end, 1)
        let protected = gain.update(rms: 0.001, peak: 0.004, seconds: 0.02, allChannelPeak: 0.99)
        XCTAssertEqual(protected.start, 1)
        XCTAssertEqual(protected.end, 1)
    }

    #if os(iOS)
    func testFIFOEnhancementKeepsBothWeakUtterancesAcrossUnalignedBuffers() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let queue = BufferedMicrophoneAudio(format: format)
        queue.enableHeadsetEnhancement()
        var reader = queue.makeReader()
        var samples: [Float] = []
        for start in stride(from: 0, to: 53_120, by: 1_024) {
            let count = min(1_024, 53_120 - start)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let input = try XCTUnwrap(buffer.floatChannelData)[0]
            for i in 0..<count { input[i] = weakSignal(start + i) }
            XCTAssertNil(queue.append(buffer))
            let result = try await reader.next()
            let pcm = try XCTUnwrap(result)
            let output = try XCTUnwrap(pcm.floatChannelData)[0]
            withExtendedLifetime(pcm) {
                samples.append(contentsOf: UnsafeBufferPointer(start: output, count: count))
            }
        }
        let frames = voicedFrames(samples)
        XCTAssertGreaterThanOrEqual(frames.prefix(100).filter { $0 }.count, 94)
        XCTAssertLessThanOrEqual(frames[100..<116].filter { $0 }.count, 2)
        XCTAssertGreaterThanOrEqual(frames.suffix(50).filter { $0 }.count, 48)
    }

    func testEnhancementOnlyTouchesOwnedRecognitionPCMAndLeavesReplayRaw() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320))
        buffer.frameLength = 320
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        for i in 0..<320 { channel[i] = 0.25 }
        let archive = OriginalSpeechArchive(seconds: 1)
        let generation = UUID(), id = UUID()
        let recorder = try XCTUnwrap(LivePlaybackRecorder(archive: archive, generation: generation))
        let queue = BufferedMicrophoneAudio(format: format)
        queue.enableOriginalPlayback(recorder)
        queue.enableHeadsetEnhancement()
        XCTAssertNil(queue.append(buffer))
        var reader = queue.makeReader()
        let enhanced = try await reader.next()
        XCTAssertEqual(enhanced?.floatChannelData?[0][319], 0)
        XCTAssertEqual(channel[319], 0.25)
        archive.associate(id, start: 0, end: 0.02, generation: generation)
        XCTAssertEqual(archive.clip(id), Array(repeating: Int16(8191), count: 320))
        let untouched = BufferedMicrophoneAudio(format: format)
        XCTAssertNil(untouched.append(buffer))
        var plainReader = untouched.makeReader()
        let plain = try await plainReader.next()
        XCTAssertEqual(plain?.floatChannelData?[0][319], 0.25)
    }

    func testIndependentChannelsAndFilterContinuityAcrossBufferBoundaries() async throws {
        for interleaved in [false, true] {
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                                     channels: 2, interleaved: interleaved))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
            buffer.frameLength = 160
            let channels = try XCTUnwrap(buffer.floatChannelData)
            let stride = interleaved ? 2 : 1
            let right = interleaved ? channels[0].advanced(by: 1) : channels[1]
            let queue = BufferedMicrophoneAudio(format: format)
            queue.enableHeadsetEnhancement()
            var reader = queue.makeReader()
            var reference = HeadsetHighPass(sampleRate: 16_000)
            for block in 0..<3 {
                var expected: [Float] = []
                for i in 0..<160 {
                    let sample = Float(0.3 * sin(Double(160 * block + i) * 0.13))
                    expected.append(reference.process(sample))
                    channels[0][i * stride] = sample
                    right[i * stride] = 0.17
                }
                XCTAssertNil(queue.append(buffer))
                let next = try await reader.next()
                let pcm = try XCTUnwrap(next)
                defer { withExtendedLifetime(pcm) {} }
                let data = try XCTUnwrap(pcm.floatChannelData)
                let silent = interleaved ? data[0].advanced(by: 1) : data[1]
                for i in 0..<160 {
                    XCTAssertEqual(data[0][i * stride], expected[i], accuracy: 0.00001)
                    XCTAssertEqual(silent[i * stride], 0)
                }
            }
        }
    }
    #endif
}
