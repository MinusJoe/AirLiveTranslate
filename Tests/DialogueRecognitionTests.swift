import Foundation
import XCTest
@testable import AirPodsTranslator

final class DialogueRecognitionTests: XCTestCase {
    private let silence = [Float](repeating: 0, count: 320)
    private func tone(_ frequency: Double, gain: Double = 0.05) -> [Float] {
        (0..<320).map { Float(gain * sin(2 * Double.pi * frequency * Double($0) / 16_000)) }
    }

    // Controlled waveform, not a recorded voice or an ASR accuracy benchmark.
    private func harmonicFrames(_ count: Int, gain: Double = 0.012) -> [Float] {
        let wave: [Float] = (0..<320).map { index in
            let x = 2 * Double.pi * 200 * Double(index) / 16_000
            return Float(gain * (cos(x) + 0.6 * cos(2 * x)))
        }
        return (0..<count).flatMap { index -> [Float] in
            let volume = Float(1.0 + 0.35 * sin(Double(index) * 0.9))
            return wave.map { $0 * volume }
        }
    }

    func testHighConfidenceIsIndependentOfTranslationAndAdaptiveWindowLength() throws {
        let pace = ListeningPace()
        pace.observe(.init(text: "Welcome", isFinal: true, start: 0, end: 1), language: .english,
                     pending: 0, audio: 4)
        for speed in InterpretationSpeed.allCases {
            var window = UtteranceWindower(simultaneous: true, speed: speed, automaticListening: true,
                                           quality: .high, noiseMode: .standard, pace: pace)
            XCTAssertEqual(window.maximumSeconds, 5)
            XCTAssertTrue(window.appendTimed(harmonicFrames(18)).isEmpty)
            let evidence = try XCTUnwrap(window.partialClip?.liveEvidence)
            XCTAssertEqual(evidence.speed, .accurate)
            XCTAssertFalse(evidence.acceptsLanguage(0.83))
            XCTAssertEqual(window.maximumSeconds, 4)
            let clip = try XCTUnwrap(window.appendTimed(harmonicFrames(190)).first)
            XCTAssertEqual(clip.windowLimit, 4)
            XCTAssertEqual(clip.samples.count, 64_000)
            XCTAssertEqual(window.maximumSeconds, 5)
        }
    }

    func testNoiseStrengthControlsShortOnsetsWithoutChangingLanguageChecks() {
        for filter in ListeningNoise.allCases {
            var window = UtteranceWindower(simultaneous: true, speed: .fast, automaticListening: true,
                                           quality: .high, noiseMode: filter)
            _ = window.appendTimed(harmonicFrames(8))
            let evidence = window.finishTimed()?.liveEvidence
            if filter == .strong { XCTAssertNil(evidence) }
            else { XCTAssertEqual(evidence?.speed, .accurate) }
        }
    }

    func testNoiseFramesDoNotOpenTextWindowsOnEitherInput() {
        let clicks = (0..<40).flatMap { index -> [Float] in
            index.isMultiple(of: 3) ? harmonicFrames(1) : silence
        }
        let hiss = (0..<16_000).map { $0.isMultiple(of: 2) ? Float(0.08) : -0.08 }
        let samples: [[Float]] = [clicks, hiss, [Float](repeating: 0.02, count: 16_000),
                                  Array(repeating: tone(50), count: 70).flatMap { $0 },
                                  Array(repeating: tone(440), count: 80).flatMap { $0 },
                                  harmonicFrames(4)]
        for speed in InterpretationSpeed.allCases {
            for headset in [false, true] {
                for input in samples {
                    var window = UtteranceWindower(farField: headset, dialogue: DialogueRecognitionControl(speed))
                    XCTAssertTrue(window.appendTimed(input).isEmpty)
                    XCTAssertNil(window.finishTimed())
                }
            }
        }
    }

    func testColoredNoiseDoesNotKeepTheWindowOpenOrGenerateNewTurns() throws {
        var state: UInt64 = 67
        var last: Float = 0
        var noise = [Float]()
        for _ in 0..<48_000 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            let value = Float(state >> 48) / 65_536 - 0.5
            last = 0.94 * last + value * 0.005
            noise.append(last)
        }
        for speed in InterpretationSpeed.allCases {
            var window = UtteranceWindower(dialogue: DialogueRecognitionControl(speed))
            let clips = window.appendTimed(harmonicFrames(18) + noise)
            XCTAssertEqual(clips.count, 1)
            let turn = try XCTUnwrap(clips.first)
            XCTAssertLessThan(turn.end, 1.0)
            XCTAssertNil(window.finishTimed())
        }
    }

    func testQuietModulatedHeadsetAudioAndLeadInSurvive() throws {
        for speed in InterpretationSpeed.allCases {
            let start = Array(repeating: silence, count: 10).flatMap { $0 }
            let word = harmonicFrames(18, gain: 0.0018)
            var window = UtteranceWindower(farField: true, dialogue: DialogueRecognitionControl(speed))
            XCTAssertTrue(window.appendTimed(start + word).isEmpty)
            let clip = try XCTUnwrap(window.finishTimed())
            XCTAssertEqual(clip.dialogue?.speed, speed)
            XCTAssertEqual(clip.start, 0.04, accuracy: 0.0001)
            XCTAssertEqual(Array(clip.samples.suffix(word.count)), word)
        }
    }

    func testModeIsFrozenUntilCurrentWindowEnds() throws {
        let control = DialogueRecognitionControl(.fast)
        var window = UtteranceWindower(dialogue: control)
        let word = harmonicFrames(16)
        XCTAssertTrue(window.appendTimed(word).isEmpty)
        control.speed = .accurate
        let tail = Array(repeating: silence, count: 12).flatMap { $0 }
        let first = try XCTUnwrap(window.appendTimed(tail).first)
        XCTAssertEqual(first.dialogue?.speed, .fast)
        XCTAssertEqual(first.samples.count, word.count + tail.count)
        XCTAssertTrue(window.appendTimed(word + tail).isEmpty)
        let rest = Array(repeating: silence, count: 11).flatMap { $0 }
        let second = try XCTUnwrap(window.appendTimed(rest).first)
        XCTAssertEqual(second.dialogue?.speed, .accurate)
        XCTAssertNil(window.finishTimed())
    }

    func testEightContinuousFramesReachBalancedRecognitionButNotAccurate() {
        let sample = harmonicFrames(8)
        for speed in InterpretationSpeed.allCases {
            var window = UtteranceWindower(dialogue: DialogueRecognitionControl(speed))
            XCTAssertTrue(window.appendTimed(sample).isEmpty)
            XCTAssertEqual(window.finishTimed() != nil, speed != .accurate)
        }
    }

    func testContinuousToneDoesNotHoldOpenAnUtterance() throws {
        let speech = harmonicFrames(18)
        let hum = Array(repeating: tone(200), count: 150).flatMap { $0 }
        for speed in InterpretationSpeed.allCases {
            var window = UtteranceWindower(dialogue: DialogueRecognitionControl(speed))
            let clips = window.appendTimed(speech + hum)
            XCTAssertEqual(clips.count, 1)
            let clip = try XCTUnwrap(clips.first)
            XCTAssertLessThan(clip.end, 1.0)
            XCTAssertNil(window.finishTimed())
        }
    }

    func testDialogueModeDoesNotAffectEnrollmentOrLiveTiming() {
        let control = DialogueRecognitionControl(.accurate)
        var enrollment = UtteranceWindower(enrollment: true, dialogue: control)
        XCTAssertTrue(enrollment.appendTimed(harmonicFrames(22)).isEmpty)
        XCTAssertNil(enrollment.finishTimed())
        var live = UtteranceWindower(simultaneous: true, speed: .fast, dialogue: control)
        XCTAssertEqual(live.maximumSeconds, 3)
        let tail = Array(repeating: silence, count: 9).flatMap { $0 }
        let clips = live.appendTimed(harmonicFrames(15) + tail)
        XCTAssertEqual(clips.count, 1)
        XCTAssertNil(clips.first?.dialogue)
    }

    func testAutomaticNoiseCannotReachPreviewOrFinalOnEitherInput() {
        let motor = harmonicFrames(1, gain: 0.002)
        let stationary = Array(repeating: motor, count: 42).flatMap { $0 }
        let ramp = stationary.enumerated().map { index, value in
            value * min(6, 1 + Float(index) / 500)
        }
        let hiss = (0..<320 * 42).map { $0.isMultiple(of: 2) ? Float(0.08) : -0.08 }
        let clicks = (0..<42).flatMap { $0.isMultiple(of: 3) ? harmonicFrames(1) : silence }
        let hum = Array(repeating: tone(200), count: 42).flatMap { $0 }
        let drift = [Float](repeating: 0.03, count: 320 * 42)
        for speed in InterpretationSpeed.allCases {
            for headset in [false, true] {
                for input in [stationary, ramp, hiss, clicks, hum, drift] {
                    var window = UtteranceWindower(farField: headset, simultaneous: true,
                                                    speed: speed, automaticListening: true)
                    for start in stride(from: 0, to: input.count, by: 320) {
                        let frame = Array(input[start..<(start + 320)])
                        XCTAssertTrue(window.appendTimed(frame).isEmpty)
                        XCTAssertNil(window.partialClip)
                    }
                    XCTAssertNil(window.finishTimed())
                }
            }
        }
    }

    func testAutomaticListeningRejectsColoredNoiseAcrossChunkBoundaries() {
        var seed: UInt64 = 67
        var last: Float = 0
        let rumble: [Float] = (0..<32_000).map { _ in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            last = 0.94 * last + (Float(seed >> 48) / 65_536 - 0.5) * 0.005
            return last
        }
        for simultaneous in [false, true] {
            for headset in [false, true] {
                var window = UtteranceWindower(farField: headset, simultaneous: simultaneous,
                                                automaticListening: true)
                for i in stride(from: 0, to: rumble.count, by: 517) {
                    XCTAssertTrue(window.appendTimed(Array(rumble[i..<min(i + 517, rumble.count)])).isEmpty)
                    XCTAssertNil(window.partialClip)
                }
                XCTAssertNil(window.finishTimed())
            }
        }
    }

    func testLoudHissDoesNotMaskNextQuietWordAndDoesNotCountAsSpeech() throws {
        let hiss = (0..<16_000).map { $0.isMultiple(of: 2) ? Float(0.08) : -0.08 }
        for speed in InterpretationSpeed.allCases {
            for headset in [false, true] {
                var window = UtteranceWindower(farField: headset, simultaneous: true, speed: speed,
                                                automaticListening: true)
                let word = harmonicFrames(18, gain: headset ? 0.0018 : 0.012)
                XCTAssertTrue(window.appendTimed(hiss + word).isEmpty)
                let preview = try XCTUnwrap(window.partialClip)
                XCTAssertEqual(preview.liveEvidence?.speed, speed)
                XCTAssertEqual(preview.start, 0.84, accuracy: 0.0001)
                let pause = Array(repeating: silence, count: speed.window.quietFrames).flatMap { $0 }
                let finalClip = try XCTUnwrap(window.appendTimed(pause).first)
                XCTAssertEqual(finalClip.start, preview.start)
                XCTAssertEqual(finalClip.endFrame, Int64(hiss.count + word.count + pause.count))
                let evidence = try XCTUnwrap(finalClip.liveEvidence)
                XCTAssertEqual(evidence.seconds, 0.36, accuracy: 0.0001)
                XCTAssertEqual(Array(finalClip.samples.dropFirst(8 * 320).prefix(word.count)), word)
                XCTAssertTrue(evidence.acceptsLiveText("はい", language: .japanese))
                XCTAssertTrue(evidence.acceptsLiveText("OK", language: .english))
                XCTAssertFalse(evidence.acceptsLanguage(0.64))
            }
        }
    }

    func testAutomaticSpeechKeepsItsHardCutAndRejectsNewNoiseOnset() throws {
        for speed in InterpretationSpeed.allCases {
            var window = UtteranceWindower(simultaneous: true, speed: speed, automaticListening: true)
            let voice = harmonicFrames(speed.window.limitSeconds * 50)
            let clip = try XCTUnwrap(window.appendTimed(voice).first)
            XCTAssertEqual(clip.endFrame, Int64(voice.count))
            XCTAssertNotNil(clip.liveEvidence)
            let adjacent = harmonicFrames(5)
            XCTAssertTrue(window.appendTimed(adjacent).isEmpty)
            let tail = try XCTUnwrap(window.finishTimed())
            XCTAssertEqual(tail.start, clip.end)
            XCTAssertEqual(tail.samples, adjacent)
            XCTAssertFalse(try XCTUnwrap(clip.liveEvidence).acceptsLiveText("Thank you.", language: nil))
            var spaced = UtteranceWindower(simultaneous: true, speed: speed, automaticListening: true)
            XCTAssertEqual(spaced.appendTimed(voice).count, 1)
            XCTAssertTrue(spaced.appendTimed(silence + adjacent).isEmpty)
            XCTAssertNil(spaced.finishTimed())
        }
    }

    func testNoSpeakerNoTranscriptAndNoDoubleCountingOfOverlap() throws {
        let balanced = DialogueRecognition(speed: .balanced)
        XCTAssertNil(balanced.evidence(in: [], sampleCount: 16_000))
        XCTAssertNil(balanced.evidence(in: [(.nan, 0.8), (1.1, 2.0), (0.3, 0.1)], sampleCount: 16_000))
        XCTAssertNil(balanced.evidence(in: [(0, 0.13), (0, 0.13)], sampleCount: 16_000))
        let hit = try XCTUnwrap(balanced.evidence(in: [(0.5, 1.5), (-0.4, 0.2), (0.5, 0.8)], sampleCount: 16_000))
        XCTAssertEqual(hit.seconds, 0.7, accuracy: 0.0001)
        XCTAssertNil(balanced.evidence(in: [(0.1, 0.27)], sampleCount: 80_000))
        XCTAssertNotNil(balanced.evidence(in: [(0.1, 0.27)], sampleCount: 9_600))
        XCTAssertNil(DialogueRecognition(speed: .accurate).evidence(in: [(0.1, 0.27)], sampleCount: 9_600))
    }

    func testShortAnswersMustHaveStrongEvidenceWithoutWordBlacklists() {
        let brief = DialogueSpeechEvidence(speed: .balanced, seconds: 0.3)
        XCTAssertTrue(brief.acceptsLanguage(0.91))
        XCTAssertFalse(brief.acceptsLanguage(0.72))
        XCTAssertTrue(brief.acceptsWhisper(average: -0.32, noSpeech: 0, compression: 1))
        for (word, language) in [("好", AppLanguage.chinese), ("Yes", .english), ("はい", .japanese), ("네", .korean)] {
            XCTAssertTrue(brief.acceptsText(word, language: language))
            XCTAssertFalse(brief.acceptsText(word, language: nil))
        }
        XCTAssertFalse(brief.acceptsText("...?!", language: .english))
        XCTAssertFalse(brief.acceptsText("This text cannot fit inside this short audio clip.", language: .english))
        XCTAssertFalse(brief.acceptsWhisper(average: -1.4, noSpeech: 0, compression: 1))
        XCTAssertFalse(brief.acceptsWhisper(average: -0.05, noSpeech: 0.95, compression: 1))
        XCTAssertFalse(brief.acceptsWhisper(average: -0.05, noSpeech: 0, compression: 3.4))
    }

    func testBothEnginesRespectSensitivityAndRejectNonSpeechEvents() {
        let modes = InterpretationSpeed.allCases.map { DialogueSpeechEvidence(speed: $0, seconds: 0.9) }
        XCTAssertEqual(modes.map { $0.acceptsLanguage(0.65) }, [true, false, false])
        XCTAssertEqual(modes.map { $0.acceptsLanguage(0.75) }, [true, true, false])
        XCTAssertEqual(modes.map { $0.acceptsWhisper(average: -0.92, noSpeech: 0, compression: 1) }, [true, true, false])
        for mode in modes {
            for event in ["BGM", "Applause", "Cough", "Sneeze", "Laughter", "Sing", "Cry", "Breath"] {
                XCTAssertFalse(mode.acceptsSenseVoice(event: event, probability: 0.82, noSpeech: 0))
            }
            XCTAssertFalse(mode.acceptsSenseVoice(event: "Speech", probability: 1, noSpeech: 0.91))
            XCTAssertTrue(mode.acceptsSenseVoice(event: "Speech_Noise", probability: 0.95, noSpeech: 0.03))
            XCTAssertFalse(mode.acceptsLanguage(.nan))
        }
    }

    #if os(iOS)
    @MainActor
    func testSelectionIsIndependentAndRestored() throws {
        let suite = "DuoWave.dialogueMode." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(InterpretationSpeed.fast.rawValue, forKey: "live.interpretationSpeed")
        let first = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(first.dialogue.recognitionSpeed, .balanced)
        first.dialogue.selectRecognitionSpeed(.accurate)
        XCTAssertEqual(first.interpretationSpeed, .fast)
        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(restored.dialogue.recognitionSpeed, .accurate)
        XCTAssertEqual(restored.interpretationSpeed, .fast)
        XCTAssertFalse(restored.dialogueOwnsAudio)
        XCTAssertEqual(restored.dialogue.phase, .idle)
    }
    #endif
}
