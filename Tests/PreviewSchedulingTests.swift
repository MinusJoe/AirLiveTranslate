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
    func testMultipleSemanticBreaksWhileEarlierSpeechIsPlaying() throws {
        let source = "Our guests have arrived and their luggage is ready for collection."
        let first = "客人已经抵达酒店"
        let second = "行李已经送到大厅"
        let third = "前台正在准备房卡"
        let final = [first, second, third, "请稍等。"].joined(separator: "\n")
        var stream = StreamSpeechLead()
        XCTAssertNil(stream.observe(first + "\n行李", original: source, language: .chinese))
        XCTAssertEqual(stream.observe(first + "\n行李已经", original: source, language: .chinese), first)
        XCTAssertTrue(stream.modelBoundary)
        XCTAssertNil(stream.next(original: source, language: .chinese))
        stream.scheduled(at: 10)
        stream.push(first + "\n" + second + "\n前台")
        stream.push(first + "\n" + second + "\n" + third + "\n请")
        stream.push(final)
        XCTAssertEqual(stream.next(original: source, language: .chinese), second)
        XCTAssertEqual(stream.reconcile(final), .tail(second + "\n" + third + "\n请稍等。"))
        stream.scheduled(at: 11)
        XCTAssertEqual(stream.next(original: source, language: .chinese), third)
        stream.scheduled(at: 12)
        XCTAssertEqual(stream.scheduledAt, 10)
        XCTAssertNil(stream.next(original: source, language: .chinese))
        XCTAssertEqual(stream.reconcile(final), .tail("请稍等。"))
        XCTAssertEqual(stream.reconcile(first + second + third + "请稍等。"), .tail("请稍等。"))
        XCTAssertEqual(StreamSpeechLead.presentation(final, language: .chinese), first + second + third + "请稍等。")
        XCTAssertEqual(stream.reconcile("客人仍在路上。"), .corrected)
    }

    func testRepeatedClausesAdvanceByPositionAndInterruptionsDoNotReplay() {
        var stream = StreamSpeechLead()
        let source = "Please wait here."
        let repeated = "Please wait here."
        let full = repeated + " " + repeated + " We are checking."
        stream.push(repeated + " Ple")
        stream.push(repeated + " " + repeated + " We")
        XCTAssertEqual(stream.next(original: source, language: .english), repeated)
        stream.scheduled(at: 4)
        stream.push(full)
        XCTAssertEqual(stream.next(original: source, language: .english), repeated)
        XCTAssertEqual(stream.reconcile(full), .tail(repeated + " We are checking."))
        stream.scheduled(at: 5)
        XCTAssertEqual(stream.reconcile(full), .tail("We are checking."))
        stream.interrupt()
        XCTAssertEqual(stream.reconcile(full), .corrected)
    }

    func testModelBreaksCannotForceAnIncompleteClauseOrPriceIntoSpeech() {
        for pair in [("We have decided to", "move the meeting"), ("A room costs $80", "including breakfast"),
                     ("This is not allowed", "under these rules"), ("If your car is ready", "please wait")] {
            var stream = StreamSpeechLead()
            stream.push(pair.0 + "\n" + pair.1)
            stream.push(pair.0 + "\n" + pair.1 + " here")
            XCTAssertNil(stream.next(original: "Please listen carefully", language: .english))
        }
        XCTAssertEqual(StreamSpeechLead.presentation("我们使用 Swift\nUI", language: .chinese), "我们使用 Swift UI")
    }

    func testSafeLeadCanPlayBeforeSensitiveTailArrives() {
        var lead = StreamSpeechLead()
        let source = "The room is ready and the deposit is 150 dollars."
        XCTAssertNil(lead.observe("The room is ready and", original: source, language: .english))
        XCTAssertEqual(lead.observe("The room is ready. The deposit", original: source, language: .english),
                       "The room is ready.")
        lead.scheduled(at: 2)
        XCTAssertEqual(lead.reconcile("The room is ready. The deposit is 150 dollars."),
                       .tail("The deposit is 150 dollars."))
    }

    func testLocalTaggerRequiresIndependentPredicateAndObject() {
        XCTAssertTrue(LocalClauseAdvisor.complete([.subject, .verb, .other, .subject]))
        XCTAssertFalse(LocalClauseAdvisor.complete([.subject, .other, .object]))
        XCTAssertFalse(LocalClauseAdvisor.complete([.verb, .object, .subject]))
        XCTAssertFalse(LocalClauseAdvisor.complete([.subject, .verb, .other]))
    }

    @MainActor
    func testIncrementalDraftUsesOnlyStableClauseAndCannotBecomeAnExactCacheEntry() async throws {
        var requests: [String] = []
        var displays: [String] = []
        let worker = LocalPreviewTranslator(translate: { input in
            requests.append(input.original)
            return requests.count == 1 ? "房间准备好了" : "请进"
        }, cancelSession: {}, display: { displays.append($0) })
        let first = try XCTUnwrap(LocalPreviewText("Your room is ready", source: .english, target: .chinese))
        let task = try XCTUnwrap(worker.submit(first))
        await task.value
        let next = try XCTUnwrap(LocalPreviewText("Your room is ready, you can enter", source: .english, target: .chinese))
        let more = try XCTUnwrap(worker.submit(next))
        await more.value
        XCTAssertEqual(requests, [first.original, "you can enter"])
        XCTAssertTrue(worker.isIncremental)
        XCTAssertEqual(displays.last, "房间准备好了　请进")
        worker.clear()
        XCTAssertFalse(worker.isIncremental)
        let fresh = try XCTUnwrap(worker.submit(next))
        await fresh.value
        XCTAssertEqual(requests.last, next.original)
    }

    func testLanguageLockDebouncesSpeculationWithoutBlockingRealSwitches() {
        var lock = ListeningLanguageLock()
        func read(_ language: AppLanguage, _ start: Double, _ end: Double, final: Bool) -> Bool {
            lock.accepts(.init(text: "speech", isFinal: final, start: start, end: end), language: language)
        }
        XCTAssertTrue(read(.english, 0, 2, final: true))
        XCTAssertTrue(read(.english, 2, 4, final: true))
        XCTAssertEqual(lock.preferred, .english)
        XCTAssertFalse(read(.japanese, 4, 4.6, final: false))
        XCTAssertFalse(read(.japanese, 4, 4.6, final: false))
        XCTAssertTrue(read(.japanese, 4, 4.9, final: false))
        XCTAssertTrue(read(.korean, 4, 5, final: true))
        XCTAssertNil(lock.preferred)
        XCTAssertTrue(read(.korean, 5, 6, final: true))
        XCTAssertEqual(lock.preferred, .korean)
        XCTAssertTrue(read(.english, 16, 17, final: false))
        XCTAssertNil(lock.preferred)
    }

    func testLeadReconciliationSeparatesQueuedAndActuallyScheduledPlayback() {
        var lead = StreamSpeechLead()
        let original = "The room is ready and the luggage has arrived."
        let head = "房间已经准备好了。"
        let final = head + "行李已经送到了。"
        XCTAssertNil(lead.observe(head + "行李", original: original, language: .chinese))
        XCTAssertEqual(lead.observe(head + "行李已经", original: original, language: .chinese), head)
        XCTAssertEqual(lead.reconcile(final), .full)
        lead.scheduled(at: 10)
        XCTAssertNil(lead.observe(final, original: original, language: .chinese))
        XCTAssertEqual(lead.reconcile(final), .tail("行李已经送到了。"))
        XCTAssertEqual(lead.reconcile(head), .complete)
        XCTAssertEqual(lead.reconcile("房间没有准备好。"), .corrected)
        lead.interrupt()
        XCTAssertEqual(lead.reconcile(final), .corrected)
    }

    func testLeadHoldsSensitiveFactsAndUnstableOrUnfinishedText() {
        for source in ["Do not enter", "Gate 17", "Is it ready?", "The fee is higher"] {
            var lead = StreamSpeechLead()
            XCTAssertNil(lead.observe("The room is ready. Please", original: source, language: .english))
            XCTAssertNil(lead.observe("The room is ready. Please enter", original: source, language: .english))
        }
        var lead = StreamSpeechLead()
        XCTAssertNil(lead.observe("The room is ready. Please", original: "房间好了", language: .english))
        XCTAssertNil(lead.observe("The room is closed. Please wait", original: "房间好了", language: .english))
        XCTAssertEqual(lead.observe("The room is closed. Please wait outside", original: "房间好了", language: .english),
                       "The room is closed.")
    }

    func testLatencyMatchingKeepsOnlyFirstAudioAndBoundsHistory() throws {
        var history = ListeningLatency()
        var segment = SpeechSegment(text: "Welcome", start: 0, end: 1, committedAtUptime: 11)
        segment.audioEndUptime = 10
        history.begin(segment, at: 11.25)
        history.record(.token, id: segment.id, at: 11.5)
        history.record(.audio, id: segment.id, at: 12)
        history.record(.audio, id: segment.id, at: 16)
        history.record(.final, id: UUID(), at: 18)
        XCTAssertNil(history.latest?.final)
        history.record(.final, id: segment.id, at: 13)
        XCTAssertEqual(history.percentile(0.5, audio: true), 2)
        XCTAssertEqual(history.percentile(0.9, audio: false), 3)
        history.discard([segment.id])
        XCTAssertNil(history.latest)
        for n in 1...61 {
            var item = SpeechSegment(text: "test", start: 0, end: 1, committedAtUptime: 0)
            item.audioEndUptime = 0
            history.begin(item, at: 0)
            history.record(.final, id: item.id, at: Double(n))
        }
        XCTAssertEqual(history.samples.count, 60)
        XCTAssertEqual(history.percentile(0.9, audio: false), 55)
        XCTAssertNil(history.percentile(0.9, audio: true))
    }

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
    func testRollingDraftSurvivesSafeGrowthButClearsOnContradiction() async throws {
        var rendered: [String] = []
        let worker = LocalPreviewTranslator(translate: { $0.original }, cancelSession: {},
                                            display: { rendered.append($0) })
        func input(_ text: String) throws -> LocalPreviewText {
            try XCTUnwrap(LocalPreviewText(text, source: .english, target: .chinese))
        }
        let first = try input("Welcome to our hotel")
        let task = try XCTUnwrap(worker.submit(first))
        await task.value
        let next = try input("Welcome to our hotel lobby")
        let second = try XCTUnwrap(worker.submit(next))
        XCTAssertEqual(worker.visible, first)
        await second.value
        XCTAssertEqual(rendered, [first.original, next.original])
        XCTAssertFalse(next.canRoll(into: try input(next.original + " but wait")))
        XCTAssertFalse(next.canRoll(into: try input(next.original + " 123")))
        let revised = try XCTUnwrap(worker.submit(input(next.original + " not the restaurant")))
        XCTAssertNil(worker.visible)
        XCTAssertEqual(rendered.last, "")
        await revised.value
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
