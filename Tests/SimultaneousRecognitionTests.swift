import XCTest
@testable import AirPodsTranslator

final class SimultaneousRecognitionTests: XCTestCase {
    private let left = "The room is ready"
    private let rest = " but breakfast starts at seven"

    private func partial(_ tail: String, end: Double, cut: Double = 1.5) -> RecognitionUpdate {
        .init(text: left + tail, isFinal: false, start: 0, end: end,
              boundaries: [.init(characterOffset: left.count, audioEnd: cut)])
    }

    func testContinuousSpeechStartsBeforeFinalAndFinishesOnlyTheTail() throws {
        var engine = StreamingCommitter(lowLatencyEnabled: false, language: .english, simultaneous: true)
        let one = partial(rest, end: 2.4)
        XCTAssertTrue(engine.process(one, now: 2.4).segments.isEmpty)
        XCTAssertTrue(engine.process(one, now: 2.9).segments.isEmpty)
        let next = engine.process(partial(rest + " tomorrow", end: 3.0), now: 3)
        let said = try XCTUnwrap(next.segments.first)
        XCTAssertTrue(said.isProvisional)
        XCTAssertEqual(said.segment.text, left)
        let final = engine.process(.init(text: left + rest + " tomorrow.", isFinal: true, start: 0, end: 3.4), now: 3.4)
        XCTAssertEqual(final.confirmedIDs, [said.segment.id])
        XCTAssertEqual(final.segments.map(\.segment.text), ["but breakfast starts at seven tomorrow."])
        var ordinary = StreamingCommitter()
        for i in 0..<4 { XCTAssertTrue(ordinary.process(one, now: Double(i)).segments.isEmpty) }
    }

    func testWholeEarlierClipCanConfirmPrefixWithoutGuessingWordTimes() {
        var stream = AutomaticInterpretationStream()
        _ = stream.process(.init(text: left + ".", isFinal: false, start: 0, end: 1.5), source: .english, target: .chinese, now: 1.5)
        let early = stream.process(.init(text: left + rest, isFinal: false, start: 0, end: 2.5),
                                   source: .english, target: .chinese, now: 2.5)
        XCTAssertEqual(early.segments.first?.segment.text, left)
        XCTAssertEqual(early.segments.first?.segment.end, 1.5)
        let final = RecognitionUpdate(text: left + rest, isFinal: true, start: 0, end: 3)
        let done = stream.process(final, source: .english, target: .chinese, now: 3)
        XCTAssertEqual(done.confirmedIDs, early.segments.map(\.segment.id))
        XCTAssertEqual(done.segments.map(\.segment.text), ["but breakfast starts at seven"])
        XCTAssertTrue(stream.process(final, source: .english, target: .chinese, now: 3.1).segments.isEmpty)
    }

    func testARepeatedTimedPrefixCanCommitAsSoonAsNextPropositionAppears() {
        var engine = StreamingCommitter(language: .english, simultaneous: true)
        XCTAssertTrue(engine.process(partial(" but breakfast", end: 2.1), now: 2.1).segments.isEmpty)
        let early = engine.process(partial(rest, end: 2.8), now: 2.8)
        XCTAssertEqual(early.segments.map(\.segment.text), [left])
        let changed = engine.process(.init(text: "The room is not ready" + rest, isFinal: true, start: 0, end: 3.1), now: 3.1)
        XCTAssertEqual(changed.revisedIDs, early.segments.map(\.segment.id))
        XCTAssertEqual(changed.segments.first?.subtitleOnly, true)
    }

    func testFinalWithShortenedAudioRangeKeepsTheRemainingWords() {
        var engine = StreamingCommitter(language: .english, simultaneous: true)
        _ = engine.process(partial(rest, end: 2.1), now: 2.1)
        let early = engine.process(partial(rest, end: 2.5), now: 2.5)
        let final = engine.process(.init(text: left + rest, isFinal: true, start: 0, end: 1.45), now: 2.7)
        XCTAssertEqual(final.revisedIDs, early.segments.map(\.segment.id))
        XCTAssertEqual(final.segments.map(\.segment.text), [left + rest])
        XCTAssertEqual(final.segments.first?.subtitleOnly, true)
    }

    func testLanguageRevisionWithdrawsBeforeFinalAndDoesNotSpeakTheWholeCorrectionAgain() throws {
        var stream = AutomaticInterpretationStream()
        _ = stream.process(partial(rest, end: 2.2), source: .english, target: .chinese, now: 2.2)
        let next = stream.process(partial(rest + " tomorrow", end: 2.6), source: .english, target: .chinese, now: 2.6)
        let id = try XCTUnwrap(next.segments.first?.segment.id)
        let changed = RecognitionUpdate(text: "La chambre est prête.", isFinal: false, start: 0, end: 3.1)
        let french = try XCTUnwrap(AppLanguage(rawValue: "fr"))
        let withdraw = stream.process(changed, source: french, target: .chinese, now: 3.1)
        XCTAssertEqual(withdraw.revisedIDs, [id])
        XCTAssertTrue(withdraw.segments.isEmpty)
        let final = stream.process(.init(text: changed.text, isFinal: true, start: 0, end: 3.4),
                                   source: french, target: .chinese, now: 3.4)
        XCTAssertTrue(final.revisedIDs.isEmpty)
        XCTAssertEqual(final.segments.first?.replacesIDs, [id])
        XCTAssertEqual(final.segments.first?.subtitleOnly, true)
        XCTAssertTrue(stream.pendingIDs.isEmpty)
    }

    func testUncertainOrTargetLanguageDoesNotEmitSpeculativeAudioAndSilenceWithdraws() throws {
        for source: AppLanguage? in [nil, .chinese] {
            var stream = AutomaticInterpretationStream()
            for end in [2.2, 2.5, 3.0] {
                XCTAssertTrue(stream.process(partial(rest, end: end), source: source, target: .chinese, now: end).segments.isEmpty)
            }
        }
        var stream = AutomaticInterpretationStream()
        _ = stream.process(partial(rest, end: 2.2), source: .english, target: .chinese, now: 2.2)
        let early = stream.process(partial(rest, end: 2.6), source: .english, target: .chinese, now: 2.6)
        let id = try XCTUnwrap(early.segments.first?.segment.id)
        let silence = stream.process(.init(text: "", isFinal: true, start: 0, end: 3), source: nil, target: .chinese, now: 3)
        XCTAssertTrue(silence.segments.isEmpty)
        XCTAssertEqual(silence.revisedIDs, [id])
    }

    func testChangingWordTimeAndUnfinishedConditionsWaitForMoreEvidence() {
        var engine = StreamingCommitter(language: .english, simultaneous: true)
        _ = engine.process(partial(rest, end: 2.2), now: 1)
        XCTAssertTrue(engine.process(partial(rest, end: 2.5, cut: 1.9), now: 2).segments.isEmpty)
        var noTimings = StreamingCommitter(language: .english, simultaneous: true)
        _ = noTimings.process(.init(text: left + "?", isFinal: false, start: 0, end: 1.5), now: 1.5)
        XCTAssertTrue(noTimings.process(.init(text: left + rest, isFinal: false, start: 0, end: 2.6), now: 2.6).segments.isEmpty)
        for text in ["If the room is ready but breakfast starts at seven",
                     "If the room is ready. We will call", "The room is not. Yet ready",
                     "You will pay 12. 50 euros", "We need the key and a map and a pen"] {
            let chars = Array(text)
            XCTAssertTrue(ClauseBoundary.candidates(in: chars, after: 0, language: .english, simultaneous: true).isEmpty)
            var check = StreamingCommitter(language: .english, simultaneous: true)
            let boundaries = chars.indices.map { TextAudioBoundary(characterOffset: $0 + 1, audioEnd: Double($0 + 1) / 20) }
            for end in [3.0, 3.5, 4.0] {
                XCTAssertTrue(check.process(.init(text: text, isFinal: false, start: 0, end: end, boundaries: boundaries), now: end).segments.isEmpty)
            }
        }
        XCTAssertFalse(ClauseBoundary.candidates(in: Array("회의가 끝났습니다 그리고 다음 일정입니다"), after: 0, language: .korean, simultaneous: true).isEmpty)
    }

    func testAlignmentStopsAtFirstMismatchAndUsesCharacterOffsets() {
        let starts = [TimedWord(text: " 欢迎", end: 0.4), .init(text: "é", end: 0.7)]
        let valid = alignedWordEnds(text: "欢迎 é!", words: starts, duration: 1)
        XCTAssertEqual(valid.map(\.characterOffset), [2, 4])
        XCTAssertEqual(alignedWordEnds(text: "欢迎 é!", words: starts + [.init(text: "?", end: 0.8)], duration: 1), valid)
        XCTAssertTrue(alignedWordEnds(text: "hello", words: [.init(text: "hello", end: 2)], duration: 1).isEmpty)
    }

    func testPreviewsLeaveAllAudioForFinalAndYieldToBackpressure() throws {
        var windower = UtteranceWindower(fast: true)
        var cadence = SpeechPreviewCadence()
        let first = [Float](repeating: 0.1, count: 24_000)
        XCTAssertTrue(windower.appendTimed(first).isEmpty)
        let preview = try XCTUnwrap(windower.partialClip)
        XCTAssertFalse(cadence.shouldDecode(preview, capturedThrough: 3, windowLimit: windower.maximumSeconds))
        XCTAssertTrue(cadence.shouldDecode(preview, capturedThrough: preview.end, windowLimit: windower.maximumSeconds))
        XCTAssertFalse(cadence.shouldDecode(preview, capturedThrough: preview.end, windowLimit: windower.maximumSeconds))
        cadence.observeCost(1)
        _ = windower.appendTimed([Float](repeating: 0.2, count: 16_000))
        let more = try XCTUnwrap(windower.partialClip)
        XCTAssertFalse(cadence.shouldDecode(more, capturedThrough: more.end, windowLimit: windower.maximumSeconds))
        var fresh = SpeechPreviewCadence()
        let nearFinal = TimedSpeechClip(samples: Array(repeating: 0.1, count: 62_400), endFrame: 62_400)
        XCTAssertFalse(fresh.shouldDecode(nearFinal, capturedThrough: nearFinal.end, windowLimit: windower.maximumSeconds))
        let last = try XCTUnwrap(windower.appendTimed([Float](repeating: 0, count: 16_000)).first)
        XCTAssertEqual(last.start, preview.start)
        XCTAssertEqual(last.samples.prefix(first.count), first[...])
        XCTAssertNil(windower.partialClip)
    }
}
