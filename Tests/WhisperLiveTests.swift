import Foundation
import XCTest
@testable import AirPodsTranslator

private actor PreviewTagTrace {
    private(set) var hints: [String?] = []

    func decode(_ clip: TimedSpeechClip, hint: String?) -> TimedHypothesis {
        hints.append(hint)
        return TimedHypothesis(text: "Start now", source: .english, boundaries: [],
                               nextLanguageHint: hint == nil ? "en" : nil)
    }
}

final class WhisperLiveTests: XCTestCase {
    private func clip(_ seconds: Double, start: Int64 = 0) -> TimedSpeechClip {
        let count = Int((seconds * 16_000).rounded())
        return TimedSpeechClip(samples: [Float](repeating: 0.1, count: count), endFrame: start + Int64(count))
    }

    private func text(_ value: String, source: AppLanguage? = .english, words: [TimedWord] = []) -> TimedHypothesis {
        TimedHypothesis(text: value, source: source, boundaries: alignedWordEnds(text: value, words: words, duration: 5),
                        nextLanguageHint: nil)
    }

    func testEarlyPreviewPairAndAdaptiveThrottle() {
        var policy = SpeechPreviewCadence()
        XCTAssertFalse(policy.shouldDecode(clip(0.66), capturedThrough: 0.66, windowLimit: 4))
        XCTAssertTrue(policy.shouldDecode(clip(0.68), capturedThrough: 0.68, windowLimit: 4))
        policy.observeCost(0.12)
        XCTAssertFalse(policy.shouldDecode(clip(0.98), capturedThrough: 0.98, windowLimit: 4))
        XCTAssertTrue(policy.shouldDecode(clip(1.00), capturedThrough: 1, windowLimit: 4))
        policy.observeCost(0.5)
        XCTAssertFalse(policy.shouldDecode(clip(1.50), capturedThrough: 1.50, windowLimit: 4))
        XCTAssertTrue(policy.shouldDecode(clip(2), capturedThrough: 2, windowLimit: 4))
        XCTAssertFalse(policy.shouldDecode(clip(3), capturedThrough: 3.5, windowLimit: 4))
        XCTAssertFalse(policy.shouldDecode(clip(3.55), capturedThrough: 3.55, windowLimit: 4))
        // New VAD can admit six voiced frames. Even this shortest possible
        // utterance must satisfy WhisperKit's strict seek < end - padding.
        XCTAssertGreaterThan(6 * 320, Int(WhisperLivePolicy.endpointPadding * 16_000))
    }

    func testShortDialogueAnswersAndFileEndsSurviveWhisperWindowClipping() throws {
        let silence = [Float](repeating: 0, count: 16_000)
        let answer = [Float](repeating: 0.1, count: 6_400)
        var dialogue = UtteranceWindower(fast: true)
        let spoken = try XCTUnwrap(dialogue.appendTimed(silence + answer + silence).first)
        XCTAssertEqual(spoken.samples.count, 13_760) // 160 ms lead + 400 ms answer + 300 ms pause
        var file = MediaTranslationWindower()
        XCTAssertTrue(file.append(answer, at: 17).isEmpty)
        let tail = try XCTUnwrap(file.finish())
        XCTAssertEqual(tail.start, 17)
        XCTAssertEqual(tail.end, 17.4, accuracy: 0.0001)
        for count in [1_600, 5_600, tail.samples.count, spoken.samples.count, 16_000, 16_001] {
            let clipTime = WhisperLivePolicy.windowClipTime(sampleCount: count, live: false)
            XCTAssertGreaterThan(count, Int(clipTime * 16_000))
        }
        XCTAssertEqual(WhisperLivePolicy.windowClipTime(sampleCount: 80_000, live: false), 1)
        XCTAssertEqual(WhisperLivePolicy.windowClipTime(sampleCount: 80_000, live: true), 0.08)
    }

    func testLanguageReuseExpiresEvenForConsistentlyConfidentSpeech() async {
        let trace = PreviewTagTrace()
        let worker = SpeechPreviewWorker(decode: { await trace.decode($0, hint: $1) }, receive: { _, _ in })
        for end in [0.70, 1.12, 1.58, 2.03, 2.48, 2.94] {
            let input = clip(end)
            let task = await worker.submit(input, capturedThrough: input.end, windowLimit: 4)
            XCTAssertNotNil(task)
            await task?.value
        }
        await worker.endWindow()
        let start = clip(0.8, start: 64_000)
        let next = await worker.submit(start, capturedThrough: start.end, windowLimit: 4)
        await next?.value
        let hints = await trace.hints
        XCTAssertEqual(hints, [nil, "en", nil, "en", "en", nil, nil])
    }

    func testNoLanguageHintAfterLongGapWithinAWindow() async {
        let trace = PreviewTagTrace()
        let worker = SpeechPreviewWorker(decode: { await trace.decode($0, hint: $1) }, receive: { _, _ in })
        for end in [0.8, 2.1] {
            let input = clip(end)
            let task = await worker.submit(input, capturedThrough: input.end, windowLimit: 4)
            await task?.value
        }
        let hints = await trace.hints
        XCTAssertEqual(hints, [nil, nil])
    }

    func testContinuityOnlyBorrowedAfterContiguousHardCut() throws {
        let old = text("Your room")
        XCTAssertNil(WhisperContinuity(clip(3.98), hypothesis: old, windowLimit: 4))
        XCTAssertNil(WhisperContinuity(clip(4), hypothesis: text("Room", source: nil), windowLimit: 4))
        let context = try XCTUnwrap(WhisperContinuity(clip(4), hypothesis: old, windowLimit: 4))
        XCTAssertEqual(context.samples.count, 7_680)
        XCTAssertTrue(context.isAdjacent(to: clip(1, start: 64_000)))
        XCTAssertFalse(context.isAdjacent(to: clip(1, start: 64_320)))
    }

    func testBorrowedWordRemovalKeepsRealRepetitionsAndRetimesTheCurrentWindow() throws {
        let context = try XCTUnwrap(WhisperContinuity(clip(4), hypothesis: text("Check the room."), windowLimit: 4))
        let words = [TimedWord(text: " room", end: 0.44, start: 0),
                     TimedWord(text: " room", end: 0.78, start: 0.48),
                     TimedWord(text: " two", end: 0.98, start: 0.8)]
        let result = text("room room two", words: words)
        let clean = try XCTUnwrap(context.removeBorrowedPrefix(from: result, words: words))
        XCTAssertEqual(clean.text, "room two")
        XCTAssertEqual(clean.boundaries.map(\.characterOffset), [4, 8])
        XCTAssertEqual(clean.boundaries[0].audioEnd, 0.30, accuracy: 0.001)
        let update = clean.update(for: clip(1, start: 64_000), final: true)
        XCTAssertEqual(update.boundaries[1].audioEnd, 4.50, accuracy: 0.001)
        XCTAssertEqual(update.start, 4)
        XCTAssertEqual(update.end, 5)
    }

    func testAmbiguousOverlapAlwaysRequestsStandaloneAudioInsteadOfDroppingText() throws {
        let context = try XCTUnwrap(WhisperContinuity(clip(4), hypothesis: text("Check the room."), windowLimit: 4))
        let words = [TimedWord(text: "room", end: 0.42, start: 0), TimedWord(text: "key", end: 0.9, start: 0.48)]
        XCTAssertNil(context.removeBorrowedPrefix(from: text("room key", source: .korean, words: words), words: words))
        XCTAssertNil(context.removeBorrowedPrefix(from: text("room key"), words: words))
        XCTAssertNil(context.removeBorrowedPrefix(from: text("room", words: [words[0]]), words: [words[0]]))
        let crossing = [TimedWord(text: "room", end: 0.58, start: 0), TimedWord(text: "key", end: 0.88, start: 0.6)]
        XCTAssertNil(context.removeBorrowedPrefix(from: text("room key", words: crossing), words: crossing))
        let different = [TimedWord(text: "new", end: 0.45, start: 0), TimedWord(text: "key", end: 0.96, start: 0.48)]
        XCTAssertNil(context.removeBorrowedPrefix(from: text("new key", words: different), words: different))
        let partial = try XCTUnwrap(WhisperContinuity(clip(4), hypothesis: text("bedroom"), windowLimit: 4))
        XCTAssertNil(partial.removeBorrowedPrefix(from: text("room key", words: words), words: words))
    }

    func testHighQualityReviewsAWeakSpanOnlyWithinTheTimeBudget() {
        func allows(_ speed: InterpretationSpeed, _ lag: Double) -> Bool {
            WhisperLivePolicy.mayRefine(text: "Please hold my bags", average: -0.31,
                                        language: .english, duration: 2, elapsed: 0.2,
                                        captureLag: lag, speed: speed, weakest: -0.76)
        }
        XCTAssertTrue(allows(.accurate, 0.1))
        XCTAssertFalse(allows(.balanced, 0.1))
        XCTAssertFalse(allows(.accurate, 0.8))
    }

    func testRefinementRequiresTimeAndNeverSubstitutesNumbersOrNegation() {
        func allowed(_ value: String, elapsed: Double = 0.1, lag: Double = 0.1, confidence: Float = -0.8) -> Bool {
            WhisperLivePolicy.mayRefine(text: value, average: confidence, language: .english, duration: 2,
                                        elapsed: elapsed, captureLag: lag)
        }
        XCTAssertTrue(allowed("Hold my bags"))
        XCTAssertFalse(allowed("Hold my bags", elapsed: 0.5))
        XCTAssertFalse(allowed("Hold my bags", lag: 0.6))
        XCTAssertFalse(allowed("Hold my bags", confidence: -0.2))
        for value in ["Not today", "Hold 16 bags", "I can't", "Pay thirty", "It's $150", "不要付款"] {
            XCTAssertFalse(allowed(value))
        }
        func prefer(_ original: String, _ second: String, score: Float = -0.4) -> Bool {
            WhisperLivePolicy.preferRetry(original: original, average: -0.8, retry: second, retryAverage: score)
        }
        XCTAssertTrue(prefer("Hold my bugs", "Hold my bags"))
        XCTAssertFalse(prefer("Hold my bugs", "Hold my bags", score: -0.75))
        XCTAssertFalse(prefer("Hold my bags", "Hold bags"))
        XCTAssertFalse(prefer("My bill is $20", "My bill is $30"))
        XCTAssertFalse(prefer("The room is ready", "The room is not ready"))
    }

    func testRefinementPreservesKoreanNegationAndShortWordsInBothDirections() {
        func korean(_ text: String) -> Bool {
            WhisperLivePolicy.mayRefine(text: text, average: -0.8, language: .korean,
                                        duration: 2, elapsed: 0.1, captureLag: 0.1)
        }
        XCTAssertFalse(korean("저는 안 갑니다"))
        XCTAssertFalse(korean("안, 갑니다"))
        XCTAssertTrue(korean("안녕하세요"))
        func prefer(_ first: String, _ second: String) -> Bool {
            WhisperLivePolicy.preferRetry(original: first, average: -0.8, retry: second, retryAverage: -0.4)
        }
        for (longer, shorter) in [("저는 안 갑니다", "저는 갑니다"), ("I need a room", "I need room"),
                                  ("我想买车票", "我想买票"), ("我想买车票", "我买车票")] {
            XCTAssertFalse(prefer(longer, shorter))
            XCTAssertFalse(prefer(shorter, longer))
        }
        XCTAssertTrue(prefer("Plese hold my bag", "Please hold my bag"))
        XCTAssertTrue(prefer("Hold my bugs", "Hold my bags"))
    }

    @MainActor func testFinalDrainKeepsCaptureResponsiveAndOrdersWindows() async throws {
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        var events: [Bool] = []
        var delivered: [String] = []
        let worker = SpeechPreviewWorker(decodeLive: { clip, hint, context, final in
            XCTAssertTrue(final)
            XCTAssertNil(hint)
            if clip.start == 0 {
                started.continuation.yield(())
                for await _ in gate.stream { break }
                return TimedHypothesis(text: "first", source: .english, boundaries: [], nextLanguageHint: nil)
            }
            XCTAssertEqual(context?.endFrame, 64_000)
            return nil
        }, captured: { 5 }, onWindow: { events.append($0) }, receive: { update, _ in
            XCTAssertTrue(update.isFinal)
            delivered.append(update.text)
        })
        try await worker.ingest([clip(4)], partial: nil, windowLimit: 4)
        for await _ in started.stream { break }
        // This read returns before the model is released and does not queue
        // stale previews while a final owns the decoder.
        try await worker.ingest([], partial: clip(0.8, start: 64_000), windowLimit: 4)
        XCTAssertEqual(events, [true])
        XCTAssertTrue(delivered.isEmpty)
        gate.continuation.finish()
        started.continuation.finish()
        try await worker.ingest([clip(1, start: 64_000)], partial: nil, windowLimit: 4)
        try await worker.finish()
        XCTAssertEqual(events, [true, true, false])
        XCTAssertEqual(delivered, ["first", ""])
    }

    func testFinalErrorsReachTheListener() async throws {
        let worker = SpeechPreviewWorker(decodeLive: { _, _, _, _ in
            throw PipelineError.message("test failure")
        }, captured: { 2 }, onWindow: { _ in }, receive: { _, _ in XCTFail("No result from a failed decoder") })
        try await worker.ingest([clip(2)], partial: nil, windowLimit: 4)
        do { try await worker.finish(); XCTFail("Expected decoder failure") }
        catch let error as PipelineError { XCTAssertEqual(error, .message("test failure")) }
    }
}
