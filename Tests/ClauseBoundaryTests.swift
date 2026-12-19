import XCTest
@testable import AirPodsTranslator

final class ClauseBoundaryTests: XCTestCase {
    func testContinuousExplanationKeepsConnectorAndTranslatesOnlyNewWords() {
        let head = "I think we should change the meeting schedule"
        let reason = "because the client won't be available until next Friday"
        let text = head + " " + reason
        let boundary = TextAudioBoundary(characterOffset: head.count, audioEnd: 2)
        var engine = StreamingCommitter(timing: .clause, language: .english, speed: .fast)
        let pass = RecognitionUpdate(text: head, isFinal: false, start: 0, end: 2.05, boundaries: [boundary])
        XCTAssertTrue(engine.process(pass, now: 2.05).segments.isEmpty)
        let next = RecognitionUpdate(text: text, isFinal: false, start: 0, end: 4, boundaries: [boundary])
        let early = engine.process(next, now: 4)
        XCTAssertEqual(early.segments.map(\.segment.text), [head])
        let final = engine.process(.init(text: text, isFinal: true, start: 0, end: 5), now: 5)
        XCTAssertEqual(final.confirmedIDs, early.segments.map(\.segment.id))
        XCTAssertEqual(final.segments.map(\.segment.text), [reason])
    }

    func testCausalSplitRequiresClosedActionAndFollowingPredicate() {
        let ordinary = "我们已经完成了第一轮测试"
        for simultaneous in [false, true] {
            XCTAssertEqual(ClauseBoundary.candidates(in: Array(ordinary + "然后我们可以开始"), after: 0,
                                                     language: .chinese, simultaneous: simultaneous), [ordinary.count])
        }
        for text in ["We should change the meeting schedule because the client",
                     "If we confirm the booking because the client is late",
                     "We cannot change the meeting because the client is late",
                     "We should take the train and a taxi"] {
            XCTAssertTrue(ClauseBoundary.candidates(in: Array(text), after: 0, language: .english,
                                                    simultaneous: true).isEmpty, text)
        }
        let left = "酒店已经确认了"
        XCTAssertEqual(ClauseBoundary.candidates(in: Array(left + "接下来我们办理入住"), after: 0,
                                                 language: .chinese, simultaneous: true), [left.count])
    }

    func testStableEnglishCommaPrecedesTheNextVerbAndFinalDoesNotRepeatIt() throws {
        let left = "Your room is ready"
        var early = StreamingCommitter(timing: .clause, language: .english, speed: .balanced)
        var full = StreamingCommitter(timing: .sentence, language: .english, speed: .fast)
        let boundary = TextAudioBoundary(characterOffset: left.count + 1, audioEnd: 1.2)
        let a = RecognitionUpdate(text: left + ",", isFinal: false, start: 0, end: 1.45, boundaries: [boundary])
        let b = RecognitionUpdate(text: left + ", you", isFinal: false, start: 0, end: 1.82, boundaries: [boundary])
        for pass in [a, a] {
            XCTAssertTrue(early.process(pass, now: pass.end).segments.isEmpty)
            XCTAssertTrue(full.process(pass, now: pass.end).segments.isEmpty)
        }
        let result = early.process(b, now: b.end)
        XCTAssertEqual(result.segments.map(\.segment.text), [left])
        XCTAssertEqual(result.draft, "you")
        XCTAssertTrue(full.process(b, now: b.end).segments.isEmpty)
        let final = RecognitionUpdate(text: left + ", you can go upstairs.", isFinal: true, start: 0, end: 3)
        let tail = early.process(final, now: 3)
        XCTAssertEqual(tail.confirmedIDs, result.segments.map(\.segment.id))
        XCTAssertEqual(tail.segments.map(\.segment.text), ["you can go upstairs."])
        XCTAssertEqual(tail.segments.first?.segment.start, 1.2)
        XCTAssertEqual(full.process(final, now: 3).segments.map(\.segment.text), [final.text])
    }

    func testStableClosedClauseCanFinishAtCommaWithoutFollowingWords() {
        var engine = StreamingCommitter(timing: .clause, language: .english, speed: .balanced)
        let text = "The work is complete,"
        let first = partial(text, prefix: text, end: 2.3)
        XCTAssertTrue(engine.process(first, now: 1).segments.isEmpty)
        XCTAssertTrue(engine.process(first, now: 2).segments.isEmpty)
        let advanced = partial(text, prefix: text, end: 2.7)
        XCTAssertEqual(engine.process(advanced, now: 2.7).segments.map(\.segment.text), ["The work is complete"])
    }

    func testConsecutiveEnglishClausesCommitInOrderWithNoReplayAtFinal() {
        let first = "The room is ready"
        let second = "we have checked the keys"
        let prefix = first + ", " + second
        let full = prefix + ", you can go upstairs."
        var engine = StreamingCommitter(timing: .clause, language: .english, speed: .fast)
        func update(_ text: String, end: Double, final: Bool = false) -> RecognitionUpdate {
            var times = [TextAudioBoundary(characterOffset: first.count + 1, audioEnd: 1)]
            if text.count > prefix.count {
                times.append(.init(characterOffset: prefix.count + 1, audioEnd: 2))
            }
            return .init(text: text, isFinal: final, start: 0, end: end, boundaries: times)
        }
        XCTAssertTrue(engine.process(update(first + ",", end: 1.2), now: 1.2).segments.isEmpty)
        let a = engine.process(update(first + ", we", end: 1.5), now: 1.5)
        XCTAssertEqual(a.segments.map(\.segment.text), [first])
        _ = engine.process(update(prefix + ",", end: 2.2), now: 2.2)
        let b = engine.process(update(prefix + ", you", end: 2.6), now: 2.6)
        XCTAssertEqual(b.segments.map(\.segment.text), [second])
        XCTAssertEqual(b.segments.first?.segment.start, 1)
        let final = engine.process(update(full, end: 3.6, final: true), now: 3.6)
        XCTAssertEqual(final.segments.map(\.segment.text), ["you can go upstairs."])
        XCTAssertEqual(final.confirmedIDs, (a.segments + b.segments).map(\.segment.id))
        XCTAssertTrue(final.revisedIDs.isEmpty)
    }

    func testAutomaticEnglishCommaWithoutWordTimesAndUnsafeCommas() {
        let left = "We have finished the presentation"
        var stream = AutomaticInterpretationStream()
        let a = RecognitionUpdate(text: left + ",", isFinal: false, start: 0, end: 1.5)
        XCTAssertTrue(stream.process(a, source: .english, target: .chinese, now: 1.5).segments.isEmpty)
        let b = RecognitionUpdate(text: left + ", now you", isFinal: false, start: 0, end: 2.1)
        let segment = stream.process(b, source: .english, target: .chinese, now: 2.1)
        XCTAssertEqual(segment.segments.map(\.segment.text), [left])
        for unsafe in ["We ordered tea, coffee and milk", "If your room is ready, we",
                       "The price is 1,200 dollars, you", "We are waiting for, you",
                       "The room is not ready, please", "We need apples, oranges, and pears"] {
            XCTAssertTrue(ClauseBoundary.candidates(in: Array(unsafe), after: 0, language: .english,
                                                    simultaneous: true).isEmpty, unsafe)
        }
    }

    private func partial(_ text: String, prefix: String, end: Double = 3) -> RecognitionUpdate {
        RecognitionUpdate(text: text, isFinal: false, start: 0, end: end,
                          boundaries: [TextAudioBoundary(characterOffset: prefix.count, audioEnd: 2)])
    }

    func testAdvancingEnglishCanTranslateBeforeTheThirdUpdate() {
        let clause = "we need more time"
        var engine = StreamingCommitter()
        let first = partial(clause + " but we can finish", prefix: clause, end: 2.5)
        let next = partial(first.text + " today", prefix: clause, end: 2.8)
        XCTAssertTrue(engine.process(first, now: 10).segments.isEmpty)
        XCTAssertEqual(engine.process(next, now: 10.25).segments.map { $0.segment.text }, [clause])
        let final = RecognitionUpdate(text: next.text, isFinal: true, start: 0, end: 3)
        XCTAssertEqual(engine.process(final, now: 11).segments.map { $0.segment.text }, ["but we can finish today"])
    }

    func testSimultaneousEnglishRecognizesIndependentTravelAndMeetingClauses() {
        for (prefix, continuation) in [
            ("Welcome to our hotel", ", your room is on the third floor"),
            ("The hotel is on the left", " and breakfast starts at seven"),
            ("Your room is ready", ", breakfast starts at seven"),
            ("Your rental includes insurance", " so the car is ready for pickup"),
            ("The car is parked outside", " then the office opens at eight"),
            ("Registration begins at nine", ", the meeting starts at ten"),
            ("The meeting starts at nine", " and then the team will present"),
            ("That sounds great", ", your room is ready")
        ] {
            let text = Array(prefix + continuation)
            XCTAssertEqual(ClauseBoundary.candidates(in: text, after: 0, language: .english, simultaneous: true),
                           [prefix.count], prefix + continuation)
            XCTAssertTrue(ClauseBoundary.candidates(in: text, after: 0, language: .english).isEmpty,
                          "Ordinary listening must keep its existing rules: " + prefix)
        }
    }

    func testSimultaneousEnglishWaitsForListsAmountsNegationsAndDependentClauses() {
        for text in [
            "Your rental includes insurance and a spare key",
            "Your room is ready, with a view of the park",
            "The room is ready and breakfast starts",
            "The charge is $12.50 and parking is free",
            "We paid fifteen hundred dollars so the car is booked",
            "Your room is not ready and breakfast starts at seven",
            "Your car isn't ready then the office opens at eight",
            "If your room is ready, breakfast starts at seven",
            "I heard that breakfast starts at seven and the car is ready",
            "We are waiting for, then the meeting starts at seven"
        ] {
            XCTAssertTrue(ClauseBoundary.candidates(in: Array(text), after: 0, language: .english,
                                                    simultaneous: true).isEmpty, text)
        }
        XCTAssertFalse(ClauseBoundary.needsMoreContext("That sounds great", language: .english))
        XCTAssertTrue(ClauseBoundary.needsMoreContext("I think that", language: .english))
        XCTAssertTrue(ClauseBoundary.needsMoreContext("That sounds great if", language: .english))
    }

    func testEnglishShortcutRequiresAdvancingSpeechAndAnUnchangedTimedPrefix() {
        let lhs = "we need more time"
        let initial = partial(lhs + " but we can finish", prefix: lhs, end: 2.5)
        let changedTime = RecognitionUpdate(text: initial.text + " today", isFinal: false, start: 0, end: 3,
                                           boundaries: [.init(characterOffset: lhs.count, audioEnd: 2.2)])
        for next in [initial, changedTime, partial(initial.text + " today", prefix: lhs, end: 2.5),
                     partial(initial.text, prefix: lhs, end: 3),
                     partial(lhs + " but we can start tomorrow", prefix: lhs, end: 3)] {
            var engine = StreamingCommitter()
            _ = engine.process(initial, now: 0)
            XCTAssertTrue(engine.process(next, now: 0.25).segments.isEmpty)
        }
    }

    func testBriefEnglishAnswerAndNumberAbbreviation() {
        for (left, tail, expected) in [("Thank you.", " Please", true), ("No.", " 12", false)] {
            var engine = StreamingCommitter()
            _ = engine.process(partial(left + tail, prefix: left, end: 2.5), now: 0)
            let next = partial(left + tail + " was next", prefix: left, end: 3)
            XCTAssertEqual(engine.process(next, now: 0.25).segments.count, expected ? 1 : 0)
        }
    }

    func testShortImperativesCommitAtTerminalPunctuationWithoutWaitingForSentence() {
        for phrase in ["Please wait.", "Turn left.", "Follow me.", "Go ahead."] {
            var engine = StreamingCommitter(language: .english, simultaneous: true, speed: .fast)
            let text = phrase + " We can continue."
            let boundary = TextAudioBoundary(characterOffset: phrase.count, audioEnd: 0.8)
            let partial = RecognitionUpdate(text: text, isFinal: false, start: 0, end: 1.2,
                                            boundaries: [boundary])
            let result = engine.process(partial, now: 1.2)
            XCTAssertEqual(result.segments.map(\.segment.text), [phrase], phrase)
        }
        XCTAssertFalse(ClauseBoundary.isShortStandalone("No.", language: .english))
        XCTAssertFalse(ClauseBoundary.isShortStandalone("Gate 12.", language: .english))
        XCTAssertTrue(ClauseBoundary.isShortStandalone("请稍等。", language: .chinese))
        XCTAssertTrue(ClauseBoundary.isShortStandalone("少々お待ちください。", language: .japanese))
        XCTAssertTrue(ClauseBoundary.isShortStandalone("잠시만요.", language: .korean))
        XCTAssertFalse(ClauseBoundary.isShortStandalone("不可以。", language: .chinese))
    }

    func testFastContinuousSpeechEmitsAClauseWithoutPauseOrPunctuation() {
        for (language, first, next) in [
            (AppLanguage.english, "we finished the first round of testing", " and we can start"),
            (.chinese, "我们已经完成了第一轮测试", "然后我们可以开始"),
            (.japanese, "最初のテストが終わりました", "そして次の作業に")
        ] {
            var engine = StreamingCommitter(language: language)
            let body = first + next
            for i in 0..<2 { XCTAssertTrue(engine.process(partial(body, prefix: first), now: Double(i)*0.25).segments.isEmpty) }
            let early = engine.process(partial(body, prefix: first), now: 0.5)
            XCTAssertEqual(early.segments.map { $0.segment.text }, [first])
            XCTAssertEqual(early.segments.first?.isProvisional, true)
            XCTAssertEqual(early.segments.first?.subtitleOnly, false, "The prefix must enter the live speech lane")
            let final = engine.process(RecognitionUpdate(text: body, isFinal: true, start: 0, end: 4), now: 1)
            XCTAssertEqual(final.segments.map { $0.segment.text }, [next.trimmingCharacters(in: .whitespaces)])
            XCTAssertEqual(final.segments.first?.segment.start, 2)
            XCTAssertEqual(final.confirmedIDs, early.segments.map { $0.segment.id })
        }
    }

    func testTerminalSentenceCanCommitWithoutWordTimingAfterStablePrefix() {
        var engine = StreamingCommitter(language: .english, simultaneous: true, speed: .fast)
        let first = RecognitionUpdate(text: "The room is ready. The", isFinal: false,
                                     start: 0, end: 1.0)
        let second = RecognitionUpdate(text: "The room is ready. The deposit is", isFinal: false,
                                      start: 0, end: 1.6)
        XCTAssertTrue(engine.process(first, now: 1).segments.isEmpty)
        let result = engine.process(second, now: 1.6)
        XCTAssertEqual(result.segments.map(\.segment.text), ["The room is ready."])
    }

    func testStableSourcePrefixRollsAtAConnectorWithoutWaitingForFinal() {
        var engine = StreamingCommitter(language: .english, simultaneous: true, speed: .fast)
        let first = RecognitionUpdate(text: "The room is ready and the client", isFinal: false, start: 0, end: 1.0)
        let second = RecognitionUpdate(text: "The room is ready and the client is waiting outside", isFinal: false,
                                      start: 0, end: 1.7)
        XCTAssertTrue(engine.process(first, now: 1).segments.isEmpty)
        let result = engine.process(second, now: 1.7)
        XCTAssertEqual(result.segments.map(\.segment.text), ["The room is ready"])
    }

    func testHoldConditionsListsNumbersAndIncompletePredicates() {
        for (lang, lhs, rhs) in [
            (AppLanguage.english, "if the report is ready", " then we can start"),
            (.english, "we paid fifteen", " hundred dollars"),
            (.english, "we ordered tea", " and coffee for everyone"),
            (.english, "we are waiting for", " the team to arrive"),
            (.english, "a detailed inventory", " and we can start"),
            (.chinese, "如果第一轮测试已经完成", "我们就可以开始"),
            (.japanese, "明日の会議に参加するかどうか", "そして何を話すか")
        ] {
            var engine = StreamingCommitter(language: lang)
            for i in 0..<4 {
                XCTAssertTrue(engine.process(partial(lhs + rhs, prefix: lhs), now: Double(i)).segments.isEmpty, lhs + rhs)
            }
        }
    }

    func testUnpunctuatedRestartNeedsTimingLookaheadAndFastMode() {
        let lhs = "the report is ready", rhs = " we can send it"
        let noTiming = RecognitionUpdate(text: lhs + rhs, isFinal: false, start: 0, end: 3)
        var engine = StreamingCommitter()
        var careful = StreamingCommitter(lowLatencyEnabled: false)
        for i in 0..<3 {
            XCTAssertTrue(engine.process(noTiming, now: Double(i)).segments.isEmpty)
            XCTAssertTrue(engine.process(partial(lhs + rhs, prefix: lhs, end: 2.1), now: Double(i)).segments.isEmpty)
            XCTAssertTrue(careful.process(partial(lhs + rhs, prefix: lhs), now: Double(i)).segments.isEmpty)
        }
        for i in 0..<2 { _ = engine.process(partial(lhs + rhs, prefix: lhs), now: 3 + Double(i)*0.25) }
        XCTAssertEqual(engine.process(partial(lhs + rhs, prefix: lhs), now: 3.5).segments.first?.segment.text, lhs)
    }

    func testChangedEarlyClauseIsRevokedAndFinalCorrectionUsesExistingReplayPolicy() {
        var engine = StreamingCommitter()
        let first = "the report is ready", tail = " and we can send it"
        let u = partial(first + tail, prefix: first)
        _ = engine.process(u, now: 0); _ = engine.process(u, now: 0.25)
        let emitted = engine.process(u, now: 0.5)
        XCTAssertEqual(emitted.segments.count, 1)
        let revised = engine.process(.init(text: "the report is not ready" + tail, isFinal: true, start: 0, end: 4), now: 1)
        XCTAssertEqual(revised.revisedIDs, emitted.segments.map { $0.segment.id })
        XCTAssertEqual(revised.segments.first?.replacesIDs, revised.revisedIDs)
        XCTAssertEqual(revised.segments.first?.subtitleOnly, true)
    }

    func testSeveralClausesThenFinalSuffixAreDeliveredExactlyOnce() {
        var engine = StreamingCommitter()
        let one = "the report is ready"
        let two = " and we have reviewed it"
        let three = " so we will send it tomorrow"
        let text = one + two + three
        let update = RecognitionUpdate(text: text, isFinal: false, start: 0, end: 5, boundaries: [
            .init(characterOffset: one.count, audioEnd: 1),
            .init(characterOffset: (one + two).count, audioEnd: 3)])
        var emitted: [String] = []
        for i in 0..<6 {
            emitted += engine.process(update, now: Double(i)*0.25).segments.map { $0.segment.text }
        }
        let final = RecognitionUpdate(text: text, isFinal: true, start: 0, end: 6)
        emitted += engine.process(final, now: 2).segments.map { $0.segment.text }
        XCTAssertEqual(emitted, [one, String(two.dropFirst()), String(three.dropFirst())])
        XCTAssertTrue(engine.process(final, now: 3).segments.isEmpty)
    }

    func testGrowingTailAndInsertedCommaPreserveSpokenClause() {
        var engine = StreamingCommitter()
        let first = "we delivered the final report"
        var emitted: [CommittedSegment] = []
        for (i, tail) in [" and our client approved it", " and our client approved it this", " and our client approved it this morning"].enumerated() {
            emitted += engine.process(partial(first + tail, prefix: first), now: Double(i)*0.25).segments
        }
        XCTAssertEqual(emitted.map { $0.segment.text }, [first])
        let result = engine.process(.init(text: first + ", and our client approved it this morning.",
                                          isFinal: true, start: 0, end: 5), now: 1)
        XCTAssertTrue(result.revisedIDs.isEmpty)
        XCTAssertEqual(result.segments.map { $0.segment.text }, ["and our client approved it this morning."])
    }
}
