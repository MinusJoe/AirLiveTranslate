import XCTest
@testable import AirPodsTranslator

final class SimultaneousRecognitionTests: XCTestCase {
    private let left = "The room is ready"
    private let rest = " but breakfast starts at seven"

    func testAutomaticGrowingPrefixSurvivesSeveralUntimedPasses() throws {
        var stream = AutomaticInterpretationStream()
        for (text, end) in [(left, 1.0), (left + " but breakfast", 1.6)] {
            let update = RecognitionUpdate(text: text, isFinal: false, start: 0, end: end)
            XCTAssertTrue(stream.process(update, source: .english, target: .chinese, now: end).segments.isEmpty)
        }
        let third = RecognitionUpdate(text: left + rest, isFinal: false, start: 0, end: 2.3)
        let early = stream.process(third, source: .english, target: .chinese, now: 2.3)
        XCTAssertEqual(early.segments.map(\.segment.text), [left])
        XCTAssertEqual(early.segments.first?.segment.end, 1)
        XCTAssertEqual(early.draft, "but breakfast starts at seven")
        let done = stream.process(.init(text: third.text + " today", isFinal: true, start: 0, end: 3.7),
                                  source: .english, target: .chinese, now: 3.7)
        XCTAssertEqual(done.confirmedIDs, early.segments.map(\.segment.id))
        XCTAssertEqual(done.segments.map(\.segment.text), ["but breakfast starts at seven today"])
    }

    func testAutomaticUntimedPrefixCanContainPartOfNextClauseButMustStayConsistent() {
        for first in ["Your room is ready, breakfast", "Your room is not ready, breakfast", "Your room is ready?"] {
            var stream = AutomaticInterpretationStream()
            _ = stream.process(.init(text: first, isFinal: false, start: 0, end: 1.4),
                               source: .english, target: .chinese, now: 1.4)
            let next = stream.process(.init(text: "Your room is ready, breakfast starts at seven", isFinal: false,
                                            start: 0, end: 2.3), source: .english, target: .chinese, now: 2.3)
            XCTAssertEqual(next.segments.map(\.segment.text), first == "Your room is ready, breakfast" ? ["Your room is ready"] : [])
        }
        var engine = StreamingCommitter(language: .english, simultaneous: true)
        for (text, end) in [(left, 1.0), ("The room is not ready", 1.6), (left + rest, 2.3)] {
            XCTAssertTrue(engine.process(.init(text: text, isFinal: false, start: 0, end: end), now: end).segments.isEmpty)
        }
    }

    func testOneSecondInferenceCanConfirmBeforeWindowCloses() {
        var cadence = SpeechPreviewCadence()
        func accepts(_ frames: Int, lag: Double = 0) -> Bool {
            let clip = TimedSpeechClip(samples: Array(repeating: 0.1, count: frames), endFrame: Int64(frames))
            return cadence.shouldDecode(clip, capturedThrough: clip.end + lag, windowLimit: 4)
        }
        XCTAssertTrue(accepts(16_000))
        cadence.observeCost(1)
        XCTAssertFalse(accepts(35_200, lag: 0.8))
        XCTAssertTrue(accepts(35_200))
        XCTAssertFalse(accepts(57_600))
    }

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
        XCTAssertEqual(changed.segments.map(\.segment.text), ["The room is not ready", "but breakfast starts at seven"])
        XCTAssertEqual(changed.segments.last?.subtitleOnly, false)
    }

    func testFormattingChangesConfirmPrefixAndOnlySendTheTailOnce() throws {
        for prefix in ["THE ROOM IS READY,", "the room is ready.", "  The  room   is Ready;"] {
            var automatic = AutomaticInterpretationStream()
            _ = automatic.process(partial(rest, end: 2.2), source: .english, target: .chinese, now: 2.2)
            let early = automatic.process(partial(rest, end: 2.6), source: .english, target: .chinese, now: 2.6)
            let id = try XCTUnwrap(early.segments.first?.segment.id)
            let preview = RecognitionUpdate(text: prefix + rest, isFinal: false, start: 0, end: 3)
            let pending = automatic.process(preview, source: .english, target: .chinese, now: 3)
            XCTAssertTrue(pending.revisedIDs.isEmpty)
            XCTAssertEqual(pending.draft, "but breakfast starts at seven")
            let final = RecognitionUpdate(text: prefix + rest + ".", isFinal: true, start: 0, end: 3.9)
            let result = automatic.process(final, source: .english, target: .chinese, now: 3.9)
            XCTAssertEqual(result.confirmedIDs, [id])
            XCTAssertTrue(result.revisedIDs.isEmpty)
            XCTAssertEqual(result.segments.map(\.segment.text), ["but breakfast starts at seven."])
            XCTAssertEqual(result.segments.map(\.subtitleOnly), [false])
            XCTAssertTrue(automatic.process(final, source: .english, target: .chinese, now: 4).segments.isEmpty)
        }
    }

    func testPriceCorrectionIsRetainedAlongsideANewPlayableTail() throws {
        let prefix = "The room costs $12."
        let tail = " Please sign here."
        for corrected in ["The room costs $120.", "The room costs $1.2.", "The room costs $12.50."] {
            var engine = StreamingCommitter(language: .english, simultaneous: true)
            let timing = TextAudioBoundary(characterOffset: prefix.count, audioEnd: 1.5)
            let first = RecognitionUpdate(text: prefix + tail, isFinal: false, start: 0, end: 2, boundaries: [timing])
            _ = engine.process(first, now: 2)
            let second = RecognitionUpdate(text: prefix + tail, isFinal: false, start: 0, end: 2.4, boundaries: [timing])
            let early = engine.process(second, now: 2.4)
            let id = try XCTUnwrap(early.segments.first?.segment.id)
            let final = RecognitionUpdate(text: corrected + tail, isFinal: true, start: 0, end: 3,
                                          boundaries: [.init(characterOffset: corrected.count, audioEnd: 1.7)])
            let done = engine.process(final, now: 3)
            XCTAssertEqual(done.revisedIDs, [id])
            XCTAssertTrue(done.confirmedIDs.isEmpty)
            XCTAssertEqual(done.segments.map(\.segment.text), [corrected, "Please sign here."])
            XCTAssertEqual(done.segments.map(\.subtitleOnly), [true, false])
            XCTAssertEqual(done.segments.map(\.replacesIDs), [[id], []])
            XCTAssertEqual(done.segments.last?.segment.start, 1.7)
            var minutes = MeetingMinutes()
            minutes.ingest(early, audioOrigin: Date())
            minutes.ingest(done, audioOrigin: Date())
            XCTAssertEqual(minutes.lines.map(\.original), [corrected, "Please sign here."])
        }
    }

    func testPartialRevisionRevokesOnceAndRepeatedTailIsNotGuessed() throws {
        for repeated in [false, true] {
            var engine = StreamingCommitter(language: .english, simultaneous: true)
            _ = engine.process(partial(rest, end: 2.2), now: 2.2)
            let early = engine.process(partial(rest, end: 2.6), now: 2.6)
            let id = try XCTUnwrap(early.segments.first?.segment.id)
            let changed = "The suite is ready" + rest
            let revoked = engine.process(.init(text: changed, isFinal: false, start: 0, end: 3), now: 3)
            XCTAssertEqual(revoked.revisedIDs, [id])
            let full = changed + (repeated ? rest : " tomorrow")
            let result = engine.process(.init(text: full, isFinal: true, start: 0, end: 3.5), now: 3.5)
            XCTAssertTrue(result.revisedIDs.isEmpty)
            XCTAssertEqual(result.segments.first?.replacesIDs, [id])
            if repeated {
                XCTAssertEqual(result.segments.map(\.segment.text), [full])
                XCTAssertTrue(result.segments.allSatisfy(\.subtitleOnly))
            } else {
                XCTAssertEqual(result.segments.map(\.segment.text), ["The suite is ready", "but breakfast starts at seven tomorrow"])
                XCTAssertEqual(result.segments.map(\.subtitleOnly), [true, false])
            }
        }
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
