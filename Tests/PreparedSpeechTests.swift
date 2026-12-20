#if os(iOS)
import AVFAudio
import Foundation
import XCTest
@testable import AirPodsTranslator

@MainActor
final class PreparedSpeechTests: XCTestCase {
    private let sentence = UUID()
    private let route = UUID()

    private func makeKey(id: UUID? = nil, text: String = "Your room is ready.", language: AppLanguage = .english,
                         voice: String = "speaker", rate: Float = 0.5, epoch: UUID? = nil,
                         output: String = "earbuds", side: OutputSide = .right,
                         sampleRate: Double = 16_000) throws -> PreparedSpeech.Key {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        return PreparedSpeech.Key(id: id ?? sentence, text: text, language: language, voiceID: voice, rate: rate,
                                  route: epoch ?? route, output: output, side: side, format: format)
    }

    private func feed(_ candidate: PreparedSpeech, frames: UInt32 = 3_200, finish: Bool = true) throws {
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: candidate.key.format, frameCapacity: frames))
        input.frameLength = frames
        let data = try XCTUnwrap(input.floatChannelData)
        for channel in 0..<2 { data[channel].initialize(repeating: 0.25, count: Int(frames)) }
        candidate.producer.receive(input)
        if finish {
            input.frameLength = 0
            candidate.producer.receive(input)
        }
    }

    func testPromotedAudioUsesNormalPCMAndFinalPlaybackCallbackExactlyOnce() async throws {
        let key = try makeKey()
        let candidate = try XCTUnwrap(PreparedSpeech(key: key))
        try feed(candidate)
        let prepared = try XCTUnwrap(candidate.take(matching: key))
        XCTAssertNil(candidate.take(matching: key))
        var flags: [Bool] = []
        var count = 0
        for try await packet in prepared {
            let data = try XCTUnwrap(packet.buffer.floatChannelData)
            XCTAssertEqual(data[0][0], 0)
            XCTAssertEqual(data[1][0], 0.25)
            count += Int(packet.buffer.frameLength)
            flags.append(packet.isFinal)
            XCTAssertEqual(packet.completionType, packet.isFinal ? .dataPlayedBack : .dataConsumed)
        }
        XCTAssertEqual(count, 3_200)
        XCTAssertEqual(flags, [false, false, true])
    }

    func testStaleIdentityLanguageRateOutputSideOrFormatDiscardsTheCandidate() throws {
        let original = try makeKey()
        let mismatches = try [makeKey(id: UUID()), makeKey(text: "Not ready."), makeKey(language: .japanese),
                              makeKey(voice: "different"), makeKey(rate: 0.51), makeKey(epoch: UUID()),
                              makeKey(output: "other"), makeKey(side: .both), makeKey(sampleRate: 48_000)]
        for changed in mismatches {
            let candidate = try XCTUnwrap(PreparedSpeech(key: original))
            try feed(candidate)
            XCTAssertNil(candidate.take(matching: changed))
            XCTAssertNil(candidate.take(matching: original))
        }
    }

    func testUnfinishedCancelledAndOverCapacitySpeechNeverPlayPartialAudio() throws {
        let key = try makeKey()
        let incomplete = try XCTUnwrap(PreparedSpeech(key: key))
        try feed(incomplete, finish: false)
        XCTAssertNil(incomplete.take(matching: key))
        try feed(incomplete)
        XCTAssertNil(incomplete.take(matching: key))
        let withdrawn = try XCTUnwrap(PreparedSpeech(key: key))
        try feed(withdrawn)
        withdrawn.cancel()
        XCTAssertNil(withdrawn.take(matching: key))
        let long = try XCTUnwrap(PreparedSpeech(key: key))
        try feed(long, frames: 16_000 * 7)
        XCTAssertNil(long.take(matching: key))
        XCTAssertNil(PreparedSpeech(key: try makeKey(text: String(repeating: "word ", count: 15))))
        XCTAssertNil(PreparedSpeech(key: try makeKey(text: String(repeating: "a", count: 97))))
        XCTAssertNil(PreparedSpeech(key: try makeKey(rate: .nan)))
    }
}
#endif
