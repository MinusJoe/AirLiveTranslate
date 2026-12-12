#if os(iOS)
import AVFAudio
import AudioToolbox
import CoreMedia
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif
import XCTest
@testable import AirPodsTranslator

final class AppPlaybackCaptureTests: XCTestCase {
    private func sample(_ values: [Float], channels: AVAudioChannelCount = 1) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                                 channels: channels, interleaved: true))
        let length = values.count * MemoryLayout<Float>.size
        var storage: CMBlockBuffer?
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: length, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: length, flags: 0, blockBufferOut: &storage), noErr)
        let block = try XCTUnwrap(storage)
        try values.withUnsafeBytes { bytes in
            let address = try XCTUnwrap(bytes.baseAddress)
            XCTAssertEqual(CMBlockBufferReplaceDataBytes(with: address, blockBuffer: block,
                                                         offsetIntoDestination: 0, dataLength: length), noErr)
        }
        var result: CMSampleBuffer?
        XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault,
            dataBuffer: block, formatDescription: format.formatDescription, sampleCount: values.count / Int(channels),
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &result), noErr)
        return try XCTUnwrap(result)
    }

    @MainActor
    func testStreamConfigurationOnlyRequestsPlaybackAudioAndExcludesAirLive() throws {
        #if canImport(ScreenCaptureKit)
        guard #available(iOS 27, *) else {
            XCTAssertFalse(LiveAudioInput.supportsAppPlayback)
            throw XCTSkip("ScreenCaptureKit requires iOS 27")
        }
        XCTAssertTrue(LiveAudioInput.supportsAppPlayback)
        let config = AppPlaybackCapture.configuration()
        XCTAssertTrue(config.capturesAudio)
        XCTAssertTrue(config.excludesCurrentProcessAudio)
        XCTAssertEqual(config.channelCount, 1)
        XCTAssertEqual(config.sampleRate, 16_000)
        #else
        XCTAssertFalse(LiveAudioInput.supportsAppPlayback)
        #endif
    }

    func testCopyPreservesInterleavedStereoSamples() throws {
        let samples: [Float] = [0.25, -0.25, 0.5, -0.5]
        let buffer = try PlaybackPCM.copy(sample(samples, channels: 2))
        XCTAssertEqual(buffer.frameLength, 2)
        XCTAssertTrue(buffer.format.isInterleaved)
        let data = try XCTUnwrap(buffer.audioBufferList.pointee.mBuffers.mData)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: 4)), samples)
    }

    #if canImport(ScreenCaptureKit)
    @MainActor
    func testPausingWhilePickerIsPendingReleasesWaiterAndPreventsLateStart() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("ScreenCaptureKit requires iOS 27") }
        let sharing = try AppPlaybackCapture(onLevel: { _ in XCTFail("No input before consent") },
                                            onStop: { _, _ in XCTFail("No stream was active") })
        do {
            _ = try await sharing.start { picker in
                XCTAssertNil(sharing.stop())
                sharing.contentSharingPicker(picker, didCancelFor: nil)
            }
            XCTFail("Stopped picker must not start a stream")
        } catch is CancellationError {}
        do {
            _ = try await sharing.start { _ in XCTFail("A closed session cannot present the picker again") }
            XCTFail("Closed session must not start")
        } catch is CancellationError {}
    }

    @MainActor
    func testCancellingSystemPickerDoesNotEnableAnotherInput() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("ScreenCaptureKit requires iOS 27") }
        let sharing = try AppPlaybackCapture(onLevel: { _ in XCTFail("No input before consent") },
                                            onStop: { _, _ in XCTFail("No stream was active") })
        defer { _ = sharing.stop() }
        do {
            _ = try await sharing.start { picker in sharing.contentSharingPicker(picker, didCancelFor: nil) }
            XCTFail("Cancelling should end the attempt")
        } catch PlaybackSelectionError.cancelled {}
    }

    @MainActor
    func testOnlyAudioEntersWarmupFIFOAndLateSamplesStayDiscarded() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("ScreenCaptureKit requires iOS 27") }
        let output = try PlaybackAudioOutput(onLevel: { _ in }, onFailure: { XCTFail($0) })
        let opening = try sample(Array(repeating: Float(0.5), count: 320))
        let silence = try sample(Array(repeating: Float(0), count: 320))
        output.receive(opening, of: .microphone)
        output.receive(opening, of: .screen)
        XCTAssertEqual(output.audio.capturedSeconds, 0)
        output.receive(opening, of: .audio)
        output.receive(silence, of: .audio)
        output.audio.finishInput()
        var reader = output.audio.makeReader()
        var samples: [Float] = []
        while let packet = try await reader.next() {
            let channel = try XCTUnwrap(packet.floatChannelData)[0]
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(packet.frameLength)))
        }
        XCTAssertEqual(samples, Array(repeating: Float(0.5), count: 320) + Array(repeating: Float(0), count: 320))
        output.audio.discard()
        output.receive(opening, of: .audio)
        XCTAssertEqual(output.audio.capturedSeconds, 0.04, accuracy: 0.00001)
    }
    #endif
}
#endif
