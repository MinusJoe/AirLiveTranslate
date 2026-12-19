import Foundation
import XCTest
@testable import AirPodsTranslator

private actor LanguageProbe {
    var hints: [String?] = []

    func decode(_ clip: TimedSpeechClip, _ hint: String?) -> TimedHypothesis {
        hints.append(hint)
        return TimedHypothesis(text: "hello", source: .english,
                               boundaries: [.init(characterOffset: 5, audioEnd: 0.6)], nextLanguageHint: "en")
    }
}

final class PreviewSchedulingTests: XCTestCase {
    @MainActor
    func testContinuousMicrophoneWindowEmitsHotelClauseBeforeForcedFinal() async throws {
        var windower = UtteranceWindower(fast: true)
        var stream = AutomaticInterpretationStream()
        var early: [CommittedSegment] = []
        let worker = SpeechPreviewWorker(decode: { clip, _ in
            let text = clip.end < 1.5 ? "Welcome to our hotel, your" : "Welcome to our hotel, your room is ready"
            return TimedHypothesis(text: text, source: .english, boundaries: [], nextLanguageHint: "en")
        }, receive: { update, source in
            early += stream.process(update, source: source, target: .chinese, now: update.end).segments
        })
        for frames in [16_000, 12_800] {
            XCTAssertTrue(windower.appendTimed(Array(repeating: 0.1, count: frames)).isEmpty)
            let clip = try XCTUnwrap(windower.partialClip)
            let task = await worker.submit(clip, capturedThrough: clip.end, windowLimit: windower.maximumSeconds)
            await task?.value
        }
        XCTAssertEqual(early.map(\.segment.text), ["Welcome to our hotel"])
        let finalClip = try XCTUnwrap(windower.appendTimed(Array(repeating: 0.1, count: 35_200)).first)
        await worker.endWindow()
        let final = stream.process(.init(text: "Welcome to our hotel, your room is ready for you.",
                                         isFinal: true, start: finalClip.start, end: finalClip.end),
                                   source: .english, target: .chinese, now: finalClip.end)
        XCTAssertEqual(final.confirmedIDs, early.map(\.segment.id))
        XCTAssertEqual(final.segments.map(\.segment.text), ["your room is ready for you."])
    }

    @MainActor
    func testSlowLocalTranslationSkipsStaleAffirmativeAndCoalescesLaterDrafts() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        var calls: [String] = []
        var rendered: [String] = []
        let worker = LocalPreviewTranslator(translate: { input in
            calls.append(input.original)
            if calls.count == 1 {
                started.continuation.yield(())
                for await _ in release.stream { break }
                return "您是"
            }
            return "您不可以进入"
        }, cancelSession: { XCTFail("Growing text must not recreate the local session") },
           display: { rendered.append($0) })
        func input(_ text: String) throws -> LocalPreviewText {
            try XCTUnwrap(LocalPreviewText(text, source: .english, target: .chinese))
        }
        let first = try input("You are")
        let last = try input("You are not allowed to enter")
        let task = try XCTUnwrap(worker.submit(first))
        for await _ in started.stream { break }
        worker.submit(try input("You are not"))
        worker.submit(last)
        release.continuation.finish()
        started.continuation.finish()
        await task.value
        XCTAssertEqual(calls, [first.original, last.original])
        XCTAssertEqual(rendered, ["您不可以进入"])
        XCTAssertEqual(worker.visible, last)
        XCTAssertNil(worker.submit(last))
        worker.clear()
        XCTAssertEqual(rendered.last, "")
        XCTAssertNil(worker.visible)
    }

    @MainActor
    func testLateTranslationCannotOverwriteAnIdenticalDraftInANewSession() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        var cancelled = 0
        var rendered: [String] = []
        let worker = LocalPreviewTranslator(translate: { _ in
            if cancelled > 0 { return "新结果" }
            started.continuation.yield(())
            for await _ in release.stream { break }
            return "过期结果"
        }, cancelSession: { cancelled += 1 }, display: { rendered.append($0) })
        let input = try XCTUnwrap(LocalPreviewText("Welcome to our hotel", source: .english, target: .chinese))
        let old = try XCTUnwrap(worker.submit(input))
        for await _ in started.stream { break }
        worker.clear(release: true)
        let fresh = try XCTUnwrap(worker.submit(input))
        await fresh.value
        release.continuation.finish()
        started.continuation.finish()
        await old.value
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(rendered, ["新结果"])
        XCTAssertEqual(worker.visible, input)
    }

    func testPreviewTextDoesNotCrossLanguageChangesRevisionsOrAmounts() throws {
        func preview(_ text: String, from: AppLanguage? = .english, to: AppLanguage = .chinese) -> LocalPreviewText? {
            LocalPreviewText(text, source: from, target: to)
        }
        XCTAssertNil(preview("Hello", from: nil))
        XCTAssertNil(preview("你好，欢迎光临", from: .chinese))
        XCTAssertNil(preview("£12.34"))
        let early = try XCTUnwrap(preview("the room is ready"))
        XCTAssertTrue(early.isPrefix(of: try XCTUnwrap(preview("the room is ready for you"))))
        XCTAssertFalse(early.isPrefix(of: try XCTUnwrap(preview("the room is not ready"))))
        let permission = try XCTUnwrap(preview("You can"))
        XCTAssertFalse(permission.isPrefix(of: try XCTUnwrap(preview("You can’t enter"))))
        XCTAssertFalse(early.isPrefix(of: try XCTUnwrap(preview("the room is ready", to: .japanese))))
        let price = try XCTUnwrap(preview("it costs 12"))
        for change in ["it costs 120", "it costs 12.50", "it costs 12,50"] {
            XCTAssertFalse(price.isPrefix(of: try XCTUnwrap(preview(change))))
        }
        let japanese = try XCTUnwrap(preview("お部屋は", from: .japanese))
        XCTAssertTrue(japanese.isPrefix(of: try XCTUnwrap(preview("お部屋はこちらです", from: .japanese))))
    }

    func testReadingModeExplainsOriginalWithoutTranslation() {
        var caption = Caption(id: UUID(), original: "Hello", targetLanguage: .chinese, sourceLanguage: .english)
        caption.status = .originalOnly
        caption.note = "语种未确定"
        XCTAssertEqual(ReadingLine(caption: caption)?.note, caption.note)
    }

    func testFirstCaptionAndPlaybackTimingMustDescribeTheSameUtterance() throws {
        var segment = SpeechSegment(text: "Room ready", start: 0, end: 2)
        segment.audioEndUptime = 50
        var timing = try XCTUnwrap(FirstInterpretationTiming(segment: segment, translatedAt: 50.75))
        XCTAssertEqual(timing.captionSeconds, 0.75)
        timing.scheduled(id: UUID(), at: 51)
        XCTAssertNil(timing.playbackSeconds)
        timing.scheduled(id: segment.id, at: 51.25)
        timing.scheduled(id: segment.id, at: 53)
        XCTAssertEqual(timing.playbackSeconds, 1.25)
    }

    private func clip(_ length: Int, start: Int = 0) -> TimedSpeechClip {
        TimedSpeechClip(samples: [Float](repeating: 0.1, count: length), endFrame: Int64(length + start))
    }

    func testHighConfidenceTagIsReusedOnlyOnceWithinWindow() async {
        XCTAssertNil(SpokenLanguage.previewHint(tag: "en", logProbability: log(Float(0.8))))
        XCTAssertNil(SpokenLanguage.previewHint(tag: "unknown", logProbability: 0))
        XCTAssertNil(SpokenLanguage.previewHint(tag: "ja", logProbability: .nan))
        XCTAssertEqual(SpokenLanguage.previewHint(tag: "zh", logProbability: log(Float(0.95))), "zh")
        let probe = LanguageProbe()
        let worker = SpeechPreviewWorker(decode: { await probe.decode($0, $1) }, receive: { update, source in
            XCTAssertFalse(update.isFinal)
            XCTAssertEqual(source, .english)
            XCTAssertEqual(update.boundaries.first?.audioEnd, update.start + 0.6)
        })
        for input in [clip(16_000), clip(26_240), clip(36_480), clip(16_000, start: 68_000)] {
            let task = await worker.submit(input, capturedThrough: input.end, windowLimit: 4)
            XCTAssertNotNil(task)
            await task?.value
        }
        let calls = await probe.hints
        XCTAssertEqual(calls, [nil, "en", nil, nil])
    }

    func testEndpointCancelsPendingPreviewEvenIfTheModelReturnsLate() async {
        let entered = AsyncStream<Void>.makeStream()
        let unblock = AsyncStream<Void>.makeStream()
        let worker = SpeechPreviewWorker(decode: { _, _ in
            entered.continuation.yield(())
            for await _ in unblock.stream { break }
            return TimedHypothesis(text: "obsolete", source: .english, boundaries: [], nextLanguageHint: nil)
        }, receive: { _, _ in XCTFail("A canceled preview must not reach the screen or translator") })
        let task = await worker.submit(clip(16_000), capturedThrough: 1, windowLimit: 4)
        guard let task else { return XCTFail("First preview should start after one second") }
        for await _ in entered.stream { break }
        let overlapping = await worker.submit(clip(32_000), capturedThrough: 2, windowLimit: 4)
        XCTAssertNil(overlapping)
        await worker.endWindow()
        unblock.continuation.finish()
        entered.continuation.finish()
        await task.value
        XCTAssertTrue(task.isCancelled)
    }

    func testCounterAndReadingModeSharePendingTranslation() throws {
        var row = DialogueEntry(id: UUID(), original: "Hello", translated: "", party: .guest(0),
                                sourceLanguage: .english, translatedLanguage: .chinese, partnerLanguage: .english,
                                translationPending: true)
        let counter = CounterText(row, fallbackPartner: .english)
        XCTAssertEqual(counter.foreign, "Hello")
        XCTAssertNil(counter.homeText)
        XCTAssertFalse(counter.needsSupplement)
        XCTAssertEqual(ReadingLine(entry: row, time: nil)?.note, "翻译中")
        row.translationPending = false
        row.translationNotice = "网络不可用"
        XCTAssertFalse(CounterText(row, fallbackPartner: .english).needsSupplement)
        row.translationNotice = nil
        row.translated = "你好"
        XCTAssertEqual(CounterText(row, fallbackPartner: .english).homeText, "你好")
        XCTAssertEqual(ReadingLine(entry: row, time: nil)?.text, "你好")
        XCTAssertFalse(CounterText(row, fallbackPartner: .english).needsSupplement)
    }
}
