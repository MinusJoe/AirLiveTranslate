#if os(iOS)
import AVFAudio
import Speech
import XCTest
@testable import AirPodsTranslator

final class BufferedMicrophoneTests: XCTestCase {
    private func block(_ format: AVAudioFormat, frames: Int = 1024) throws -> AVAudioPCMBuffer {
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        b.frameLength = b.frameCapacity
        return b
    }

    func testNoiseProcessingPreservesCaptureAndDoesNotTruncateTheStream() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let original = try block(format, frames: 8_000)
        let data = try XCTUnwrap(original.floatChannelData)[0]
        for index in 0..<8_000 { data[index] = index.isMultiple(of: 2) ? 0.1 : -0.1 }
        for mode in ListeningNoise.allCases {
            let queue = BufferedMicrophoneAudio(format: format)
            XCTAssertNil(queue.append(original))
            queue.configureNoise(mode)
            queue.finishInput()
            var reader = queue.makeReader()
            let result = try await reader.next()
            let filtered = try XCTUnwrap(result)
            let samples = try XCTUnwrap(filtered.floatChannelData)[0]
            XCTAssertEqual(filtered.frameLength, original.frameLength)
            XCTAssertEqual(data[7_998], 0.1)
            let floor: Float = mode == .off ? 1 : mode == .strong ? 0.18 : 0.52
            XCTAssertEqual(samples[7_998], 0.1 * floor, accuracy: 0.001)
            let end = try await reader.next()
            XCTAssertNil(end)
        }
    }

    func testDelayedAnalyzerConsumesTheOpeningAndConcurrentLiveSpeechInOrder() async throws {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                              channels: 1, interleaved: false))
        let queue = BufferedMicrophoneAudio(format: fmt)
        let reused = try block(fmt)
        let samples = try XCTUnwrap(reused.int16ChannelData)[0]
        func capture(_ n: Int) {
            for i in 0..<1024 { samples[i] = Int16(n) }
            XCTAssertNil(queue.append(reused))
        }
        // Simulate four seconds of model preparation, including reuse of the tap's memory.
        for n in 0..<192 { capture(n) }
        XCTAssertEqual(queue.capturedSeconds, 192 * 1024.0 / 48_000, accuracy: 0.000001)
        var feed = CapturedSpeechInput(audio: queue, format: fmt).makeAsyncIterator()
        for expected in 0..<224 {
            if expected < 32 { capture(192 + expected) }
            let input = try await feed.next()
            let b = try XCTUnwrap(input).buffer
            XCTAssertEqual(b.frameLength, 1024)
            XCTAssertEqual(b.int16ChannelData?[0][0], Int16(expected))
            XCTAssertEqual(b.int16ChannelData?[0][1023], Int16(expected))
        }
        XCTAssertEqual(queue.capturedSeconds, 224 * 1024.0 / 48_000, accuracy: 0.000001)
        queue.discard()
    }

    func testFinishingTurnDrainsOpeningAndLastWordThenEnds() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let queue = BufferedMicrophoneAudio(format: format)
        let sample = try block(format, frames: 5)
        for value in [Float(0.25), 0.5, 0.75] {
            let channel = try XCTUnwrap(sample.floatChannelData)[0]
            for i in 0..<Int(sample.frameLength) { channel[i] = value }
            XCTAssertNil(queue.append(sample))
        }
        queue.finishInput()
        XCTAssertNil(queue.append(sample))
        let speechFormat = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                                       channels: 1, interleaved: false))
        var source = CapturedSpeechInput(audio: queue, format: speechFormat).makeAsyncIterator()
        var values: [Int16] = []
        while let input = try await source.next() {
            try withExtendedLifetime(input.buffer) { pcm in
                let channel = try XCTUnwrap(pcm.int16ChannelData)[0]
                values.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength)))
            }
        }
        XCTAssertEqual(values.count, 15)
        for (i, sample) in values.enumerated() {
            XCTAssertEqual(Double(sample), Double((i / 5 + 1) * 8192), accuracy: 2)
        }
        XCTAssertEqual(queue.capturedSeconds, 15.0 / 16_000, accuracy: 0.000001)
    }

    func testDequeuingFreesBudgetAcrossRingWrap() async throws {
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let q = BufferedMicrophoneAudio(format: fmt, blockLimit: 2)
        let b = try block(fmt, frames: 1)
        var reader = q.makeReader()
        for i in 0..<10 {
            b.floatChannelData?[0][0] = Float(i)
            XCTAssertNil(q.append(b))
            let result = try await reader.next()
            XCTAssertEqual(result?.floatChannelData?[0][0], Float(i))
        }
        q.discard()
    }

    func testOverrunIsExplicitForTimeByteAndBlockBounds() async throws {
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let b = try block(fmt, frames: 16)
        for q in [BufferedMicrophoneAudio(format: fmt, seconds: 0.001),
                  BufferedMicrophoneAudio(format: fmt, byteLimit: 64),
                  BufferedMicrophoneAudio(format: fmt, blockLimit: 1)] {
            XCTAssertNil(q.append(b))
            XCTAssertNotNil(q.append(b))
            XCTAssertNil(q.append(b), "Only the first failing callback should signal the UI")
            var reader = q.makeReader()
            do { _ = try await reader.next(); XCTFail("Overrun must not return a misleading partial opening") }
            catch is PipelineError {}
        }
    }

    func testStopClearsUnconsumedAudioAndWakesWaitingConsumer() async throws {
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let q = BufferedMicrophoneAudio(format: fmt)
        let waiting = expectation(description: "Consumer exits when capture is stopped")
        let task = Task {
            var reader = q.makeReader()
            do { _ = try await reader.next(); XCTFail("Unexpected audio after stop") }
            catch is CancellationError {}
            catch { XCTFail("Unexpected error: \(error)") }
            waiting.fulfill()
        }
        await Task.yield()
        q.discard()
        await fulfillment(of: [waiting], timeout: 2)
        task.cancel()
        let other = BufferedMicrophoneAudio(format: fmt)
        let b = try block(fmt)
        XCTAssertNil(other.append(b))
        other.discard()
        XCTAssertNil(other.append(b))
        var reader = other.makeReader()
        do { _ = try await reader.next(); XCTFail("Cancelled warmup leaked audio") }
        catch is CancellationError {}
    }
}
#endif
