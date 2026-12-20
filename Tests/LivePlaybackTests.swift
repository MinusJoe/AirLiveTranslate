import Foundation
import XCTest
@testable import AirPodsTranslator

final class LivePlaybackTests: XCTestCase {
    private func append(_ count: Int, sample: Float, generation: UUID, to archive: OriginalSpeechArchive) {
        Array(repeating: sample, count: count).withUnsafeBufferPointer { archive.append($0, generation: generation) }
    }

    func testArchiveEvictsIncompleteRangesAndReturnsWrappedSamplesInOrder() throws {
        let archive = OriginalSpeechArchive(seconds: 1)
        let generation = UUID(), first = UUID(), second = UUID()
        archive.begin(generation: generation)
        append(12_000, sample: 0.5, generation: generation, to: archive)
        archive.associate(first, start: 0, end: 0.75, generation: generation)
        XCTAssertEqual(archive.clip(first)?.count, 12_000)
        append(8_000, sample: -0.5, generation: generation, to: archive)
        archive.associate(second, start: 0.5, end: 1.25, generation: generation)
        XCTAssertNil(archive.clip(first))
        let clip = try XCTUnwrap(archive.clip(second))
        XCTAssertEqual(clip.count, 12_000)
        XCTAssertTrue(clip.prefix(4_000).allSatisfy { $0 == 16_383 })
        XCTAssertTrue(clip.suffix(8_000).allSatisfy { $0 == -16_383 })
        archive.retain([])
        XCTAssertFalse(archive.contains(second))
    }

    func testOriginalAudioIsOptionalAndCannotCrossRoutesOrReturnAfterClear() throws {
        let archive = OriginalSpeechArchive(seconds: 1)
        let route = UUID(), nextRoute = UUID(), before = UUID(), after = UUID()
        append(4_000, sample: 1, generation: route, to: archive)
        XCTAssertFalse(archive.accepts(route))
        archive.begin(generation: route)
        append(4_000, sample: 1, generation: route, to: archive)
        archive.associate(before, start: 0, end: 0.25, generation: route)
        archive.close(generation: route)
        XCTAssertTrue(archive.contains(before))
        archive.begin(generation: nextRoute)
        append(16_000, sample: 0, generation: route, to: archive)
        append(4_000, sample: -1, generation: nextRoute, to: archive)
        archive.associate(after, start: 0, end: 0.25, generation: nextRoute)
        XCTAssertEqual(archive.clip(before), Array(repeating: Int16(32_767), count: 4_000))
        XCTAssertEqual(archive.clip(after), Array(repeating: Int16(-32_767), count: 4_000))
        archive.clear()
        append(4_000, sample: 1, generation: nextRoute, to: archive)
        archive.associate(after, start: 0, end: 0.25, generation: nextRoute)
        XCTAssertNil(archive.clip(before))
        XCTAssertNil(archive.clip(after))
    }

    func testInvalidTimesAndUncapturedSpeechNeverProduceOriginal() {
        let archive = OriginalSpeechArchive(seconds: 1), generation = UUID()
        archive.begin(generation: generation)
        append(8_000, sample: .nan, generation: generation, to: archive)
        for times: (Double, Double) in [(-1, 0.2), (0.2, 0.2), (0, 0.8), (.nan, 0.2), (0, .infinity)] {
            let id = UUID()
            archive.associate(id, start: times.0, end: times.1, generation: generation)
            XCTAssertFalse(archive.contains(id))
        }
    }

    func testAIOnlySpeaksOrderedExtractsAndKeepsTheRestAvailable() throws {
        let full = "欢迎来到酒店。房间已经准备完毕。祝您旅途愉快。"
        let brief = try XCTUnwrap(SpeechBrief(original: "Welcome. Your room is ready. Enjoy your stay.",
                                              source: .english, translation: full, target: .chinese))
        XCTAssertEqual(brief.selected([2]), "房间已经准备完毕。")
        for unsafe in [[], [0], [4], [2, 2], [3, 2], [1, 2, 3]] { XCTAssertNil(brief.selected(unsafe)) }
        var caption = Caption(id: UUID(), original: "Welcome", targetLanguage: .chinese, sourceLanguage: .english)
        caption.translated = full
        caption.status = .briefed
        XCTAssertEqual(ReadingLine(caption: caption)?.note, "AI 精简播报")
        caption.note = "智能追赶，字幕和重播保留完整译文。"
        XCTAssertEqual(ReadingLine(caption: caption)?.note, caption.note)
        XCTAssertEqual(ReadingLine(caption: caption)?.text, full)
        XCTAssertTrue(ReplayPolicy.needsCatchUp(caption))
        XCTAssertEqual(ReplayPlan.make(from: [caption]).items.first?.text, full)
        caption.lastReplayAt = Date()
        XCTAssertFalse(ReplayPolicy.needsCatchUp(caption))
    }

    func testSensitiveSourceOrTranslationBypassesBriefing() {
        let plain = "欢迎来到酒店。房间已经准备完毕。祝您旅途愉快。"
        for source in ["$120", "Room isn't ready", "at seven", "Friday morning", "unless paid",
                       "Do not sign", "11:30", "checkout tomorrow", "if the key works"] {
            XCTAssertNil(SpeechBrief(original: source, source: .english, translation: plain, target: .chinese))
        }
        for detail in ["不可退款", "明天下午", "七百美元", "免费 2 小时", "九点三十分"] {
            XCTAssertNil(SpeechBrief(original: "Welcome", source: .english, translation: plain + detail, target: .chinese))
        }
        XCTAssertNil(SpeechBrief(original: "Welcome", source: nil, translation: plain, target: .chinese))
    }

    func testCatchUpRemovesOnlyIsolatedFillersAndHonorsSpeechControls() {
        let text = "Um, uh, the price is $120, not $12."
        XCTAssertEqual(SimultaneousPlayback.reducedFillers(text, backlog: 4), "the price is $120, not $12.")
        XCTAssertEqual(SimultaneousPlayback.reducedFillers(text, backlog: 0), text)
        XCTAssertEqual(SimultaneousPlayback.reducedFillers("不，不可以改。", backlog: 4), "不，不可以改。")
        XCTAssertEqual(SimultaneousPlayback.reducedFillers("呃，已经准备好。", backlog: 4), "已经准备好。")
        XCTAssertEqual(SimultaneousPlayback.reducedFillers("um, uh,", backlog: 4), "um, uh,")
        let statement = "The room is ready."
        XCTAssertEqual(SimultaneousPlayback.reducedFillers(statement + " " + statement, backlog: 4), statement)
        let important = "The room is not ready."
        XCTAssertEqual(SimultaneousPlayback.reducedFillers(important + " " + important, backlog: 4), important + " " + important)
        XCTAssertGreaterThan(SimultaneousPlayback.complete.queue.durationLimit, SimultaneousPlayback.catchUp.queue.durationLimit)
        XCTAssertEqual(ReplaySpeed.allCases.map(\.multiplier), [0.75, 1, 1.25])
    }
}

#if os(iOS)
import AVFAudio

final class LivePlaybackIntegrationTests: XCTestCase {
    @MainActor
    func testCacheConsentDoesNotPersistButSpeedAndStrategyDo() throws {
        let name = "AirLive.Originals." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = TranslationViewModel(defaults: defaults)
        XCTAssertFalse(model.originalReplayEnabled)
        model.setOriginalReplayEnabled(true)
        XCTAssertTrue(model.originalReplayEnabled)
        model.playbackStrategy = .concise
        model.replaySpeed = .slower
        let fresh = TranslationViewModel(defaults: defaults)
        XCTAssertFalse(fresh.originalReplayEnabled)
        XCTAssertEqual(fresh.playbackStrategy, .concise)
        XCTAssertEqual(fresh.replaySpeed, .slower)
        model.clearCaptions()
        XCTAssertFalse(model.originalReplayEnabled)
        model.setOriginalReplayEnabled(true)
        model.end()
        XCTAssertFalse(model.originalReplayEnabled)
    }

    func testArchiveReadsConsumedOpeningBuffersOnly() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_000))
        input.frameLength = 4_000
        let channel = try XCTUnwrap(input.floatChannelData?[0])
        channel.initialize(repeating: 0.5, count: 4_000)
        let capture = BufferedMicrophoneAudio(format: format)
        let archive = OriginalSpeechArchive(seconds: 1), generation = UUID(), caption = UUID()
        XCTAssertNil(capture.append(input))
        let recorder = try XCTUnwrap(LivePlaybackRecorder(archive: archive, generation: generation))
        capture.enableOriginalPlayback(recorder)
        var reader = capture.makeReader()
        let value = try await reader.next()
        XCTAssertEqual(value?.frameLength, 4_000)
        archive.associate(caption, start: 0, end: 0.25, generation: generation)
        XCTAssertEqual(archive.clip(caption)?.count, 4_000)
        capture.discard()
    }
}
#endif
