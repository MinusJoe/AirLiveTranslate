import XCTest
#if os(iOS)
import AVFAudio
#endif
@testable import AirPodsTranslator

final class AudioRoutePolicyTests: XCTestCase {
    private let headphones = RoutePortIdentity(uid: "out-a2dp", name: "My headphones")
    private let mic = RoutePortIdentity(uid: "in-hfp", name: "My headphones")
    private let other = RoutePortIdentity(uid: "other", name: "Other headset")

    func testPronunciationNeverFallsThroughToSpeakerWhenHeadphonesDetach() throws {
        let active = try XCTUnwrap(PronunciationRoute(requestedHeadphones: true, outputID: "buds",
                                                     headphones: true, phoneSpeaker: false))
        XCTAssertTrue(active.accepts(outputID: "buds", headphones: true, phoneSpeaker: false))
        XCTAssertFalse(active.accepts(outputID: "phone", headphones: false, phoneSpeaker: true))
        XCTAssertFalse(active.accepts(outputID: "other", headphones: true, phoneSpeaker: false))
        XCTAssertFalse(active.accepts(outputID: "buds", headphones: false, phoneSpeaker: true))
        XCTAssertNil(PronunciationRoute(requestedHeadphones: true, outputID: "phone",
                                        headphones: false, phoneSpeaker: true))
    }

    func testPronunciationUsesHeadphonesSelectedDuringActivationOrBuiltInSpeaker() throws {
        let phone = try XCTUnwrap(PronunciationRoute(requestedHeadphones: false, outputID: "phone",
                                                    headphones: false, phoneSpeaker: true))
        XCTAssertTrue(phone.accepts(outputID: "phone", headphones: false, phoneSpeaker: true))
        XCTAssertFalse(phone.accepts(outputID: "buds", headphones: true, phoneSpeaker: false))
        let newHeadphones = try XCTUnwrap(PronunciationRoute(requestedHeadphones: false, outputID: "buds",
                                                           headphones: true, phoneSpeaker: false))
        XCTAssertTrue(newHeadphones.headphones)
        XCTAssertNil(PronunciationRoute(requestedHeadphones: false, outputID: "TV",
                                        headphones: false, phoneSpeaker: false))
    }

    func testStrictHeadsetRequiresActualEnabledFarFieldAndEnrollmentDoesNot() {
        let strict = ListeningFieldPolicy(source: .headset, farField: true)
        XCTAssertEqual(strict, .required)
        XCTAssertFalse(strict.accepts(supported: false, enabled: false))
        XCTAssertFalse(strict.accepts(supported: true, enabled: false))
        XCTAssertFalse(strict.accepts(supported: false, enabled: true))
        XCTAssertTrue(strict.accepts(supported: true, enabled: true))
        let preferred = ListeningFieldPolicy(source: .automatic, farField: true)
        XCTAssertEqual(preferred, .preferred)
        XCTAssertTrue(preferred.accepts(supported: true, enabled: false))
        XCTAssertEqual(ListeningFieldPolicy(source: .phone, farField: true), .off)
        for source in CaptureSource.allCases {
            XCTAssertEqual(ListeningFieldPolicy(source: source, farField: false), .off)
        }
    }

    func testFarFieldWaitsBrieflyForActivationButDoesNotPenalizePlainHeadsets() {
        var policy = AutomaticMicNegotiation(requestingFarField: true)
        XCTAssertEqual(policy.next(candidateUID: mic.uid, activeUID: mic.uid, headphones: true,
                                   bluetooth: true, supported: true, enabled: false, now: 0), .waitForInventory)
        XCTAssertEqual(policy.next(candidateUID: mic.uid, activeUID: mic.uid, headphones: true,
                                   bluetooth: true, supported: true, enabled: true, now: 0.25), .headset)
        XCTAssertNil(policy.reason(for: .headset, policy: .preferred, supported: true, enabled: true))
        XCTAssertEqual(policy.next(candidateUID: mic.uid, activeUID: mic.uid, headphones: true,
                                   bluetooth: true, supported: true, enabled: false, now: 1), .headset)
        XCTAssertNotNil(policy.reason(for: .headset, policy: .preferred, supported: true, enabled: false))
        var plain = AutomaticMicNegotiation(requestingFarField: true)
        XCTAssertEqual(plain.next(candidateUID: mic.uid, activeUID: mic.uid, headphones: true,
                                  bluetooth: true, supported: false, enabled: false, now: 0), .headset)
        XCTAssertNotNil(plain.reason(for: .headset, policy: .preferred, supported: false, enabled: false))
        XCTAssertNil(plain.reason(for: .headset, policy: .off, supported: false, enabled: false))
    }

    func testAutomaticMicRetriesOrdinaryOnlyOnceAndReturnsToHeadsetWhenReady() {
        var policy = AutomaticMicNegotiation(requestingFarField: true)
        func advance(_ uid: String, now: TimeInterval, active: String = "builtin") -> AutomaticMicNegotiation.Step {
            policy.next(candidateUID: uid, activeUID: active, headphones: true, bluetooth: true,
                        supported: false, enabled: false, now: now)
        }
        XCTAssertEqual(advance("HFP", now: 0), .headset)
        XCTAssertEqual(advance("LE", now: 1.5), .retryOrdinary)
        XCTAssertFalse(policy.requestingFarField)
        XCTAssertEqual(advance("LE", now: 1.6), .headset)
        XCTAssertEqual(advance("HFP", now: 3.2), .phone)
        XCTAssertNotNil(policy.reason(for: .phone, policy: .preferred, supported: false, enabled: false))
        XCTAssertEqual(advance("HFP", now: 4), .phone)
        XCTAssertEqual(advance("HFP", now: 5, active: "HFP"), .headset)
        XCTAssertNil(policy.phoneReason)
        XCTAssertNotNil(policy.reason(for: .headset, policy: .preferred, supported: true, enabled: false))
        XCTAssertNil(policy.reason(for: .headset, policy: .preferred, supported: true, enabled: true))
    }

    func testAutomaticMicNoHeadphonesAndEarlyBluetoothDiscovery() {
        var policy = AutomaticMicNegotiation(requestingFarField: true)
        XCTAssertEqual(policy.next(candidateUID: nil, activeUID: "builtin", headphones: false,
                                   bluetooth: false, supported: false, enabled: false, now: 0), .phone)
        XCTAssertNil(policy.phoneReason)
        XCTAssertEqual(policy.next(candidateUID: nil, activeUID: "builtin", headphones: false,
                                   bluetooth: true, supported: false, enabled: false, now: 1), .waitForInventory)
        XCTAssertEqual(policy.next(candidateUID: nil, activeUID: "builtin", headphones: true,
                                   bluetooth: true, supported: false, enabled: false, now: 1.5), .retryOrdinary)
        XCTAssertEqual(policy.next(candidateUID: mic.uid, activeUID: mic.uid, headphones: true,
                                   bluetooth: true, supported: true, enabled: false, now: 1.6), .headset)
    }

    func testUnreachableHeadsetDefersRetryWithoutBlockingAnotherDevice() {
        var retry = HeadsetInputRetry()
        retry.deferUnreachable(mic.uid, routed: true, now: 4)
        XCTAssertFalse(retry.shouldRequest(mic.uid, routed: true, now: 4.5))
        XCTAssertTrue(retry.shouldRequest(mic.uid, routed: true, now: 5.1))
        XCTAssertFalse(retry.shouldRequest(mic.uid, routed: true, now: 5.2))
        XCTAssertTrue(retry.shouldRequest(other.uid, routed: true, now: 5.3))
    }

    func testAHeadsetArrivingDuringFallbackCanBeTriedOnceWithoutRepeatedRenegotiation() {
        var policy = AutomaticMicNegotiation(requestingFarField: false)
        func step(_ input: String?, _ time: Double) -> AutomaticMicNegotiation.Step {
            policy.next(candidateUID: input, activeUID: "phone", headphones: true, bluetooth: true,
                        supported: false, enabled: false, now: time)
        }
        XCTAssertEqual(step(nil, 0), .waitForInventory)
        XCTAssertEqual(step(nil, 0.5), .phone)
        XCTAssertEqual(step("late mic", 0.6), .headset)
        XCTAssertEqual(step("late mic", 2.1), .phone)
        XCTAssertEqual(step("replacement", 2.2), .phone)
    }

    func testStrictHeadsetNeverApprovesAnUnrelatedOrAmbiguousOutput() {
        XCTAssertFalse(mic.matchesHeadphones(nil, microphones: [mic]))
        XCTAssertFalse(mic.matchesHeadphones(other, microphones: [mic, other]))
        XCTAssertTrue(mic.matchesHeadphones(headphones, microphones: [mic]))
        let renamed = RoutePortIdentity(uid: "next", name: mic.name)
        XCTAssertTrue(renamed.matchesHeadphones(headphones, microphones: [mic]))
        XCTAssertFalse(mic.matchesHeadphones(headphones, microphones: [mic, renamed]))
        XCTAssertTrue(mic.matchesHeadphones(mic, microphones: [mic, renamed]))
    }

    func testOldInputFailureDoesNotCarryThirtySecondsOfBackoffToTheSelectedHeadset() {
        var retry = HeadsetInputRetry()
        for time in [0.0, 1, 3, 7, 15, 31] {
            XCTAssertTrue(retry.shouldRequest("old", routed: false, now: time))
        }
        retry.deferUnreachable("new", routed: true, now: 32)
        XCTAssertFalse(retry.shouldRequest("new", routed: true, now: 32.5))
        for time in [33.0, 35, 39, 43, 47] {
            XCTAssertTrue(retry.shouldRequest("new", routed: true, now: time))
        }
    }

    func testInputMeterReportsAnEntireIntervalIncludingEarlierSpeechAndResets() throws {
        var meter = InputMeterWindow()
        XCTAssertNil(meter.append(squareSum: 8, frameCount: 800, channelCount: 2, sampleRate: 16_000))
        let level = try XCTUnwrap(meter.append(squareSum: 0, frameCount: 800, channelCount: 2, sampleRate: 16_000))
        // Only one of two channels had a 0.1 sample in the first half.
        XCTAssertEqual(level, 0.56632, accuracy: 0.0001)
        XCTAssertEqual(meter.append(squareSum: 0, frameCount: 1600, channelCount: 2, sampleRate: 16_000), 0)
        XCTAssertNil(meter.append(squareSum: .nan, frameCount: 1600, channelCount: 1, sampleRate: 16_000))
    }

    #if os(iOS)
    func testTapMeterReadsSecondChannelAndSupportsInterleavedPCM() throws {
        for interleaved in [false, true] {
            let meter = InputLevelMeter()
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                                    channels: 2, interleaved: interleaved))
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
            pcm.frameLength = 1600
            let data = try XCTUnwrap(pcm.floatChannelData)
            for frame in 0..<1600 {
                data[0][frame * pcm.stride] = 0
                if interleaved { data[0][frame * 2 + 1] = 0.1 }
                else { data[1][frame] = 0.1 }
            }
            let result = try XCTUnwrap(meter.measure(pcm))
            XCTAssertEqual(result, 0.61650, accuracy: 0.0001)
        }
    }
    #endif

    func testAutomaticInputFollowsTheRoutedHeadsetAndFallsBackToThePhone() {
        XCTAssertEqual(preferredListeningMic(headsets: [other, mic], output: headphones, active: other), mic)
        XCTAssertNil(preferredListeningMic(headsets: [other], output: headphones, active: other))
        XCTAssertNil(preferredListeningMic(headsets: [], output: nil, active: nil))
        XCTAssertEqual(preferredListeningMic(headsets: [mic], output: nil, active: nil), mic)
        XCTAssertNil(preferredListeningMic(headsets: [other, mic], output: nil, active: nil))
        XCTAssertEqual(preferredListeningMic(headsets: [other, mic], output: nil, active: mic), mic)
    }

    func testPhoneCanKeepRecordingWhileTheSameBluetoothMicrophoneBecomesReady() {
        var retry = HeadsetInputRetry()
        XCTAssertFalse(retry.shouldRequest(nil, routed: false, now: 0))
        XCTAssertTrue(retry.shouldRequest(mic.uid, routed: false, now: 0.1))
        XCTAssertFalse(retry.shouldRequest(mic.uid, routed: false, now: 0.2))
        XCTAssertTrue(retry.shouldRequest(mic.uid, routed: false, now: 1.2))
        XCTAssertFalse(retry.shouldRequest(mic.uid, routed: false, now: 2))
        // A2DP arrives later with the same HFP UID. Act on the new output right away.
        XCTAssertTrue(retry.shouldRequest(mic.uid, routed: true, now: 2.1))
        XCTAssertFalse(retry.shouldRequest(mic.uid, routed: true, now: 2.2))
        XCTAssertTrue(retry.shouldRequest(mic.uid, routed: true, now: 3.2))
        XCTAssertFalse(retry.shouldRequest(nil, routed: false, now: 3.3))
        XCTAssertTrue(retry.shouldRequest(mic.uid, routed: false, now: 3.4))
        XCTAssertTrue(retry.shouldRequest(other.uid, routed: false, now: 3.5))
    }

    func testAlreadyRoutedHeadsetSurvivesAnEmptyOrStaleInputInventory() {
        for listed in [[], [other], [mic, other]] {
            let detected = preferredListeningMic(headsets: listed, output: headphones, active: mic)
            XCTAssertEqual(detected, mic)
            var route = CaptureRouteNegotiation(selectedHeadphones: detected)
            XCTAssertEqual(route.choose(available: listed, active: mic, output: headphones), mic)
            XCTAssertFalse(route.shouldRequest(mic.uid, activeUID: mic.uid, now: 1))
        }
        XCTAssertNil(preferredListeningMic(headsets: [], output: headphones, active: other))
        XCTAssertNil(preferredListeningMic(headsets: [other], output: headphones, active: nil))
    }

    func testPhoneMicrophoneAndHeadphoneOutputAreIndependent() {
        let phone = CaptureRouteIdentity(input: "builtin", output: "receiver", headphones: false)
        let phoneWithEarbuds = CaptureRouteIdentity(input: "builtin", output: headphones.uid, headphones: true)
        XCTAssertNotEqual(phone, phoneWithEarbuds)
        XCTAssertNotEqual(phoneWithEarbuds, CaptureRouteIdentity(input: mic.uid, output: headphones.uid, headphones: true))
        XCTAssertNotEqual(phoneWithEarbuds, CaptureRouteIdentity(input: "builtin", output: headphones.uid, headphones: false))
    }

    func testNewTranslationsWaitForAVerifiedOutputDuringHandoff() {
        XCTAssertEqual(LiveSpeechDelivery(starting: false, switching: false, headphones: false), .captions)
        for oldOutput in [true, false] {
            XCTAssertEqual(LiveSpeechDelivery(starting: true, switching: true, headphones: oldOutput), .waitForRoute)
        }
        XCTAssertEqual(LiveSpeechDelivery(starting: false, switching: false, headphones: true), .play)
        XCTAssertEqual(LiveSpeechDelivery(starting: true, switching: false, headphones: true), .captions)
    }

    func testSelectsSystemHeadphonesEvenIfAnotherMicrophoneIsListedFirst() {
        var policy = CaptureRouteNegotiation(selectedHeadphones: headphones)
        XCTAssertNil(policy.choose(available: [], active: nil, output: headphones))
        XCTAssertEqual(policy.choose(available: [other, mic], active: other, output: headphones), mic)
        XCTAssertNil(policy.choose(available: [other], active: other, output: other))
    }

    func testAmbiguousMicrophonesRequireUserSelection() {
        var policy = CaptureRouteNegotiation(selectedHeadphones: nil)
        XCTAssertNil(policy.choose(available: [other, mic], active: nil, output: nil))
        XCTAssertEqual(policy.choose(available: [other, mic], active: mic, output: headphones), mic)
    }

    func testReconcilesChangedBluetoothUIDOnlyOnMatchingActiveHeadphones() {
        let next = RoutePortIdentity(uid: "in-le", name: mic.name)
        var policy = CaptureRouteNegotiation(selectedHeadphones: headphones)
        XCTAssertEqual(policy.choose(available: [mic], active: nil, output: nil), mic)
        XCTAssertNil(policy.choose(available: [next], active: next, output: other))
        // iOS has activated the new input, but availableInputs has not refreshed yet.
        XCTAssertEqual(policy.choose(available: [mic], active: next, output: headphones), next)
    }

    func testNeverRequestsAlreadyActiveMicrophoneAndBoundsRetries() {
        var policy = CaptureRouteNegotiation(selectedHeadphones: nil)
        XCTAssertFalse(policy.shouldRequest(mic.uid, activeUID: mic.uid, now: 0))
        XCTAssertTrue(policy.shouldRequest(mic.uid, activeUID: nil, now: 1))
        XCTAssertFalse(policy.shouldRequest(mic.uid, activeUID: nil, now: 1.5))
        XCTAssertTrue(policy.shouldRequest(mic.uid, activeUID: nil, now: 2.1))
        XCTAssertFalse(policy.shouldRequest(mic.uid, activeUID: nil, now: 4))
    }

    func testWaitsThroughLateBluetoothActivationAndTransientSpeakerOutput() {
        var policy = CaptureRouteNegotiation(selectedHeadphones: nil)
        _ = policy.choose(available: [mic], active: nil, output: nil)
        XCTAssertFalse(policy.ready(input: nil, output: nil, capabilitiesOK: false, now: 0))
        XCTAssertFalse(policy.ready(input: mic.uid, output: headphones.uid, capabilitiesOK: true, now: 2))
        XCTAssertFalse(policy.ready(input: mic.uid, output: nil, capabilitiesOK: true, now: 2.1))
        XCTAssertFalse(policy.ready(input: mic.uid, output: headphones.uid, capabilitiesOK: true, now: 3))
        XCTAssertTrue(policy.ready(input: mic.uid, output: headphones.uid, capabilitiesOK: true, now: 3.3))
        XCTAssertFalse(policy.ready(input: other.uid, output: headphones.uid, capabilitiesOK: true, now: 3.5))
        XCTAssertFalse(policy.ready(input: mic.uid, output: headphones.uid, capabilitiesOK: false, now: 3.6))
    }

    func testNotificationsOnHealthyGraphDoNotInterruptCaptureOrReplay() {
        for signal in [AudioSessionSignal.routeChanged, .engineChanged, .monoChanged, .interruptionEnded] {
            XCTAssertNil(signal.pauseReason(routeFailure: nil, engineRunning: true, formatMatches: true))
        }
        for signal in [AudioSessionSignal.interruptionBegan, .servicesLost] {
            XCTAssertNotNil(signal.pauseReason(routeFailure: nil, engineRunning: true, formatMatches: true))
        }
    }

    func testRealRouteOrFormatLossStopsEvenOnOtherwiseBenignNotification() {
        XCTAssertEqual(AudioSessionSignal.routeChanged.pauseReason(routeFailure: "headphone disconnected", engineRunning: true, formatMatches: true), "headphone disconnected")
        XCTAssertNotNil(AudioSessionSignal.engineChanged.pauseReason(routeFailure: nil, engineRunning: false, formatMatches: true))
        XCTAssertNotNil(AudioSessionSignal.engineChanged.pauseReason(routeFailure: nil, engineRunning: true, formatMatches: false))
        XCTAssertNotNil(AudioSessionSignal.monoChanged.pauseReason(routeFailure: "single-ear output unavailable", engineRunning: true, formatMatches: true))
    }
}
