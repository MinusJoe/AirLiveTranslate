import Foundation
import XCTest
#if os(iOS)
import AVFAudio
#endif
@testable import AirPodsTranslator

final class DialogueStartupTests: XCTestCase {
    func testOnlyACompleteLocalSetCanStartBeforeModelWarmup() {
        for required in [2, 4] {
            for ready in 0...required {
                let plan = DialogueStartup(enrollment: false, restoring: false, required: required, onDevice: ready)
                XCTAssertEqual(plan, ready == required ? .captureThenPrepare : .prepareThenCapture)
            }
        }
        XCTAssertEqual(DialogueStartup(enrollment: false, restoring: false, required: 0, onDevice: 0),
                       .prepareThenCapture)
        XCTAssertEqual(DialogueStartup(enrollment: true, restoring: false, required: 1, onDevice: 1),
                       .prepareThenCapture)
        XCTAssertEqual(DialogueStartup(enrollment: false, restoring: true, required: 2, onDevice: 0), .resume)
    }

    func testSuccessfulMemoryAttributionDoesNotBlockCounterSupplement() {
        var row = DialogueEntry(id: UUID(), original: "ありがとうございます", translated: "Thank you",
                                kind: .reply(.english), party: .wearer, sourceLanguage: .japanese,
                                translatedLanguage: .english, partnerLanguage: .english,
                                translationNotice: "个人记忆 · 同句")
        let counter = CounterText(row, fallbackPartner: .english)
        XCTAssertEqual(counter.foreign, "Thank you")
        XCTAssertTrue(counter.needsSupplement)
        row.translated = ""
        row.translationNotice = "翻译失败"
        XCTAssertFalse(CounterText(row, fallbackPartner: .english).needsSupplement)
    }

    func testExactMemoryShowsCorrectionWithoutChangingOriginalOrAcceptingLateResult() throws {
        let heard = "Please hold my bugs"
        let saved = PersonalTranslationEntry(source: .english, target: .chinese, original: heard,
                                             corrected: "Please hold my bags", translated: "请替我保管行李")
        var history = DialogueTranscript(existing: [])
        let line = GroupUtterance(text: heard, source: .english, embedding: nil, mixed: false)
        let direction = GroupDirection(source: .english, partner: .english, party: .guest(0),
                                       enrolled: false, mixed: false)
        let id = history.addSpoken(line, translation: "", party: .guest(0), direction: direction,
                                   partner: .english, pending: true)
        func job(_ original: String) -> DialogueTranslationJob {
            .init(id: id, original: original, pair: .standard, capture: UUID(), automaticHeadphones: true, queuedAt: 0)
        }
        let current = job(heard)
        let match = PersonalTranslationMatch(entry: saved, query: heard, isExact: true)
        let notice = current.memoryNotice(match, translation: saved.translated)
        XCTAssertEqual(notice, "个人记忆 · 依据「Please hold my bags」翻译")
        XCTAssertFalse(history.finishTranslation(job("Obsolete"), text: "过期结果"))
        XCTAssertTrue(history.finishTranslation(current, text: saved.translated, notice: notice))
        XCTAssertFalse(history.finishTranslation(current, text: "另一个迟到结果"))
        let row = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(row.original, heard)
        XCTAssertEqual(row.translated, saved.translated)
        XCTAssertEqual(row.translationNotice, notice)
        let exact = PersonalTranslationMatch(entry: saved, query: saved.corrected, isExact: true)
        XCTAssertEqual(job(saved.corrected).memoryNotice(exact, translation: saved.translated), "个人记忆 · 同句")
        XCTAssertNil(current.memoryNotice(exact, translation: saved.translated))
        XCTAssertNil(current.memoryNotice(.init(entry: saved, query: heard, isExact: false), translation: saved.translated))
    }

    func testIdleWorkerCannotUseOldOnlineAuthorizationAfterGoingOfflineOrSwitchingProfile() {
        let old = TranslationProfile(connection: MeetingConnection(baseURL: "https://one.invalid/v1", model: "first"),
                                     instructions: "A", automaticFallback: true)
        let changed = TranslationProfile(connection: old.connection, instructions: "B", automaticFallback: true)
        let local = TranslationProfile(connection: nil, instructions: "", automaticFallback: false)
        XCTAssertTrue(DialogueStartup.permitsText(old, current: old, localOnly: false))
        XCTAssertFalse(DialogueStartup.permitsText(old, current: old, localOnly: true))
        XCTAssertFalse(DialogueStartup.permitsText(old, current: changed, localOnly: false))
        XCTAssertFalse(DialogueStartup.permitsText(old, current: local, localOnly: false))
        XCTAssertTrue(DialogueStartup.permitsText(local, current: local, localOnly: true))
        XCTAssertTrue(DialogueStartup.permitsText(local, current: old, localOnly: false))
    }

    #if os(iOS)
    private func block(_ format: AVAudioFormat, marker: Float) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320))
        buffer.frameLength = 320
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for index in 0..<320 { samples[index] = marker }
        return buffer
    }

    func testOpeningAndSubsequentSpeechHaveOneReaderWithoutAReplayGap() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let fifo = BufferedMicrophoneAudio(format: format)
        for i in 0..<150 { XCTAssertNil(fifo.append(try block(format, marker: Float(i)))) }
        XCTAssertEqual(fifo.queuedSeconds, 3, accuracy: 0.0001)
        try fifo.validateOpening(allowFinishedInput: false)
        var reader = fifo.makeReader()
        for i in 0..<180 {
            if i < 30 { XCTAssertNil(fifo.append(try block(format, marker: Float(i + 150)))) }
            let pcm = try await reader.next()
            XCTAssertEqual(pcm?.floatChannelData?[0][319], Float(i))
        }
        XCTAssertEqual(fifo.queuedSeconds, 0)
        XCTAssertEqual(fifo.capturedSeconds, 3.6, accuracy: 0.0001)
        fifo.finishInput()
        let end = try await reader.next()
        XCTAssertNil(end)
    }

    func testHandoffSealsTheOpeningWithoutAcceptingSamplesFromTheNextDevice() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let old = BufferedMicrophoneAudio(format: format)
        XCTAssertNil(old.append(try block(format, marker: 1)))
        old.finishInput()
        XCTAssertNil(old.append(try block(format, marker: 2)))
        XCTAssertThrowsError(try old.validateOpening(allowFinishedInput: false))
        try old.validateOpening(allowFinishedInput: true)
        var reader = old.makeReader()
        let pcm = try await reader.next()
        XCTAssertEqual(pcm?.floatChannelData?[0][0], 1)
        let end = try await reader.next()
        XCTAssertNil(end)
        XCTAssertEqual(old.capturedSeconds, 0.02, accuracy: 0.0001)
    }

    func testCancelledOrOverflowedOpeningCannotReplaceEarlierConversation() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let pcm = try block(format, marker: 1)
        let cancelled = BufferedMicrophoneAudio(format: format)
        XCTAssertNil(cancelled.append(pcm))
        cancelled.finishInput()
        cancelled.discard()
        XCTAssertEqual(cancelled.queuedSeconds, 0)
        XCTAssertThrowsError(try cancelled.validateOpening(allowFinishedInput: true))
        for fifo in [BufferedMicrophoneAudio(format: format, seconds: 0.02),
                     BufferedMicrophoneAudio(format: format, byteLimit: 1_280),
                     BufferedMicrophoneAudio(format: format, blockLimit: 1)] {
            XCTAssertNil(fifo.append(pcm))
            XCTAssertNotNil(fifo.append(pcm))
            XCTAssertEqual(fifo.queuedSeconds, 0)
            XCTAssertThrowsError(try fifo.validateOpening(allowFinishedInput: true)) { error in
                XCTAssertTrue(error is PipelineError)
            }
        }
    }
    #endif
}
