import Foundation
import XCTest
#if os(iOS)
import Speech
#endif
@testable import AirPodsTranslator

final class InterpretationSpeedTests: XCTestCase {
    private let prefix = "The room is ready"
    private let tail = " but breakfast starts at seven"

    func testLegacySpeedIsReadOnlyOnceWhenRestoringRecognitionQuality() throws {
        let name = "ListeningMigration." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("accurate", forKey: "live.interpretationSpeed")
        XCTAssertEqual(ListeningQuality.restored(defaults), .high)
        defaults.set("fast", forKey: "live.interpretationSpeed")
        XCTAssertEqual(ListeningQuality.restored(defaults), .high)
        defaults.removeObject(forKey: ListeningQuality.key)
        XCTAssertEqual(ListeningQuality.restored(defaults), .standard)
        defaults.set("accurate", forKey: "live.interpretationSpeed")
        XCTAssertEqual(ListeningQuality.restored(defaults), .standard)
    }

    func testAdaptiveCadenceRecoversAndNeverOverridesExplicitTranslationSpeed() {
        let pace = ListeningPace()
        let fast = RecognitionUpdate(text: "we are moving quickly right now", isFinal: false, start: 0, end: 1.4)
        pace.observe(fast, language: .english, pending: 0, audio: 0)
        XCTAssertEqual(pace.response(.balanced, at: 2), .fast)
        XCTAssertEqual(pace.response(.accurate, at: 2), .accurate)
        XCTAssertEqual(pace.response(.balanced, at: 4), .balanced)
        XCTAssertEqual(pace.response(.fast, at: 4), .fast)
        let slow = RecognitionUpdate(text: "Welcome", isFinal: true, start: 4, end: 6)
        pace.observe(slow, language: .english, pending: 2, audio: 0)
        XCTAssertTrue(pace.accelerated(at: 7))
        XCTAssertFalse(ListeningPace().accelerated(at: 7))
        XCTAssertTrue(ListeningSchedule.isRapid("我们现在马上出发", language: .chinese, duration: 1))
    }

    func testPartialCoalescingKeepsBoundariesCorrectionsAndFinals() {
        var cadence = SystemPartialCadence()
        func reading(_ text: String, _ end: Double, final: Bool = false) -> RecognitionUpdate {
            .init(text: text, isFinal: final, start: 0, end: end)
        }
        XCTAssertTrue(cadence.shouldForward(reading("Welcome", 1), accelerated: false))
        XCTAssertFalse(cadence.shouldForward(reading("Welcome to", 1.06), accelerated: false))
        XCTAssertTrue(cadence.shouldForward(reading("Welcome to", 1.06), accelerated: true))
        XCTAssertTrue(cadence.shouldForward(reading("Welcome to Paris,", 1.07), accelerated: false))
        XCTAssertTrue(cadence.shouldForward(reading("Welcome to London", 1.08), accelerated: false))
        XCTAssertTrue(cadence.shouldForward(reading("Welcome to London", 1.08, final: true), accelerated: false))
    }

    func testNoiseEnvelopePreservesOnsetAndRecoversOnSpeech() {
        for mode in ListeningNoise.allCases {
            var envelope = ListeningNoiseEnvelope(mode: mode)
            XCTAssertEqual(envelope.update(noise: true, seconds: 0.02).end, 1)
            for _ in 0..<30 { _ = envelope.update(noise: true, seconds: 0.02) }
            let floor: Float = mode == .off ? 1 : mode == .strong ? 0.18 : 0.52
            XCTAssertEqual(envelope.update(noise: true, seconds: 0.02).end, floor, accuracy: 0.001)
            let speech = envelope.update(noise: false, seconds: 0.02)
            XCTAssertGreaterThanOrEqual(speech.start, 0.85)
            XCTAssertEqual(speech.end, 1)
        }
    }

    func testContextRepairNeedsEvidencePreservesOriginalAndRespectsDirection() throws {
        var prefs = TranslationPreferences()
        func repair(_ text: String, recent: [String] = [], target: AppLanguage = .chinese) -> String? {
            ListeningContextRepair.repair(text, source: .english, target: target,
                                          recent: recent, preferences: prefs)?.text
        }
        let heard = "Please ask at the front disk."
        XCTAssertNil(repair(heard))
        prefs.scene = .hotel
        var segment = SpeechSegment(text: heard, start: 0, end: 2)
        segment.contextCorrection = try XCTUnwrap(repair(heard))
        XCTAssertEqual(segment.translationInput, "Please ask at the front desk.")
        XCTAssertEqual(segment.text, heard)
        XCTAssertNil(repair("Do not ask at the front disk."))
        XCTAssertNil(repair("Please ask at front disk 17."))
        prefs.terms = [.init(from: .english, to: .chinese, term: "Valencia", equivalent: "瓦伦西亚")]
        XCTAssertNil(repair("Visit Balencia"))
        XCTAssertEqual(repair("Visit Balencia", recent: ["In Valencia"]), "Visit Valencia")
        XCTAssertNil(repair("Visit Balencia", recent: ["In Valencia"], target: .japanese))
        prefs.usesContext = false
        XCTAssertNil(repair(heard))
    }

    func testCatchUpOnlyShortensUnprotectedSpeechUnderPressure() {
        let message = "Basically, the room is ready."
        func spoken(_ original: String, _ backlog: Double) -> String {
            SimultaneousPlayback.catchUpText(message, original: original, backlog: backlog)
        }
        XCTAssertEqual(spoken("The room is ready.", 1), message)
        XCTAssertEqual(spoken("The room is ready.", 4), "the room is ready.")
        for original in ["Gate 12", "It is not ready.", "Is the room ready?"] {
            XCTAssertEqual(spoken(original, 8), message)
        }
        let protected = "Basically, use gate 12."
        XCTAssertEqual(SimultaneousPlayback.catchUpText(protected, original: message, backlog: 9), protected)
    }

    private func clip(_ seconds: Double) -> TimedSpeechClip {
        let frames = Int((seconds * 16_000).rounded())
        return TimedSpeechClip(samples: [Float](repeating: 0.1, count: frames), endFrame: Int64(frames))
    }

    func testPreviewCadenceDiffersWithoutOverridingBackpressure() {
        XCTAssertEqual(InterpretationSpeed.allCases.map(\.title), ["极速", "均衡", "准确"])
        XCTAssertEqual(InterpretationSpeed.allCases.map(\.systemPreviewInterval),
                       [.milliseconds(130), .milliseconds(200), .milliseconds(320)])
        let cases: [(InterpretationSpeed, Double, Double)] = [
            (.fast, 0.54, 0.78), (.balanced, 0.68, 1.0), (.accurate, 0.90, 1.36)
        ]
        for (speed, first, second) in cases {
            var cadence = SpeechPreviewCadence(speed: speed)
            let limit = speed.window.limitSeconds
            func accepted(_ seconds: Double, lag: Double = 0) -> Bool {
                cadence.shouldDecode(clip(seconds), capturedThrough: seconds + lag, windowLimit: limit)
            }
            XCTAssertFalse(accepted(first - 0.02))
            XCTAssertFalse(accepted(first, lag: 0.5))
            XCTAssertTrue(accepted(first))
            XCTAssertFalse(accepted(second - 0.02))
            XCTAssertTrue(accepted(second))
            cadence.observeCost(0.9)
            XCTAssertFalse(accepted(second + 0.6))
            XCTAssertFalse(accepted(Double(limit) - 0.2))
        }
    }

    func testExpensiveColdStartCannotPermanentlyDisableFastPreviews() {
        var cadence = SpeechPreviewCadence(speed: .fast)
        XCTAssertTrue(cadence.shouldDecode(clip(0.6), capturedThrough: 0.6, windowLimit: 3))
        cadence.observeCost(2.2)
        for end in [4.0, 4.2, 4.6, 5.2] {
            let next = TimedSpeechClip(samples: clip(end - 3).samples, endFrame: Int64((end * 16_000).rounded()))
            XCTAssertFalse(cadence.shouldDecode(next, capturedThrough: end, windowLimit: 3))
        }
        let fresh = TimedSpeechClip(samples: clip(1.1).samples, endFrame: 113_600)
        XCTAssertFalse(cadence.shouldDecode(fresh, capturedThrough: 7.6, windowLimit: 3))
        let caughtUp = TimedSpeechClip(samples: clip(1.6).samples, endFrame: 121_600)
        XCTAssertTrue(cadence.shouldDecode(caughtUp, capturedThrough: 7.6, windowLimit: 3))
    }

    func testAutomaticEndpointsAndHardCutContinuityUseSelectedSpeed() throws {
        let cases: [(InterpretationSpeed, Int, Int, Int)] = [
            (.fast, 3, 9, 4), (.balanced, 4, 12, 5), (.accurate, 5, 18, 8)
        ]
        for (speed, seconds, quietFrames, breathFrames) in cases {
            let silence = [Float](repeating: 0, count: quietFrames * 320)
            var short = UtteranceWindower(fast: true, simultaneous: true, speed: speed)
            XCTAssertEqual(short.maximumSeconds, seconds)
            XCTAssertTrue(short.append(clip(1).samples + Array(silence.dropLast())).isEmpty)
            XCTAssertEqual(short.append([0]).first?.count, 16_000 + silence.count)
            var long = UtteranceWindower(fast: true, simultaneous: true, speed: speed)
            let speech = clip(Double(seconds - 1)).samples
            let breath = [Float](repeating: 0, count: breathFrames * 320)
            XCTAssertTrue(long.append(speech + Array(breath.dropLast())).isEmpty)
            XCTAssertEqual(long.append([0]).first?.count, speech.count + breath.count)
            var continuous = UtteranceWindower(fast: true, simultaneous: true, speed: speed)
            let clips = continuous.appendTimed(clip(Double(seconds) + 0.10).samples + silence)
            XCTAssertEqual(clips.count, 2)
            let first = try XCTUnwrap(clips.first)
            let last = try XCTUnwrap(clips.last)
            XCTAssertEqual(first.end, Double(seconds))
            XCTAssertEqual(last.start, first.end)
            let hypothesis = TimedHypothesis(text: prefix, source: .english, boundaries: [], nextLanguageHint: nil)
            let context = try XCTUnwrap(WhisperContinuity(first, hypothesis: hypothesis, windowLimit: seconds))
            XCTAssertTrue(context.isAdjacent(to: last))
        }
    }

    private func update(_ end: Double, original: String? = nil, timing: Double = 1) -> RecognitionUpdate {
        let start = original ?? prefix
        return RecognitionUpdate(text: start + tail, isFinal: false, start: 0, end: end,
                                 boundaries: [.init(characterOffset: start.count, audioEnd: timing)])
    }

    func testFixedLanguageStableClauseCommitsAtDifferentEvidenceLevelsAndFinalOnlyAddsSuffix() throws {
        let cases: [(InterpretationSpeed, Double)] = [(.fast, 1.35), (.balanced, 1.62), (.accurate, 1.91)]
        for (speed, expected) in cases {
            var engine = StreamingCommitter(lowLatencyEnabled: false, language: .english, simultaneous: true, speed: speed)
            var committed: [UUID] = []
            for end in [1.21, 1.35, 1.62, 1.91] {
                let batch = engine.process(update(end), now: end)
                if end == expected {
                    let row = try XCTUnwrap(batch.segments.first)
                    XCTAssertTrue(row.isProvisional)
                    XCTAssertEqual(row.segment.text, prefix)
                    committed.append(row.segment.id)
                } else { XCTAssertTrue(batch.segments.isEmpty, speed.title) }
            }
            let final = engine.process(.init(text: prefix + tail + " today.", isFinal: true, start: 0, end: 2.5), now: 2.5)
            XCTAssertEqual(final.confirmedIDs, committed)
            XCTAssertEqual(final.segments.map(\.segment.text), ["but breakfast starts at seven today."])
        }
    }

    func testUntimedAutomaticPreviewsCannotBypassAccuracyAgreement() {
        let cases: [(InterpretationSpeed, Double)] = [(.fast, 1.24), (.balanced, 1.37), (.accurate, 1.65)]
        for (speed, expected) in cases {
            var stream = AutomaticInterpretationStream(speed: speed)
            for end in [1.0, 1.24, 1.37, 1.65] {
                let input = RecognitionUpdate(text: end == 1 ? prefix : prefix + tail, isFinal: false, start: 0, end: end)
                let batch = stream.process(input, source: .english, target: .chinese, now: end)
                XCTAssertEqual(batch.segments.map(\.segment.text), end == expected ? [prefix] : [], speed.title)
            }
        }
    }

    func testAccuracyRejectsDuplicatesRevisionsAndDriftingWordTimesButNeverDelaysFinal() {
        for middle in [update(1.5), update(1.8, original: "The room is not ready"), update(1.8, timing: 1.15)] {
            var engine = StreamingCommitter(language: .english, simultaneous: true, speed: .accurate)
            for input in [update(1.5), middle, update(2.1)] {
                XCTAssertTrue(engine.process(input, now: input.end).segments.isEmpty)
            }
            let final = engine.process(.init(text: prefix + tail, isFinal: true, start: 0, end: 2.2), now: 2.2)
            XCTAssertEqual(final.segments.map(\.segment.text), [prefix + tail])
            XCTAssertFalse(final.segments.contains(where: \.isProvisional))
        }
    }

    func testFastRequiresAdvancingEvidenceAndStillHoldsSensitiveOrIncompleteClauses() {
        for original in ["If the room is ready", "The room is not ready", "The room costs $120"] {
            var engine = StreamingCommitter(language: .english, simultaneous: true, speed: .fast)
            for end in [1.5, 1.8, 2.2] {
                XCTAssertTrue(engine.process(update(end, original: original), now: end).segments.isEmpty)
            }
        }
        var engine = StreamingCommitter(language: .english, simultaneous: true, speed: .fast)
        for now in [1.5, 1.8, 2.2] {
            XCTAssertTrue(engine.process(update(1.5), now: now).segments.isEmpty)
        }
        let emitted = engine.process(update(1.8), now: 2.4)
        XCTAssertEqual(emitted.segments.count, 1)
        let revision = engine.process(.init(text: "The room is not ready" + tail, isFinal: true,
                                            start: 0, end: 2.6), now: 2.6)
        XCTAssertEqual(revision.revisedIDs, emitted.segments.map(\.segment.id))
        XCTAssertEqual(revision.segments.first?.subtitleOnly, true)
        XCTAssertEqual(revision.segments.last?.segment.text, "but breakfast starts at seven")
    }

    func testTranslationSoftDeadlineKeepsHardCeilingAndSeparatePlaybackPolicy() {
        let budget = TranslationLatencyBudget.streaming(simultaneous: true, dialogue: false, characters: 30)
        let segment = SpeechSegment(text: "Room ready", start: 0, end: 2, committedAtUptime: 10)
        for strategy in SimultaneousPlayback.allCases {
            for pending in 0...2 {
                let waits = InterpretationSpeed.allCases.map { speed in
                    ListeningSchedule(segment: segment, now: 10, pending: pending, queuedAudio: 0,
                                      simultaneous: true, strategy: strategy, speed: speed).adjust(budget)
                }
                XCTAssertLessThan(waits[0].first, waits[1].first)
                XCTAssertLessThan(waits[1].first, waits[2].first)
                XCTAssertLessThan(waits[0].stall, waits[1].stall)
                XCTAssertLessThan(waits[1].stall, waits[2].stall)
                for wait in waits {
                    XCTAssertEqual(wait.total, budget.total)
                    XCTAssertEqual(wait.deadline(start: 1, lastText: nil, automatic: false), 1 + budget.total)
                }
                if pending == 0 {
                    XCTAssertEqual(waits[0].first, 2.7, accuracy: 0.0001)
                    XCTAssertEqual(waits[1].first, 4.5)
                    XCTAssertEqual(waits[2].first, 6)
                }
            }
        }
    }

    func testSpeedDoesNotAffectOrdinaryListeningEnrollmentOrDisableAccentSafeguards() {
        for speed in InterpretationSpeed.allCases {
            XCTAssertEqual(UtteranceWindower(fast: true, speed: speed).maximumSeconds, 4)
            XCTAssertEqual(UtteranceWindower(speed: speed).maximumSeconds, 7)
            XCTAssertEqual(UtteranceWindower(enrollment: true, fast: true, simultaneous: true, speed: speed).maximumSeconds, 9)
            var ordinary = StreamingCommitter(lowLatencyEnabled: false, speed: speed)
            XCTAssertTrue(ordinary.process(update(1.5), now: 1.5).segments.isEmpty)
            XCTAssertTrue(ordinary.process(update(1.8), now: 1.8).segments.isEmpty)
            let segment = SpeechSegment(text: prefix, start: 0, end: 1, committedAtUptime: 0)
            let schedule = ListeningSchedule(segment: segment, now: 20, pending: 5, queuedAudio: 20,
                                             simultaneous: false, strategy: .catchUp, speed: speed)
            let ordinaryBudget = TranslationLatencyBudget.streaming(simultaneous: false, dialogue: false,
                                                                     characters: 30, listening: true)
            XCTAssertEqual(schedule.adjust(ordinaryBudget).first, ordinaryBudget.first)
            XCTAssertFalse(WhisperLivePolicy.mayRefine(text: "Don't leave", average: -0.8, language: .english,
                                                       duration: 2, elapsed: 0.1, captureLag: 0.1, speed: speed))
            XCTAssertEqual(WhisperLivePolicy.mayRefine(text: "Hold my bags", average: -0.8, language: .english,
                                                       duration: 2, elapsed: 0.3, captureLag: 0.1, speed: speed),
                           speed != .fast)
            XCTAssertEqual(WhisperLivePolicy.mayRefine(text: "Hold my bags", average: -0.8, language: .english,
                                                       duration: 4.8, elapsed: 0.5, captureLag: 0.1, speed: speed),
                           speed == .accurate)
        }
    }

    #if os(iOS)
    @MainActor
    func testHighQualityAndFastTranslationPersistTogether() throws {
        let name = "ListeningControls." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = TranslationViewModel(defaults: defaults)
        model.selectRecognitionQuality(.high)
        model.selectInterpretationSpeed(.fast)
        model.selectNoiseFilter(.strong)
        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(restored.recognitionQuality, .high)
        XCTAssertEqual(restored.interpretationSpeed, .fast)
        XCTAssertEqual(restored.noiseFilter, .strong)
        XCTAssertFalse(SpeechRecognizer.reportingOptions(lowLatency: true, speed: restored.recognitionQuality.recognition)
            .contains(.fastResults))
    }

    @MainActor
    func testFixedLocaleReportingAndPreferencePersistenceDoNotChangePlaybackOrOrdinaryPreference() throws {
        let name = "InterpretationSpeed." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(model.interpretationSpeed, .balanced)
        model.selectTiming(.sentence)
        model.playbackStrategy = .complete
        for speed in InterpretationSpeed.allCases {
            model.selectInterpretationSpeed(speed)
            let fresh = TranslationViewModel(defaults: defaults)
            XCTAssertEqual(fresh.interpretationSpeed, speed)
            XCTAssertEqual(fresh.playbackStrategy, .complete)
            XCTAssertEqual(fresh.listeningTiming, .sentence)
            let reporting = SpeechRecognizer.reportingOptions(lowLatency: true, speed: speed)
            XCTAssertTrue(reporting.contains(.volatileResults))
            XCTAssertEqual(reporting.contains(.fastResults), speed != .accurate)
            XCTAssertFalse(SpeechRecognizer.reportingOptions(lowLatency: false, speed: speed).contains(.fastResults))
        }
    }
    #endif
}
