import AVFAudio
import AudioToolbox
import UIKit

struct AudioSnapshot {
    var hasBeenChecked = false
    var microphone: CaptureSource?
    var inputName = "尚未检查"
    var outputName = "尚未检查"
    var farFieldSupported = false
    var farFieldEnabled = false
    var output = OutputCapability()
    var detail = "开始听译时检查输入与输出。"
}

@MainActor
final class AudioController {
    private let session = AVAudioSession.sharedInstance()
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let synthesizer = AVSpeechSynthesizer()
    private var capturedAudio: BufferedMicrophoneAudio?
    private var synthesisContinuation: SpeechPCMProducer.Stream.Continuation?
    private var playbackCompletionContinuation: AsyncThrowingStream<Void, Error>.Continuation?
    private var observers: [NSObjectProtocol] = []
    private var sessionObservers: [NSObjectProtocol] = []
    private var sessionObserverID = UUID()
    private var sessionFailure: String?
    private var sessionFailureHandler: (@MainActor (String) -> Void)?
    private var ownsActiveSession = false
    private var expectedHardwareOutput: AVAudioFormat?
    private var hasScheduledSpeech = false
    private var tapInstalled = false
    private var playbackFormat: AVAudioFormat?
    private var expectedInputUID: String?
    private var expectedOutputUID: String?
    private var selectedSource: CaptureSource = .headset
    private var captureRequired = false
    private var mixingSourcePlayback = false
    private var phoneInputOnly = false
    private var followsDevices = false
    private var automaticInput = false
    private var inputRetry = HeadsetInputRetry()
    private var routeWatch: Task<Void, Never>?
    private var handoffRequested = false
    private var requiresFarField = false
    private var partnerSpeaker = false
    private var selectedSide: OutputSide = .both
    private var playbackGeneration = UUID()
    private var routeGeneration = UUID()
    private(set) var snapshot = AudioSnapshot()

    init() { synthesizer.usesApplicationAudioSession = true }

    var inputFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    static var headphonesSelected: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outputs.count == 1 && outputs.first.map(Self.isHeadphone) == true
    }

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in continuation.resume(returning: granted) }
        }
    }

    func configure(source: CaptureSource, side: OutputSide = .both, probeStereo: Bool = false,
                   farField: Bool = true, allowPhoneOnly: Bool = false, mixWithOthers: Bool = false) async throws -> AudioSnapshot {
        try Task.checkCancellation()
        try checkSession()
        let originalOutput = session.currentRoute.outputs.first
        let continuingCapture = ownsActiveSession && !partnerSpeaker && (session.category == .playAndRecord || session.category == .record)
        stop(keepingSessionActive: continuingCapture)
        observeSession()
        selectedSide = side
        snapshot = AudioSnapshot()
        selectedSource = source
        captureRequired = true
        followsDevices = allowPhoneOnly && source != .headset
        automaticInput = source == .automatic
        requiresFarField = source == .headset && farField
        var options: AVAudioSession.CategoryOptions = []
        if requiresFarField {
            guard #available(iOS 26.2, *) else {
                throw PipelineError.message("耳机远场收音需要 iOS 26.2 或更新版本。可主动选择手机麦克风备用。")
            }
            options = [.allowBluetoothHFP, .farFieldInput]
        } else if source == .automatic {
            options = [.allowBluetoothHFP, .allowBluetoothA2DP]
        } else if source == .headset {
            options = [.allowBluetoothHFP]
        } else {
            options = [.allowBluetoothA2DP]
        }
        if mixWithOthers { options.insert(.mixWithOthers) }
        if session.category != .playAndRecord || session.mode != .default || session.categoryOptions != options {
            try session.setCategory(.playAndRecord, mode: .default, options: options)
        }
        if !ownsActiveSession {
            try session.setActive(true)
            ownsActiveSession = true
        }
        if automaticInput, session.preferredInput?.portType == .builtInMic {
            try? session.setPreferredInput(nil)
        }
        let bluetoothHint: RoutePortIdentity? = originalOutput.flatMap { port in
            source == .headset && Self.isBluetooth(port) ? Self.identity(port) : nil
        }
        var negotiation = CaptureRouteNegotiation(selectedHeadphones: bluetoothHint)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var triedStereo = false
        var preferenceError: String?
        var candidateUID: String?
        var candidateSince = 0.0
        var unavailableHeadsetUID: String?
        repeat {
            try Task.checkCancellation()
            try checkSession()
            let now = ProcessInfo.processInfo.systemUptime
            let route = session.currentRoute
            let active = route.inputs.count == 1 ? route.inputs.first : nil
            let output = route.outputs.count == 1 ? route.outputs.first : nil
            let available = session.availableInputs ?? []
            var preferred = automaticInput ? Self.preferredHeadset(in: available, output: output, active: active) : nil
            if let candidate = preferred {
                if candidate.uid != candidateUID { candidateUID = candidate.uid; candidateSince = now }
                if followsDevices, now - candidateSince >= 2,
                   active?.uid != candidate.uid || output.map(Self.isHeadphone) != true {
                    unavailableHeadsetUID = candidate.uid
                }
                if unavailableHeadsetUID == candidate.uid {
                    if active?.uid == candidate.uid && output.map(Self.isHeadphone) == true {
                        unavailableHeadsetUID = nil
                    } else { preferred = nil }
                }
            } else {
                candidateUID = nil
                unavailableHeadsetUID = nil
            }
            let resolved: CaptureSource = automaticInput ? (preferred == nil ? .phone : .headset) : source
            if resolved != selectedSource || (preferred != nil && negotiation.target?.uid != preferred?.uid) {
                selectedSource = resolved
                negotiation = CaptureRouteNegotiation(selectedHeadphones: preferred)
            }
            let inputs = available.filter { Self.accepts($0, source: resolved) }
            let matched = active.flatMap { Self.accepts($0, source: resolved) ? Self.identity($0) : nil }
            let selected = negotiation.choose(available: inputs.map(Self.identity), active: matched,
                                              output: output.map(Self.identity))
            if let selected, let port = inputs.first(where: { $0.uid == selected.uid }),
               negotiation.shouldRequest(selected.uid, activeUID: matched?.uid, now: now) {
                do { try session.setPreferredInput(port); preferenceError = nil }
                catch { preferenceError = error.localizedDescription }
            }
            let privateOutput = output.flatMap { Self.isHeadphone($0) ? $0.uid : nil }
            if let selected, matched?.uid == selected.uid, privateOutput != nil,
               (side != .both || probeStereo), !triedStereo {
                triedStereo = true
                requestStereoIfSupported()
            }
            let subtitlesOnly = followsDevices && privateOutput == nil && resolved == .phone
            let ok = (!requiresFarField || Self.farFieldEnabled(active)) &&
                (subtitlesOnly || side == .both || (privateOutput != nil && inspectRoute().output.permits(side)))
            let outputUID = subtitlesOnly ? output?.uid : privateOutput
            if negotiation.ready(input: matched?.uid, output: outputUID, capabilitiesOK: ok, now: now) {
                expectedInputUID = matched?.uid
                expectedOutputUID = outputUID
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ProcessInfo.processInfo.systemUptime < deadline
        try Task.checkCancellation()
        snapshot = inspectRoute()
        if expectedInputUID == nil {
            let reason: String
            if negotiation.target == nil {
                reason = "无法唯一确定所选麦克风。请在系统音频输出中选中所戴耳机，再点“检查耳机”。"
            } else if session.currentRoute.inputs.first?.uid != negotiation.target?.uid {
                reason = "系统未切换到“" + (negotiation.target?.name ?? source.name) + "”。"
            } else if !snapshot.output.isHeadphones {
                reason = "请将系统音频输出切换到耳机。"
            } else if requiresFarField && !snapshot.farFieldEnabled {
                reason = snapshot.farFieldSupported ? "系统尚未启用耳机远场收音。" : "当前耳机路由未提供远场收音。"
            } else if !snapshot.output.permits(side) {
                reason = "当前录放音路由未提供指定耳侧，请在设置中选择双耳后重试。"
            } else {
                reason = "麦克风或耳机路由尚未稳定，请重新检查。"
            }
            let details = [reason, routeSummary(), preferenceError].compactMap { $0 }.joined(separator: " ")
            snapshot.detail = details
            throw PipelineError.message(details)
        }
        try validateRoute()
        snapshot.microphone = selectedSource
        if snapshot.output.isHeadphones {
            try configureOutputGraph()
            snapshot.detail = "\(snapshot.inputName) 收音 · \(snapshot.outputName) 播放"
        } else {
            snapshot.detail = "iPhone 收音 · 仅显示字幕"
        }
        return snapshot
    }

    /// Face-to-face on a bare phone has no playback graph while recording.
    /// Loudspeaker playback is a separate operation after the tap has been removed.
    func configurePhoneMicrophone() async throws {
        try Task.checkCancellation()
        try checkSession()
        stop()
        snapshot = AudioSnapshot()
        selectedSource = .phone
        observeSession()
        selectedSide = .both
        requiresFarField = false
        captureRequired = true
        phoneInputOnly = true
        try session.setCategory(.record, mode: .default, options: [])
        try session.setActive(true)
        ownsActiveSession = true
        var nextRequest: TimeInterval = 0
        var observedMic: String?
        var observedSince: TimeInterval = 0
        for _ in 0..<40 {
            try Task.checkCancellation()
            try checkSession()
            let now = ProcessInfo.processInfo.systemUptime
            let inputs = session.currentRoute.inputs
            if inputs.count == 1, let mic = inputs.first, mic.portType == .builtInMic {
                if observedMic != mic.uid { observedMic = mic.uid; observedSince = now }
                if now - observedSince >= 0.15 {
                    expectedInputUID = mic.uid
                    snapshot.hasBeenChecked = true
                    snapshot.inputName = mic.portName
                    snapshot.outputName = "仅收音"
                    snapshot.detail = "使用 iPhone 麦克风，点喇叭时播放译文。"
                    try validateRoute()
                    return
                }
            } else { observedMic = nil }
            if now >= nextRequest, let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }),
               session.preferredInput?.uid != mic.uid || observedMic == nil {
                try? session.setPreferredInput(mic)
                nextRequest = now + 1
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw PipelineError.message("未能启用 iPhone 内置麦克风，请检查输入设备后重试。" + routeSummary())
    }

    /// Output-only routing for replay or for translation over another app's audio.
    func configurePlayback(side: OutputSide, mixWithSource: Bool = false, replaySpeed: ReplaySpeed = .normal,
                           onRouteFailure: @escaping @MainActor (String) -> Void) async throws -> AudioSnapshot {
        try Task.checkCancellation()
        stop()
        snapshot = AudioSnapshot()
        captureRequired = false
        observeSession()
        mixingSourcePlayback = mixWithSource
        selectedSide = side
        try session.setCategory(.playback, mode: mixWithSource ? .default : .spokenAudio,
                                options: mixWithSource ? [.mixWithOthers] : [])
        try session.setActive(true)
        ownsActiveSession = true
        var triedStereo = false
        var previousOutput: String?
        for _ in 0..<50 {
            try Task.checkCancellation()
            try checkSession()
            let route = session.currentRoute
            if route.outputs.count == 1, let port = route.outputs.first, Self.isHeadphone(port) {
                if side != .both && !triedStereo {
                    triedStereo = true
                    requestStereoIfSupported()
                }
                if previousOutput == port.uid && inspectRoute().output.permits(side) { break }
                previousOutput = port.uid
            } else {
                previousOutput = nil
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        snapshot = inspectRoute()
        snapshot.inputName = mixWithSource ? "其他 App 播放声音" : "未启用（仅回听）"
        guard snapshot.output.permits(side) else {
            throw PipelineError.message("当前输出无法向所选耳机或耳侧播放，请检查耳机设置。")
        }
        expectedOutputUID = session.currentRoute.outputs.first?.uid
        expectedInputUID = nil
        try configureOutputGraph(replaySpeed: mixWithSource ? .normal : replaySpeed)
        try validateRoute()
        engine.prepare()
        try engine.start()
        try validateRoute()
        observeRoute(onFailure: onRouteFailure)
        snapshot.detail = mixWithSource ? "系统播放音频输入，译音与原声混合播放" : "回听中，麦克风未启用"
        return snapshot
    }

    func start(side: OutputSide, onDeviceChange: (@MainActor () -> Void)? = nil,
               onLevel: @escaping @MainActor (Float) -> Void,
               onRouteFailure: @escaping @MainActor (String) -> Void)
        throws -> BufferedMicrophoneAudio {
        try checkSession()
        if !phoneInputOnly && playbackFormat != nil {
            guard inspectRoute().output.permits(side) else {
                throw PipelineError.message("当前路由不能保证指定耳播放。请主动选择双耳，或更换支持左右声道的路由。")
            }
        }
        selectedSide = side
        try validateRoute()
        let format = inputFormat
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw PipelineError.message("麦克风音频格式无效。")
        }
        let capture = BufferedMicrophoneAudio(format: format)
        capturedAudio = capture
        let token = routeGeneration
        let canFollow = followsDevices
        let meter = InputLevelMeter()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable [weak self] buffer, _ in
            // A new hardware format can arrive before the route notification. Do not
            // put it in the old FIFO: doing so terminates its reader before the handoff.
            if canFollow, let onDeviceChange, buffer.frameLength > 0, buffer.format != capture.format {
                Task { @MainActor in
                    guard let self, self.routeGeneration == token else { return }
                    self.requestHandoff(onDeviceChange)
                }
                return
            }
            if let error = capture.append(buffer) {
                Task { @MainActor in
                    guard let self, self.routeGeneration == token else { return }
                    onRouteFailure(error.localizedDescription)
                }
                return
            }
            if let level = meter.measure(buffer) {
                Task { @MainActor in onLevel(level) }
            }
        }
        tapInstalled = true
        engine.prepare()
        try engine.start()
        try validateRoute()
        observeRoute(onDeviceChange: onDeviceChange, onFailure: onRouteFailure)
        return capture
    }

    /// A route may move between negotiation and engine.start(), before observers
    /// are installed. Retry this narrow race without starting a new listening session.
    func startListening(source: CaptureSource, side: OutputSide, mixWithOthers: Bool = false,
                        onDeviceChange: @escaping @MainActor () -> Void,
                        onLevel: @escaping @MainActor (Float) -> Void,
                        onFailure: @escaping @MainActor (String) -> Void) async throws -> BufferedMicrophoneAudio {
        for attempt in 1...3 {
            let initial = session.currentRoute
            do {
                _ = try await configure(source: source, side: side, allowPhoneOnly: true, mixWithOthers: mixWithOthers)
                try Task.checkCancellation()
                return try start(side: side, onDeviceChange: onDeviceChange, onLevel: onLevel, onRouteFailure: onFailure)
            } catch {
                try Task.checkCancellation()
                try checkSession()
                let current = session.currentRoute
                let moved = initial.inputs.first?.uid != current.inputs.first?.uid || initial.outputs.first?.uid != current.outputs.first?.uid
                guard attempt < 3, followsDevices, session.category == .playAndRecord, needsDeviceSwitch || moved else { throw error }
                stop(keepingSessionActive: true)
                try await Task.sleep(for: .milliseconds(180))
            }
        }
        throw PipelineError.message("音频设备尚未就绪。")
    }

    func speak(_ text: String, language: AppLanguage, rate: Float,
               onFirstBufferScheduled: (@MainActor () -> Void)? = nil) async throws {
        try Task.checkCancellation()
        guard let playbackFormat else { throw PipelineError.message("音频尚未启动。") }
        try validateRoute()
        guard let voice = AVSpeechSynthesisVoice(language: language.speechLocale) else {
            throw PipelineError.message("没有所选语言的系统语音，请在系统设置中安装对应声音。")
        }
        guard text.count <= 1800 else { throw PipelineError.oversizedSegment }
        let token = UUID()
        playbackGeneration = token
        // Bound producer lead by duration (512 × 80 ms in live mode), independent of
        // the often tiny fragments delivered by AVSpeechSynthesizer.write.
        let pair = SpeechPCMProducer.Stream.makeStream(bufferingPolicy: .bufferingOldest(512))
        let completions = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingOldest(4))
        playbackCompletionContinuation = completions.continuation
        synthesisContinuation = pair.continuation
        var completionIterator = completions.stream.makeAsyncIterator()
        let producer = SpeechPCMProducer(format: playbackFormat, side: selectedSide, live: captureRequired || mixingSourcePlayback,
                                         continuation: pair.continuation)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = min(max(rate, 0.35), 0.65)
        synthesizer.write(utterance, toBufferCallback: producer.receive)
        var inFlight = 0
        var started = false
        var scheduledFinalBuffer = false
        do {
            for try await packet in pair.stream {
                try Task.checkCancellation()
                guard playbackGeneration == token else { throw CancellationError() }
                try validateRoute()
                guard engine.isRunning else { throw PipelineError.message("当前音频引擎已停止。") }
                player.scheduleBuffer(packet.buffer, completionCallbackType: packet.completionType) { _ in
                    completions.continuation.yield(())
                }
                if packet.isFinal { scheduledFinalBuffer = true }
                hasScheduledSpeech = true
                if !player.isPlaying { player.play() }
                if !started {
                    started = true
                    onFirstBufferScheduled?()
                }
                inFlight += 1
                if inFlight == 4 {
                    guard try await completionIterator.next() != nil else { throw CancellationError() }
                    inFlight -= 1
                }
            }
            while inFlight > 0 {
                try Task.checkCancellation()
                guard playbackGeneration == token,
                      try await completionIterator.next() != nil else { throw CancellationError() }
                inFlight -= 1
            }
            try Task.checkCancellation()
            guard playbackGeneration == token else { throw CancellationError() }
            guard scheduledFinalBuffer else { throw PipelineError.message("语音播放未完成。") }
        } catch {
            if playbackGeneration == token { stopSpeech() }
            throw error
        }
        if playbackGeneration == token {
            hasScheduledSpeech = false
            synthesisContinuation = nil
            playbackCompletionContinuation?.finish()
            playbackCompletionContinuation = nil
        }
    }

    /// Only after private output routing is confirmed and capture has stopped.
    /// Stream the original into the very same side-isolated playback graph as TTS.
    func playOriginal(_ samples: [Int16]) async throws {
        try Task.checkCancellation()
        guard !samples.isEmpty, !captureRequired, !mixingSourcePlayback, !partnerSpeaker,
              let playbackFormat, engine.isRunning, let inputFormat = AVAudioFormat(
                standardFormatWithSampleRate: Double(OriginalSpeechArchive.sampleRate), channels: 1) else {
            throw PipelineError.message("请先暂停听译并连接耳机，再回听原声。")
        }
        try validateRoute()
        let token = UUID()
        playbackGeneration = token
        let converter = PCMConverter(to: playbackFormat)
        let completions = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingOldest(4))
        playbackCompletionContinuation = completions.continuation
        var iterator = completions.stream.makeAsyncIterator()
        var scheduled = 0
        func schedule(_ buffer: AVAudioPCMBuffer, final: Bool) async throws {
            try Task.checkCancellation()
            guard playbackGeneration == token, engine.isRunning else { throw CancellationError() }
            try validateRoute()
            try PCMUtilities.isolate(buffer, side: selectedSide)
            player.scheduleBuffer(buffer, completionCallbackType: final ? .dataPlayedBack : .dataConsumed) { _ in
                completions.continuation.yield(())
            }
            hasScheduledSpeech = true
            if !player.isPlaying { player.play() }
            scheduled += 1
            if scheduled >= 4 {
                guard try await iterator.next() != nil else { throw CancellationError() }
                scheduled -= 1
            }
        }
        do {
            var last: AVAudioPCMBuffer?
            let blockSize = OriginalSpeechArchive.sampleRate / 5
            for offset in stride(from: 0, to: samples.count, by: blockSize) {
                try Task.checkCancellation()
                let count = min(blockSize, samples.count - offset)
                guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(count)),
                      let channel = input.floatChannelData?[0] else { throw PipelineError.message("无法读取这段原声。") }
                input.frameLength = AVAudioFrameCount(count)
                for i in 0..<count { channel[i] = Float(samples[offset + i]) / 32_768 }
                if let converted = try converter.convert(input) {
                    if let last { try await schedule(last, final: false) }
                    last = converted
                }
            }
            for tail in try converter.finish() {
                if let last { try await schedule(last, final: false) }
                last = tail
            }
            guard let last else { throw PipelineError.message("此片段没有可回听的原声。") }
            try await schedule(last, final: true)
            while scheduled > 0 {
                try Task.checkCancellation()
                guard playbackGeneration == token, try await iterator.next() != nil else { throw CancellationError() }
                scheduled -= 1
            }
            try Task.checkCancellation()
            guard playbackGeneration == token else { throw CancellationError() }
            try validateRoute()
            hasScheduledSpeech = false
            playbackCompletionContinuation?.finish()
            playbackCompletionContinuation = nil
        } catch {
            if playbackGeneration == token { stopSpeech() }
            throw error
        }
    }

    func stopSpeech() {
        hasScheduledSpeech = false
        playbackGeneration = UUID()
        synthesisContinuation?.finish(throwing: CancellationError())
        synthesisContinuation = nil
        synthesizer.stopSpeaking(at: .immediate)
        playbackCompletionContinuation?.finish(throwing: CancellationError())
        playbackCompletionContinuation = nil
        if player.engine != nil { player.stop() }
    }

    func finishTurnCapture(keepingSessionActive: Bool = false) {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        capturedAudio?.finishInput()
        capturedAudio = nil
        stop(keepingSessionActive: keepingSessionActive)
    }

    /// Public playback is a distinct, explicit operation after capture has stopped.
    func configurePartnerSpeaker(onFailure: @escaping @MainActor (String) -> Void) async throws {
        try Task.checkCancellation()
        stop()
        selectedSide = .both
        observeSession()
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])
        try session.setActive(true)
        ownsActiveSession = true
        partnerSpeaker = true
        try session.overrideOutputAudioPort(.speaker)
        for _ in 0..<20 {
            try Task.checkCancellation()
            try checkSession()
            if session.currentRoute.outputs.count == 1, session.currentRoute.outputs.first?.portType == .builtInSpeaker { break }
            try await Task.sleep(for: .milliseconds(75))
        }
        try Task.checkCancellation()
        expectedOutputUID = session.currentRoute.outputs.first?.uid
        try validateRoute()
        snapshot = inspectRoute()
        try configureOutputGraph()
        engine.prepare()
        try engine.start()
        try validateRoute()
        observeRoute(onFailure: onFailure)
    }

    /// A conversational handoff requires the last speaker buffer to finish and
    /// the public override to be cleared. The listener then negotiates its own
    /// private route before enabling the microphone.
    func releasePartnerSpeaker() throws {
        guard partnerSpeaker, engine.isRunning else { throw PipelineError.message("手机外放已中断，请点听对方重新收听。") }
        try validateRoute()
        try session.overrideOutputAudioPort(.none)
        partnerSpeaker = false
    }

    func stop(keepingSessionActive: Bool = false) {
        routeGeneration = UUID()
        routeWatch?.cancel()
        routeWatch = nil
        handoffRequested = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if !keepingSessionActive {
            sessionObserverID = UUID()
            for observer in sessionObservers { NotificationCenter.default.removeObserver(observer) }
            sessionObservers.removeAll()
            sessionFailureHandler = nil
            sessionFailure = nil
        }
        stopSpeech()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        capturedAudio?.discard()
        capturedAudio = nil
        playbackFormat = nil
        expectedHardwareOutput = nil
        expectedInputUID = nil
        expectedOutputUID = nil
        captureRequired = false
        mixingSourcePlayback = false
        phoneInputOnly = false
        followsDevices = false
        automaticInput = false
        if !keepingSessionActive { inputRetry = HeadsetInputRetry() }
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        if partnerSpeaker {
            try? session.overrideOutputAudioPort(.none)
            partnerSpeaker = false
        }
        if ownsActiveSession && !keepingSessionActive {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            ownsActiveSession = false
        }
    }

    private func configureOutputGraph(replaySpeed: ReplaySpeed = .normal) throws {
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: hardware.sampleRate,
                                        channels: snapshot.output.supportsSingleEar ? 2 : 1) else {
            throw PipelineError.message("当前耳机播放格式不可用。")
        }
        expectedHardwareOutput = hardware
        playbackFormat = format
        engine.attach(player)
        if replaySpeed == .normal {
            engine.connect(player, to: engine.mainMixerNode, format: format)
        } else {
            // Use time stretching rather than changing PCM sample-rate metadata or
            // multiplying the nonlinear AVSpeechUtterance.rate control.
            let stretch = AVAudioUnitTimePitch()
            stretch.rate = replaySpeed.multiplier
            engine.attach(stretch)
            engine.connect(player, to: stretch, format: format)
            engine.connect(stretch, to: engine.mainMixerNode, format: format)
        }
    }

    private func inspectRoute() -> AudioSnapshot {
        let route = session.currentRoute
        let input = route.inputs.first
        let output = route.outputs.first
        let channels = output?.channels ?? []
        let hardwareCount = Int(engine.outputNode.outputFormat(forBus: 0).channelCount)
        let stereoLabels = channels.count == 2 && channels[0].channelLabel == kAudioChannelLabel_Left
            && channels[1].channelLabel == kAudioChannelLabel_Right
        var result = AudioSnapshot()
        result.hasBeenChecked = true
        result.inputName = input?.portName ?? "无输入"
        result.outputName = output?.portName ?? "无输出"
        result.output = OutputCapability(channelCount: min(channels.count, hardwareCount),
                                         hasLeftRightLabels: stereoLabels,
                                         systemMono: UIAccessibility.isMonoAudioEnabled,
                                         isHeadphones: route.outputs.count == 1 && output.map(Self.isHeadphone) == true)
        if #available(iOS 26.2, *), let capability = input?.bluetoothMicrophoneExtension?.farFieldCapture {
            result.farFieldSupported = capability.isSupported
            result.farFieldEnabled = capability.isEnabled
        }
        result.detail = result.output.supportsSingleEar ? "检测到独立左右声道；物理听感仍需确认" : "当前路由未确认独立左右声道，仅可选择双耳"
        return result
    }

    private static func identity(_ port: AVAudioSessionPortDescription) -> RoutePortIdentity {
        RoutePortIdentity(uid: port.uid, name: port.portName)
    }

    private static func isBluetooth(_ port: AVAudioSessionPortDescription) -> Bool {
        [.bluetoothHFP, .bluetoothA2DP, .bluetoothLE].contains(port.portType)
    }

    private static func isHeadphone(_ port: AVAudioSessionPortDescription) -> Bool {
        isBluetooth(port) || port.portType == .headphones
    }

    private static func accepts(_ port: AVAudioSessionPortDescription, source: CaptureSource) -> Bool {
        source == .phone ? port.portType == .builtInMic : [.bluetoothHFP, .bluetoothLE, .headsetMic].contains(port.portType)
    }

    private static func preferredHeadset(in available: [AVAudioSessionPortDescription], output: AVAudioSessionPortDescription?,
                                         active: AVAudioSessionPortDescription?) -> RoutePortIdentity? {
        if output?.portType == .headphones {
            if let active, active.portType == .headsetMic { return identity(active) }
            let wired = available.filter { $0.portType == .headsetMic }
            return wired.count == 1 ? identity(wired[0]) : nil
        }
        let routedHeadset = output.flatMap { isHeadphone($0) ? identity($0) : nil }
        return preferredListeningMic(headsets: available.filter { accepts($0, source: .headset) }.map(identity),
                                     output: routedHeadset, active: active.flatMap { accepts($0, source: .headset) ? identity($0) : nil })
    }

    var needsDeviceSwitch: Bool {
        guard sessionFailure == nil, followsDevices, session.category == .playAndRecord,
              let expectedInputUID, let expectedOutputUID else { return false }
        let route = session.currentRoute
        guard route.inputs.count == 1, let input = route.inputs.first,
              route.outputs.count == 1, let output = route.outputs.first else { return true }
        let expected = CaptureRouteIdentity(input: expectedInputUID, output: expectedOutputUID, headphones: snapshot.output.isHeadphones)
        let actual = CaptureRouteIdentity(input: input.uid, output: output.uid, headphones: Self.isHeadphone(output))
        return expected != actual || (tapInstalled && (!engine.isRunning || !hardwareFormatsMatch))
    }

    private var hardwareFormatsMatch: Bool {
        (playbackFormat == nil || expectedHardwareOutput == engine.outputNode.outputFormat(forBus: 0))
            && (!captureRequired || capturedAudio?.format == inputFormat)
    }

    private func requestAvailableHeadset() {
        guard automaticInput, selectedSource == .phone else { return }
        let inputs = session.availableInputs ?? []
        let route = session.currentRoute
        let candidate = Self.preferredHeadset(in: inputs, output: route.outputs.first, active: route.inputs.first)
        guard inputRetry.shouldRequest(candidate?.uid, routed: Self.headphonesSelected, now: ProcessInfo.processInfo.systemUptime),
              let candidate, let port = inputs.first(where: { $0.uid == candidate.uid }) else { return }
        try? session.setPreferredInput(port)
    }

    private func requestHandoff(_ action: @MainActor () -> Void) {
        guard !handoffRequested else { return }
        handoffRequested = true
        stopSpeech()
        action()
    }

    private static func farFieldEnabled(_ port: AVAudioSessionPortDescription?) -> Bool {
        if #available(iOS 26.2, *) { return port?.bluetoothMicrophoneExtension?.farFieldCapture.isEnabled == true }
        return false
    }

    private func requestStereoIfSupported() {
        if session.maximumOutputNumberOfChannels >= 2 && session.outputNumberOfChannels != 2 {
            try? session.setPreferredOutputNumberOfChannels(2)
        }
    }

    private func routeSummary() -> String {
        let route = session.currentRoute
        func names(_ ports: [AVAudioSessionPortDescription]) -> String {
            ports.isEmpty ? "无" : ports.map { "\($0.portName)（\($0.portType.rawValue)）" }.joined(separator: "、")
        }
        return "实际输入：\(names(route.inputs))，输出：\(names(route.outputs))。"
    }

    private func validateRoute() throws {
        try checkSession()
        let route = session.currentRoute
        if phoneInputOnly {
            guard captureRequired, session.category == .record, route.inputs.count == 1,
                  let mic = route.inputs.first, mic.portType == .builtInMic, mic.uid == expectedInputUID else {
                throw PipelineError.message("iPhone 内置麦克风已切换，请重新开始手机对话。" + routeSummary())
            }
            return
        }
        if partnerSpeaker {
            guard !captureRequired, session.category == .playAndRecord, route.outputs.count == 1,
                  let port = route.outputs.first, port.portType == .builtInSpeaker, port.uid == expectedOutputUID else {
                throw PipelineError.message("手机扬声器不可用。可以把屏幕上的译文给对方看。")
            }
            return
        }
        if captureRequired {
            guard session.category == .playAndRecord, route.inputs.count == 1, let input = route.inputs.first,
                  input.uid == expectedInputUID, Self.accepts(input, source: selectedSource) else {
                throw PipelineError.message("当前麦克风或录音模式与启动时不一致。" + routeSummary())
            }
        } else if session.category != .playback {
            throw PipelineError.message("系统已切换音频播放模式。" + routeSummary())
        }
        if followsDevices, playbackFormat == nil, selectedSource == .phone, route.outputs.count == 1,
           let output = route.outputs.first, output.uid == expectedOutputUID, !Self.isHeadphone(output) { return }
        guard let output = route.outputs.first, route.outputs.count == 1,
              output.uid == expectedOutputUID, Self.isHeadphone(output) else {
            throw PipelineError.message("耳机已断开或输出设备已切换。" + routeSummary())
        }
        if selectedSide != .both && !inspectRoute().output.permits(selectedSide) {
            throw PipelineError.message("当前耳机声道无法单独向所选耳侧播放。请检查声道或选择双耳。")
        }
        if captureRequired && requiresFarField && !Self.farFieldEnabled(route.inputs.first) {
            throw PipelineError.message("系统已停用耳机远场收音。" + routeSummary())
        }
    }

    private func observeRoute(onDeviceChange: (@MainActor () -> Void)? = nil,
                              onFailure: @escaping @MainActor (String) -> Void) {
        sessionFailureHandler = onFailure
        let token = routeGeneration
        let center = NotificationCenter.default
        var names: [Notification.Name] = [AVAudioSession.routeChangeNotification,
                                         .AVAudioEngineConfigurationChange,
                                         UIAccessibility.monoAudioStatusDidChangeNotification]
        if followsDevices { names.append(AVAudioSession.availableInputsChangeNotification) }
        if followsDevices, let onDeviceChange {
            // Re-read the active route, including just after observer installation.
            // Some Bluetooth notifications precede the HFP/A2DP inventory update.
            routeWatch = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do {
                        guard let self, self.routeGeneration == token, self.sessionFailure == nil else { return }
                        if self.needsDeviceSwitch {
                            self.requestHandoff(onDeviceChange)
                            return
                        }
                        if self.session.category == .playAndRecord { self.requestAvailableHeadset() }
                    }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        }
        for name in names {
            let object: AnyObject? = name == .AVAudioEngineConfigurationChange ? engine :
                (name == UIAccessibility.monoAudioStatusDidChangeNotification || name == AVAudioSession.availableInputsChangeNotification ? nil : session)
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                let signal: AudioSessionSignal
                switch name {
                case .AVAudioEngineConfigurationChange: signal = .engineChanged
                case UIAccessibility.monoAudioStatusDidChangeNotification: signal = .monoChanged
                default: signal = .routeChanged
                }
                // Leave the notification callback before tearing down the engine.
                Task { @MainActor in
                    guard let self, self.routeGeneration == token, self.sessionFailure == nil else { return }
                    if (signal == .routeChanged || signal == .engineChanged), let onDeviceChange, self.needsDeviceSwitch {
                        self.requestHandoff(onDeviceChange)
                        return
                    }
                    var invalid: String?
                    do { try self.validateRoute() } catch { invalid = error.localizedDescription }
                    let running = self.engine.isRunning
                    let formatsOK = invalid == nil && running && self.hardwareFormatsMatch
                    let playerStopped = signal == .engineChanged && self.hasScheduledSpeech && !self.player.isPlaying
                    if playerStopped, self.followsDevices, invalid == nil, let onDeviceChange {
                        self.requestHandoff(onDeviceChange)
                        return
                    }
                    if signal == .routeChanged, self.followsDevices, formatsOK { self.requestAvailableHeadset() }
                    let reason = signal.pauseReason(routeFailure: invalid, engineRunning: running, formatMatches: formatsOK)
                        ?? (playerStopped ? "系统重新配置音频引擎时中止了当前播报。" : nil)
                    if let reason {
                        self.snapshot.inputName = self.session.currentRoute.inputs.first?.portName ?? "无输入"
                        self.snapshot.outputName = self.session.currentRoute.outputs.first?.portName ?? "无输出"
                        self.snapshot.detail = reason
                        self.stopSpeech()
                        onFailure(reason + " 已暂停，请手动恢复。")
                    }
                }
            })
        }
    }

    private func checkSession() throws {
        if let sessionFailure { throw PipelineError.message(sessionFailure) }
    }

    /// Interruptions belong to the listening session, even between the old and new engine.
    private func observeSession() {
        guard sessionObservers.isEmpty else { return }
        let token = sessionObserverID
        let names = [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereLostNotification,
                     AVAudioSession.mediaServicesWereResetNotification]
        for name in names {
            sessionObservers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] event in
                let signal: AudioSessionSignal
                if name == AVAudioSession.interruptionNotification {
                    let type = (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                    guard type != AVAudioSession.InterruptionType.ended.rawValue else { return }
                    signal = .interruptionBegan
                } else { signal = .servicesLost }
                Task { @MainActor in
                    guard let self, self.sessionObserverID == token, let reason = signal.immediateStop else { return }
                    self.sessionFailure = reason
                    self.stopSpeech()
                    self.sessionFailureHandler?(reason + " 已暂停，请手动恢复。")
                }
            })
        }
    }
}

/// Used by one serial audio tap; throttles UI metering to roughly 10 Hz.
final class InputLevelMeter: @unchecked Sendable {
    private var samplesSinceUpdate = 0

    func measure(_ buffer: AVAudioPCMBuffer) -> Float? {
        samplesSinceUpdate += Int(buffer.frameLength)
        guard samplesSinceUpdate >= Int(buffer.format.sampleRate / 10),
              let channel = buffer.floatChannelData?.pointee, buffer.frameLength > 0 else { return nil }
        samplesSinceUpdate = 0
        var squareSum: Float = 0
        for index in 0..<Int(buffer.frameLength) { squareSum += channel[index] * channel[index] }
        let rms = sqrt(squareSum / Float(buffer.frameLength))
        let decibels = 20 * log10(max(rms, 0.00001))
        return min(1, max(0, (decibels + 60) / 60))
    }
}
