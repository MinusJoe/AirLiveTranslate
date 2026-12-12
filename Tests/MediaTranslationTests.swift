import Foundation
import XCTest
@testable import AirPodsTranslator
#if os(iOS)
import AVFoundation
#endif

final class MediaTranslationTests: XCTestCase {
    func testRetranslationCommitsAllCuesTogetherAndRetainsPreviousSubtitlesOnFailure() throws {
        var timeline = MediaSubtitleTimeline()
        timeline.append(text: "Hello", source: .english, start: 1, end: 3)
        timeline.append(text: "Good night", source: .english, start: 5, end: 6)
        timeline.setTranslation("你好", at: 0)
        timeline.setTranslation("晚安", at: 1)
        let before = timeline.export(.srt, mode: .bilingual)
        XCTAssertNil(timeline.replacingTranslations(with: []))
        XCTAssertNil(timeline.replacingTranslations(with: ["こんにちは"]))
        XCTAssertNil(timeline.replacingTranslations(with: ["こんにちは", " \n "]))
        XCTAssertEqual(timeline.export(.srt, mode: .bilingual), before)
        let updated = try XCTUnwrap(timeline.replacingTranslations(with: ["こんにちは", "おやすみ"]))
        XCTAssertEqual(updated.cues.map(\.translated), ["こんにちは", "おやすみ"])
        XCTAssertEqual(updated.cues.map(\.id), timeline.cues.map(\.id))
        XCTAssertEqual(updated.translatedCount, 2)
        XCTAssertEqual(timeline.cues.map(\.translated), ["你好", "晚安"])
    }

    func testCueLookupSkipsGapsAndEndsAtTheNextCue() {
        var timeline = MediaSubtitleTimeline()
        XCTAssertNil(timeline.activeIndex(at: 0))
        XCTAssertFalse(timeline.append(text: "bad", source: nil, start: .nan, end: 1))
        XCTAssertFalse(timeline.append(text: "bad", source: nil, start: -2, end: 1))
        XCTAssertFalse(timeline.append(text: "  \n", source: nil, start: 0, end: 1))
        XCTAssertTrue(timeline.append(text: "A", source: .english, start: 1, end: 2))
        XCTAssertFalse(timeline.append(text: "duplicate", source: .english, start: 1, end: 2))
        XCTAssertTrue(timeline.append(text: "B", source: .english, start: 1.8, end: 3))
        XCTAssertTrue(timeline.append(text: "C", source: .japanese, start: 6, end: 7))
        XCTAssertEqual(timeline.cues.map(\.startMS), [1_000, 2_000, 6_000])
        XCTAssertNil(timeline.activeIndex(at: 0.1))
        XCTAssertEqual(timeline.activeIndex(at: 1.8), 0)
        XCTAssertEqual(timeline.activeIndex(at: 2), 1)
        XCTAssertNil(timeline.activeIndex(at: 3.5))
        XCTAssertEqual(timeline.activeIndex(at: 6.5), 2)
        XCTAssertNil(timeline.activeIndex(at: 7))
        XCTAssertNil(timeline.activeIndex(at: .infinity))
    }

    func testBilingualSubtitlesPreserveTimestampsAndNeverInventTranslations() throws {
        var timeline = MediaSubtitleTimeline()
        XCTAssertNil(timeline.export(.vtt, mode: .original))
        timeline.append(text: "Hello\n\nthere", source: .english, start: 0.025, end: 1.33)
        timeline.append(text: "先等等", source: .chinese, start: 3, end: 4)
        timeline.append(text: "<b>Two --> three & four</b>", source: nil, start: 3_601.002, end: 3_603)
        XCTAssertNil(timeline.export(.srt, mode: .translated))
        timeline.setTranslation("  你好 ", at: 0)
        timeline.setTranslation("先等等", at: 1)
        timeline.setTranslation("先等等", at: 1)
        XCTAssertEqual(timeline.translatedCount, 2)
        let srt = try XCTUnwrap(timeline.export(.srt, mode: .bilingual))
        XCTAssertTrue(srt.hasPrefix("1\n00:00:00,025 --> 00:00:01,330\n你好\nHello there\n\n"))
        XCTAssertTrue(srt.contains("2\n00:00:03,000 --> 00:00:04,000\n先等等\n\n3\n"))
        let vtt = try XCTUnwrap(timeline.export(.vtt, mode: .original))
        XCTAssertTrue(vtt.hasPrefix("WEBVTT\n\n1\n00:00:00.025 --> 00:00:01.330\nHello there\n"))
        XCTAssertTrue(vtt.contains("01:00:01.002 --> 01:00:03.000\n&lt;b&gt;Two --&gt; three &amp; four&lt;/b&gt;"))
        timeline.setTranslation("", at: 0)
        XCTAssertEqual(timeline.translatedCount, 1)
        XCTAssertEqual(timeline.history(.translated), "[00:03] 先等等")
        XCTAssertEqual(timeline.export(.srt, mode: .translated), "1\n00:00:03,000 --> 00:00:04,000\n先等等\n\n")
        timeline.clearTranslations()
        XCTAssertEqual(timeline.translatedCount, 0)
        XCTAssertEqual(timeline.cues.count, 3)
    }

    func testRecognitionRespectsLeadingSilenceEditsAndOverlappingSamples() throws {
        var clock = MediaTranslationWindower()
        let sound = [Float](repeating: 0.1, count: 16_000)
        XCTAssertTrue(clock.append(sound, at: 1.25).isEmpty)
        XCTAssertTrue(clock.append(sound, at: 2.0).isEmpty)
        XCTAssertEqual(clock.processedSeconds, 3, accuracy: 0.0001)
        let old = try XCTUnwrap(clock.append(sound, at: 8).first)
        XCTAssertEqual(old.start, 1.25, accuracy: 0.0001)
        XCTAssertEqual(old.end, 3, accuracy: 0.0001)
        let last = try XCTUnwrap(clock.finish())
        XCTAssertEqual(last.start, 8, accuracy: 0.0001)
        XCTAssertEqual(last.end, 9, accuracy: 0.0001)
        XCTAssertNil(clock.finish())
    }

    func testLongFileProducesBoundedNonOverlappingWindowsWithoutDroppingTheEnd() {
        var clock = MediaTranslationWindower()
        var frames = 0, windows = 0
        func accept(_ clip: TimedSpeechClip) {
            XCTAssertEqual(clip.start, Double(frames) / 16_000, accuracy: 0.0001)
            XCTAssertLessThanOrEqual(clip.samples.count, 7 * 16_000)
            frames += clip.samples.count
            windows += 1
        }
        for _ in 0..<95 {
            for clip in clock.append(Array(repeating: 0.05, count: 4_000), at: nil) { accept(clip) }
        }
        if let last = clock.finish() { accept(last) }
        XCTAssertEqual(windows, 4)
        XCTAssertEqual(frames, 95 * 4_000)
        XCTAssertEqual(clock.processedSeconds, 23.75, accuracy: 0.0001)
    }

    #if os(iOS)
    @MainActor
    func testRepairSkipsUnknownAndUnavailablePairsAndKeepsLaterTranslations() async throws {
        var timeline = MediaSubtitleTimeline()
        let languages: [AppLanguage?] = [.japanese, .japanese, nil, .korean, .english, .english, nil]
        for (index, source) in languages.enumerated() {
            timeline.append(text: index == 6 ? "$50" : "word", source: source,
                            start: Double(index), end: Double(index + 1))
        }
        timeline.setTranslation("之前已译", at: 4)
        var calls: [Int] = []
        let skipped = try await MediaSubtitleRepair.fill(timeline.cues, translate: { index in
            calls.append(index)
            if index == 0 || index == 3 {
                let source = try XCTUnwrap(languages[index])
                throw MissingTranslationPack(pair: .init(source: source, target: .chinese), supported: index == 3)
            }
            return "补译完成"
        }, commit: { index, value in timeline.setTranslation(value, at: index) })
        XCTAssertEqual(calls, [0, 3, 5])
        XCTAssertTrue(skipped.unidentified)
        XCTAssertEqual(skipped.pack?.pair.source, .korean)
        XCTAssertEqual(timeline.cues.map(\.translated), ["", "", "", "", "之前已译", "补译完成", "$50"])
        calls.removeAll()
        _ = try await MediaSubtitleRepair.fill(timeline.cues, translate: { index in
            calls.append(index)
            return "新下载"
        }, commit: { index, value in timeline.setTranslation(value, at: index) })
        XCTAssertEqual(calls, [0, 1, 3])
        XCTAssertEqual(timeline.translatedCount, 6)
    }

    @MainActor
    func testRepairDoesNotRetryUnauthorizedProviderOrIgnoreCancellation() async {
        let cue = MediaCue(startMS: 0, endMS: 1_000, original: "hello", source: .english)
        for cancelled in [true, false] {
            var calls = 0
            do {
                _ = try await MediaSubtitleRepair.fill([cue, cue], translate: { _ in
                    calls += 1
                    if cancelled { throw CancellationError() }
                    throw URLError(.userAuthenticationRequired)
                }, commit: { _, _ in XCTFail("No result was returned") })
                XCTFail("Unexpected success")
            } catch {
                XCTAssertEqual(error is CancellationError, cancelled)
                XCTAssertEqual(calls, 1)
            }
        }
    }

    func testRealStereoFileIsDecodedIntoMonoRecognitionWindowsWithoutStartingAudioSession() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try autoreleasepool {
            let output = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 48_000))
            buffer.frameLength = 48_000
            let data = try XCTUnwrap(buffer.floatChannelData)
            for sample in 0..<48_000 {
                let tone = Float(sin(Double(sample) * .pi / 48) * 0.2)
                data[0][sample] = tone
                data[1][sample] = tone
            }
            try output.write(from: buffer)
        }
        let file = try MediaTranslationFile(file: url)
        let asset = try await MediaTranslationAsset.inspect(file)
        XCTAssertFalse(asset.isVideo)
        XCTAssertEqual(asset.duration, 1, accuracy: 0.02)
        let reader = MediaTranslationReader(file: file)
        try await reader.prepare()
        var samples = 0
        while true {
            let batch = try await reader.next()
            samples += batch.clips.reduce(0) { $0 + $1.samples.count }
            if batch.complete { break }
        }
        await reader.cancel()
        XCTAssertEqual(Double(samples) / 16_000, 1, accuracy: 0.04)
    }
    #endif
}
