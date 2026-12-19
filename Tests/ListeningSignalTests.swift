import Foundation
import XCTest
@testable import AirPodsTranslator

final class ListeningSignalTests: XCTestCase {
    func testSileroFiltersOnlyCoveredLowConfidenceAudioAndKeepsUncertainSpeech() {
        var evidence = SileroEvidence()
        for i in 0...3 { evidence.append(index: i, probability: 0.02) }
        XCTAssertTrue(evidence.isNoise(start: 0, end: 1, mode: .standard))
        XCTAssertFalse(evidence.isNoise(start: 0, end: 1, mode: .off))
        XCTAssertFalse(evidence.isNoise(start: 0, end: 1.2, mode: .strong))
        XCTAssertFalse(evidence.isNoise(start: 0.2, end: 0.52, mode: .strong))
        evidence.append(index: 4, probability: 0.10)
        XCTAssertFalse(evidence.isNoise(start: 0, end: 1.25, mode: .standard))
        XCTAssertTrue(evidence.isNoise(start: 0, end: 1.25, mode: .strong))
        evidence.append(index: 5, probability: 0.95)
        XCTAssertFalse(evidence.isNoise(start: 0, end: 1.5, mode: .strong))
    }

    func testSileroDropsStaleEvidenceAcrossMissingChunksAndSessions() {
        var evidence = SileroEvidence()
        evidence.append(index: 0, probability: 0)
        evidence.append(index: 1, probability: .nan)
        evidence.append(index: 2, probability: 0)
        XCTAssertFalse(evidence.isNoise(start: 0, end: 0.75, mode: .strong))
        for i in 3...270 { evidence.append(index: i, probability: 0) }
        XCTAssertFalse(evidence.isNoise(start: 0, end: 1, mode: .strong))
        XCTAssertTrue(evidence.isNoise(start: 68, end: 69, mode: .strong))
        XCTAssertFalse(SileroEvidence().isNoise(start: 68, end: 69, mode: .strong))
    }

    func testLoudHissCannotLockOutQuietVoicedOnset() {
        var detector = AdaptiveSpeechDetector()
        var hiss = HeadsetChannelLevel()
        var quiet = HeadsetChannelLevel()
        for index in 0..<320 {
            hiss.add(index.isMultiple(of: 2) ? 0.09 : -0.09)
            let phase = 2 * Double.pi * 200 * Double(index) / 16_000
            quiet.add(Float(0.0015 * (cos(phase) + 0.6 * cos(2 * phase))))
        }
        for _ in 0..<60 { _ = detector.noise(hiss, seconds: 0.02, mode: .strong) }
        XCTAssertFalse(detector.noise(quiet, seconds: 0.02, mode: .strong))
    }

    func testStationaryBackgroundIsLearnedButChangingSpeechReopensImmediately() {
        func frame(_ strength: Double) -> HeadsetChannelLevel {
            var level = HeadsetChannelLevel()
            for index in 0..<320 {
                let x = 2 * Double.pi * 200 * Double(index) / 16_000
                level.add(Float(strength * (cos(x) + 0.6 * cos(2 * x))))
            }
            return level
        }
        for mode in ListeningNoise.allCases {
            var detector = AdaptiveSpeechDetector()
            let motor = frame(0.01)
            XCTAssertFalse(detector.noise(motor, seconds: 0.02, mode: mode))
            for _ in 0..<40 { _ = detector.noise(motor, seconds: 0.02, mode: mode) }
            XCTAssertEqual(detector.noise(motor, seconds: 0.02, mode: mode), mode != .off)
            XCTAssertFalse(detector.noise(frame(0.015), seconds: 0.02, mode: mode))
        }
    }

    private var weak: [Float] {
        (0..<320).map { i -> Float in
            switch i % 16 {
            case 0: return 0.004
            case 1: return -0.004
            default: return 0
            }
        }
    }

    func testBoundedGainReturnsToUnityForSilenceAndProtectsLoudTransient() {
        var gain = HeadsetGain()
        let first = gain.update(rms: 0.001, peak: 0.004, seconds: 0.06)
        XCTAssertEqual(first.start, 1)
        XCTAssertGreaterThan(first.end, 1)
        XCTAssertLessThanOrEqual(first.end, 6)
        let loud = gain.update(rms: 0.25, peak: 0.97, seconds: 0.02)
        XCTAssertEqual(loud.start, 1)
        XCTAssertEqual(loud.end, 1)
        XCTAssertEqual(gain.update(rms: 0, peak: 0, seconds: 0.02).end, 1)
        XCTAssertEqual(gain.update(rms: .nan, peak: 1, seconds: 0.02).end, 1)
        XCTAssertEqual(gain.update(rms: 0.001, peak: 0.0011, seconds: 0.1).end, 1)
    }

    func testWeakSpeechGateRejectsHissAndConstantSignal() {
        var gate = HeadsetGate()
        XCTAssertTrue(gate.accepts(weak, rms: 0.001414))
        XCTAssertFalse(gate.accepts([Float](repeating: 0.001, count: 320), rms: 0.001))
        let hiss: [Float] = (0..<320).map { $0.isMultiple(of: 2) ? 0.024 : -0.024 }
        XCTAssertFalse(gate.accepts(hiss, rms: 0.024))
        XCTAssertFalse(gate.accepts([], rms: 0))
    }

    func testWeakClipIncludesLeadAndEndsAfterTwelveQuietFramesOnlyOnHeadset() throws {
        let lead = [Float](repeating: 0, count: 10 * 320)
        let word = Array(repeating: weak, count: 6).flatMap { $0 }
        let tail = [Float](repeating: 0, count: 12 * 320)
        var mic = UtteranceWindower(fast: true, simultaneous: true)
        XCTAssertTrue(mic.append(lead + word + tail).isEmpty)
        XCTAssertNil(mic.finish())
        var headset = UtteranceWindower(fast: true, farField: true, simultaneous: true)
        XCTAssertTrue(headset.appendTimed(lead + word + Array(tail.dropLast())).isEmpty)
        let clip = try XCTUnwrap(headset.appendTimed([0]).first)
        XCTAssertEqual(clip.start, 0.04, accuracy: 0.00001)
        XCTAssertEqual(clip.end, 0.56, accuracy: 0.00001)
        XCTAssertEqual(clip.samples.count, 26 * 320)
        XCTAssertNil(headset.finish())
    }

    func testHardCutKeepsShortAdjacentTailButNotIsolatedClicks() {
        var fast = UtteranceWindower(fast: true, simultaneous: true)
        let voice = [Float](repeating: 0.1, count: 65_600)
        let silence = [Float](repeating: 0, count: 3_840)
        let clips = fast.appendTimed(voice + silence)
        XCTAssertEqual(clips.map(\.endFrame), [64_000, 69_440])
        XCTAssertEqual(clips.last?.start, 4)
        var spaced = UtteranceWindower(fast: true, simultaneous: true)
        XCTAssertEqual(spaced.append(Array(voice.prefix(64_000))).count, 1)
        XCTAssertTrue(spaced.append(silence + Array(voice.suffix(1_600)) + silence).isEmpty)
    }

    func testEnrollmentNeverEnablesSensitiveWindowing() {
        var enrollment = UtteranceWindower(enrollment: true, farField: true, simultaneous: true)
        XCTAssertTrue(enrollment.append(Array(repeating: weak, count: 150).flatMap { $0 }).isEmpty)
        XCTAssertNil(enrollment.finish())
        XCTAssertEqual(enrollment.maximumSeconds, 9)
    }

    func testQuietSamplesBelowVisibleScaleAreDifferentFromDigitalSilence() throws {
        var meter = InputMeterWindow()
        var probe = HeadsetProbe()
        let silence = try XCTUnwrap(meter.append(squareSum: 0, frameCount: 1600, channelCount: 1, sampleRate: 16000))
        probe.sample(silence, decibels: meter.lastDecibels)
        XCTAssertNil(meter.lastDecibels)
        XCTAssertTrue(probe.result.contains("静音"))
        let quiet = try XCTUnwrap(meter.append(squareSum: 0.000016, frameCount: 1600, channelCount: 1, sampleRate: 16000))
        XCTAssertEqual(quiet, silence)
        probe.sample(quiet, decibels: meter.lastDecibels)
        XCTAssertEqual(try XCTUnwrap(probe.highestDecibels), -80, accuracy: 0.001)
        XCTAssertTrue(probe.result.contains("偏弱"))
    }

    func testHeadsetProbeDoesNotTreatScatteredImpulsesAsContinuousSpeech() {
        var probe = HeadsetProbe()
        probe.sample(.nan)
        XCTAssertEqual(probe.readings, 0)
        XCTAssertTrue(probe.result.contains("未收到"))
        probe.sample(0.02)
        XCTAssertTrue(probe.result.contains("偏弱"))
        for _ in 0..<8 { probe.sample(0.8); probe.sample(0.03) }
        XCTAssertTrue(probe.result.contains("间断"))
        XCTAssertEqual(probe.longestRun, 1)
        for _ in 0..<5 { probe.sample(0.18) }
        XCTAssertTrue(probe.result.contains("检测到音频信号"))
        XCTAssertEqual(probe.peak, 0.8)
    }

    func testInputDiagnosticsDistinguishSilenceEmptyRecognitionAndNormalPause() {
        var signal = LiveInputDiagnostics()
        for tick in 0...60 { signal.measure(0.04, at: Double(tick) / 10) }
        XCTAssertTrue(signal.warning(at: 6, automatic: true)?.contains("输入偏低") == true)
        signal.measure(0.55, at: 6.1)
        signal.window(true)
        signal.window(false)
        XCTAssertTrue(signal.warning(at: 6.2, automatic: true)?.contains("尚未识别") == true)
        XCTAssertNil(signal.warning(at: 6.2, automatic: false))
        signal.received(at: 6.3, final: true)
        for tick in 64...130 { signal.measure(0, at: Double(tick) / 10) }
        XCTAssertEqual(signal.peak, 0)
        XCTAssertNil(signal.warning(at: 13, automatic: true))
        signal.window(true)
        signal.window(false)
        signal.measure(0.35, at: 13.1)
        XCTAssertNotNil(signal.warning(at: 13.2, automatic: true))
    }

    func testTranslationPreviewCanBeReadButCannotBeReplayed() throws {
        var caption = Caption(id: UUID(), original: "A room for two", sourceLanguage: .english)
        caption.status = .translating
        caption.partialTranslation = "双人"
        XCTAssertEqual(try XCTUnwrap(ReadingLine(caption: caption)).text, "双人")
        XCTAssertFalse(ReplayPolicy.canReplay(caption))
        caption.partialIsLocal = true
        XCTAssertEqual(ReadingLine(caption: caption)?.note, "本机预译 · 等待校正")
        caption.isProvisional = true
        caption.finishUnconfirmed()
        XCTAssertNil(caption.visiblePartial)
        XCTAssertTrue(caption.partialTranslation.isEmpty)
        XCTAssertEqual(ReadingLine(caption: caption)?.text, caption.original)
        XCTAssertFalse(ReplayPolicy.canReplay(caption))
    }

    #if os(iOS)
    @MainActor
    func testLocalChoiceOverridesRemoteOnlyForSimultaneousModeAndPersists() throws {
        let suite = "listening-options-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = TranslationViewModel(defaults: defaults)
        model.selectTiming(.clause)
        XCTAssertEqual(model.effectiveTranslationMode, .local)
        XCTAssertTrue(model.enhanceHeadset)
        XCTAssertTrue(model.accentAssist)
        let config = MeetingConnection(baseURL: "https://proxy.invalid/v1", model: "fast")
        let service = SavedModelService(id: UUID(), name: "Test", config: config, models: [])
        try model.modelPreferences.saveService(service, key: "", useForAll: true)
        XCTAssertNotNil(model.liveConnection)
        model.selectTranslationMode(.local)
        model.enhanceHeadset = false
        model.accentAssist = false
        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertNil(restored.liveConnection)
        XCTAssertFalse(restored.enhanceHeadset)
        XCTAssertFalse(restored.accentAssist)
        restored.selectTiming(.sentence)
        XCTAssertNil(restored.liveConnection)
        restored.selectTiming(.clause)
        restored.selectTranslationMode(.hybrid)
        XCTAssertEqual(restored.liveConnection?.model, "fast")
    }
    #endif
}
