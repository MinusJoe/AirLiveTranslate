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
    var fallbackReason: String?
    var hardwareSampleRate: Double = 0
    var inputChannelCount: Int = 0
    var inputModeLabel: String {
        switch microphone {
        case .headset: return farFieldEnabled ? "耳机远场" : "耳机普通收音"
        case .phone: return "iPhone 麦克风"
        default: return "未收音"
        }
    }
    var farFieldStatus: String {
        guard microphone == .headset else { return "不适用" }
        if farFieldEnabled { return "已启用" }
        return farFieldSupported ? "支持，未启用" : "当前输入未提供"
    }
    var output = OutputCapability()
    var detail = "开始听译时检查输入与输出。"
}

@MainActor
final class AudioController {
    private let session = AVAudioSession.sharedInstance()
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let synthesizer = AVSpeechSynthesizer()
    private var liveReplay: LiveReplayLease?
    private var replaySynthesizer: AVSpeechSynthesizer?
    private var stretchedPlayer: AVAudioPlayerNode?
    private var replayStretch: AVAudioUnitTimePitch?
    private var activePlayer: AVAudioPlayerNode {
        if let liveReplay, liveReplay.speed != .normal, let stretchedPlayer { return stretchedPlayer }
        return player
    }
    private var preparedSpeech: PreparedSpeech?
    private(set) var lastSpeechUsedPrefetch = false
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
    private var handsFreeSpeaker = false
    private var followsDevices = false
    private var automaticInput = false
    private var inputRetry = HeadsetInputRetry()
    private var routeWatch: Task<Void, Never>?
    private var handoffRequested = false
    private var fieldPolicy = ListeningFieldPolicy.off
    private var requiresFarField: Bool { fieldPolicy == .required }
    private var micNegotiation = AutomaticMicNegotiation(requestingFarField: false)
    private var partnerSpeaker = false
    private var pronunciationRoute: PronunciationRoute?
    private var selectedSide: OutputSide = .both
    private var playbackGeneration = UUID()
    private var routeGeneration = UUID()
    private(set) var snapshot = AudioSnapshot()
    private var ambient = AmbientSpeechLevel()
    private var restoreHaptics = false
    private(set) var rawInputDB: Float?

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

    private func activateCapture(source: CaptureSource, farField: Bool, mixWithOthers: Bool) throws {
        var options: AVAudioSession.CategoryOptions
        switch source {
        case .phone: options = [.allowBluetoothA2DP]
        case .headset: options = [.allowBluetoothHFP]
        case .automatic: options = [.allowBluetoothHFP, .allowBluetoothA2DP]
        }
        if farField {
            guard #available(iOS 26.2, *) else {
                throw PipelineError.message("耳机远场收音需要 iOS 26.2 或更新版本。")
            }
            options.insert(.farFieldInput)
        }
        if mixWithOthers { options.insert(.mixWithOthers) }
        if session.category != .playAndRecord || session.mode != .default || session.categoryOptions != options {
            try session.setCategory(.playAndRecord, mode: .default, options: options)
        }
        if !ownsActiveSession {
            try session.setActive(true)
            ownsActiveSession = true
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
        fieldPolicy = ListeningFieldPolicy(source: source, farField: farField)
        let requestField: Bool
        if #available(iOS 26.2, *) { requestField = fieldPolicy != .off }
        else {
            guard !requiresFarField else {
                throw PipelineError.message("耳机远场收音需要 iOS 26.2 或更新版本。未切换到手机。")
            }
            requestField = false
        }
        micNegotiation = AutomaticMicNegotiation(requestingFarField: requestField)
        do { try activateCapture(source: source, farField: requestField, mixWithOthers: mixWithOthers) }
        catch {
            try Task.checkCancellation()
            try checkSession()
            guard automaticInput, requestField else {
                if requiresFarField {
                    throw PipelineError.message("系统拒绝耳机远场收音，未切换到手机。" + error.localizedDescription)
                }
                throw error
            }
            micNegotiation.useOrdinary(reason: "系统未接受远场请求，已使用耳机普通收音。")
            try activateCapture(source: source, farField: false, mixWithOthers: mixWithOthers)
        }
        if automaticInput, session.preferredInput?.portType == .builtInMic {
            try? session.setPreferredInput(nil)
        }
        let bluetoothHint: RoutePortIdentity? = originalOutput.flatMap { Self.isBluetooth($0) ? Self.identity($0) : nil }
        var negotiation = CaptureRouteNegotiation(selectedHeadphones: source == .headset ? bluetoothHint : nil)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var triedStereo = false
        var preferenceError: String?
        var unavailableHeadsetUID: String?
        var headsetMismatch = false
        repeat {
            try Task.checkCancellation()
            try checkSession()
            let now = ProcessInfo.processInfo.systemUptime
            let route = session.currentRoute
            let active = route.inputs.count == 1 ? route.inputs.first : nil
            let output = route.outputs.count == 1 ? route.outputs.first : nil
            let available = session.availableInputs ?? []
            let field = Self.fieldCapabilities(active)
            var preferred: RoutePortIdentity?
            if automaticInput {
                // Switching categories can temporarily replace A2DP with the
                // receiver before HFP is routed. Don't select an unrelated mic
                // while the user's original Bluetooth output is negotiating.
                let useHint = output.map(Self.isHeadphone) != true ? bluetoothHint : nil
                preferred = Self.preferredHeadset(in: available, output: output, active: active, hint: useHint)
                let bluetooth = useHint != nil || output.map(Self.isBluetooth) == true
                    || available.contains { $0.uid == preferred?.uid && Self.isBluetooth($0) }
                switch micNegotiation.next(candidateUID: preferred?.uid, activeUID: active?.uid,
                                           headphones: output.map(Self.isHeadphone) == true,
                                           bluetooth: bluetooth, supported: field.supported,
                                           enabled: field.enabled, now: now) {
                case .waitForInventory:
                    try await Task.sleep(for: .milliseconds(50))
                    continue
                case .retryOrdinary:
                    // No tap is installed during negotiation. Only the optional
                    // preference changes; the strict route cannot enter here.
                    try activateCapture(source: source, farField: false, mixWithOthers: mixWithOthers)
                    negotiation = CaptureRouteNegotiation(selectedHeadphones: nil)
                    triedStereo = false
                    continue
                case .headset: break
                case .phone:
                    unavailableHeadsetUID = preferred?.uid
                    preferred = nil
                }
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
            if requiresFarField, let matched, privateOutput != nil {
                headsetMismatch = !matched.matchesHeadphones(output.map(Self.identity),
                                                            microphones: inputs.map(Self.identity))
            } else { headsetMismatch = false }
            if let selected, matched?.uid == selected.uid, privateOutput != nil,
               (side != .both || probeStereo), !triedStereo {
                triedStereo = true
                requestStereoIfSupported()
            }
            let subtitlesOnly = followsDevices && privateOutput == nil && resolved == .phone
            let ok = !headsetMismatch && fieldPolicy.accepts(supported: field.supported, enabled: field.enabled) &&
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
            } else if headsetMismatch {
                reason = "无法确认收音和播放使用同一副耳机，请重新选择耳机。未切换到手机。"
            } else if !fieldPolicy.accepts(supported: snapshot.farFieldSupported, enabled: snapshot.farFieldEnabled) {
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
        if selectedSource == .phone, let unavailableHeadsetUID {
            inputRetry.deferUnreachable(unavailableHeadsetUID, routed: snapshot.output.isHeadphones,
                                        now: ProcessInfo.processInfo.systemUptime)
        }
        if snapshot.output.isHeadphones { try configureOutputGraph() }
        updateCaptureSnapshot()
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
        fieldPolicy = .off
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
                    snapshot.microphone = .phone
                    snapshot.hardwareSampleRate = session.sampleRate
                    snapshot.inputChannelCount = session.inputNumberOfChannels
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

    /// Hands-free capture for a phone call companion. This keeps the iPhone
    /// microphone and built-in speaker in one play-and-record session so the
    /// translated reply can be heard without AirPods. It never captures the
    /// native Phone app's remote audio. The caller still receives nearby sound
    /// through the microphone, typically from speakerphone.
    func startPhoneHandsFree(side: OutputSide,
                             beforeStart: @MainActor () throws -> Void = {},
                             onInputStatus: (@MainActor (AudioSnapshot) -> Void)? = nil,
                             onDeviceChange: @escaping @MainActor () -> Void,
                             onLevel: @escaping @MainActor (Float) -> Void,
                             onRouteFailure: @escaping @MainActor (String) -> Void) async throws -> BufferedMicrophoneAudio {
        try Task.checkCancellation()
        try checkSession()
        stop()
        snapshot = AudioSnapshot()
        selectedSource = .phone
        selectedSide = side
        fieldPolicy = .off
        captureRequired = true
        phoneInputOnly = false
        handsFreeSpeaker = true
        followsDevices = true
        automaticInput = false
        observeSession()
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])
        try session.setActive(true)
        ownsActiveSession = true
        try session.overrideOutputAudioPort(.speaker)
        var seenInput: String?
        var stableSince: TimeInterval = 0
        for _ in 0..<40 {
            try Task.checkCancellation()
            try checkSession()
            let now = ProcessInfo.processInfo.systemUptime
            let route = session.currentRoute
            guard route.inputs.count == 1, let input = route.inputs.first,
                  input.portType == .builtInMic,
                  route.outputs.count == 1, let output = route.outputs.first,
                  output.portType == .builtInSpeaker else {
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            if seenInput != input.uid { seenInput = input.uid; stableSince = now }
            if now - stableSince >= 0.15 {
                expectedInputUID = input.uid
                expectedOutputUID = output.uid
                snapshot = inspectRoute()
                snapshot.microphone = .phone
                snapshot.outputName = output.portName
                snapshot.detail = "免提收音，译文从 iPhone 扬声器播放。"
                try configureOutputGraph()
                try validateRoute()
                try beforeStart()
                return try start(side: side, onInputStatus: onInputStatus,
                                 onDeviceChange: onDeviceChange, onLevel: onLevel,
                                 onRouteFailure: onRouteFailure)
            }
        }
        throw PipelineError.message("未能启用免提收音，请打开系统免提并重试。" + routeSummary())
    }

    /// Capture the iPhone microphone while keeping the loudspeaker route for
    /// a user-initiated hands-free call. This does not access Phone.app audio.
    func configureHandsFreeCallMicrophone() async throws {
        try Task.checkCancellation()
        try checkSession()
        stop()
        snapshot = AudioSnapshot()
        selectedSource = .phone
        observeSession()
        selectedSide = .both
        fieldPolicy = .off
        captureRequired = true
        phoneInputOnly = false
        try session.setCategory(.playAndRecord, mode: .voiceChat,
                                options: [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP])
        try session.setActive(true)
        ownsActiveSession = true
        try? session.overrideOutputAudioPort(.speaker)
        var observedMic: String?
        var observedSince: TimeInterval = 0
        for _ in 0..<40 {
            try Task.checkCancellation()
            try checkSession()
            let now = ProcessInfo.processInfo.systemUptime
            let route = session.currentRoute
            if route.inputs.count == 1, let mic = route.inputs.first, mic.portType == .builtInMic {
                if observedMic != mic.uid { observedMic = mic.uid; observedSince = now }
                if now - observedSince >= 0.15 {
                    expectedInputUID = mic.uid
                    expectedOutputUID = route.outputs.first?.uid
                    snapshot.hasBeenChecked = true
                    snapshot.inputName = mic.portName
                    snapshot.microphone = .phone
                    snapshot.hardwareSampleRate = session.sampleRate
                    snapshot.inputChannelCount = session.inputNumberOfChannels
                    snapshot.outputName = route.outputs.first?.portName ?? "iPhone 扬声器"
                    snapshot.detail = "通话免提收音已开启。请保持通话使用免提，VoxTranslate 只处理附近麦克风声音。"
                    return
                }
            } else { observedMic = nil }
            if now >= observedSince + 1, let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(mic)
                observedSince = now
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw PipelineError.message("未能启用通话免提收音，请先在系统通话中打开免提。" + routeSummary())
    }

    /// Private listening and conversation replies have separate routing policies.
    /// For standalone pronunciation, respect the system's active media output.
    func configurePronunciation(requestedHeadphones: Bool,
                                onRouteFailure: @escaping @MainActor (String) -> Void) async throws {
        try Task.checkCancellation()
        stop()
        observeSession()
        try session.setCategory(.playback, mode: .spokenAudio, options: [])
        try session.setActive(true)
        ownsActiveSession = true
        // Bluetooth may briefly report the speaker while leaving HFP. Do not
        // schedule audio on it if a private output was present at tap time.
        if requestedHeadphones {
            for _ in 0..<10 {
                if Self.headphonesSelected { break }
                try await Task.sleep(for: .milliseconds(75))
                try checkSession()
            }
        }
        try Task.checkCancellation()
        let outputs = session.currentRoute.outputs
        guard outputs.count == 1, let port = outputs.first,
              let route = PronunciationRoute(requestedHeadphones: requestedHeadphones,
                                             outputID: port.uid, headphones: Self.isHeadphone(port),
                                             phoneSpeaker: port.portType == .builtInSpeaker) else {
            throw PipelineError.message("音频输出已变化。请在控制中心选择耳机或 iPhone 后再朗读。")
        }
        pronunciationRoute = route
        expectedOutputUID = port.uid
        selectedSide = .both
        snapshot = inspectRoute()
        try configureOutputGraph()
        try validateRoute()
        engine.prepare()
        try engine.start()
        try validateRoute()
        observeRoute(onFailure: onRouteFailure)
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

    func start(side: OutputSide, onInputStatus: (@MainActor (AudioSnapshot) -> Void)? = nil,
               onDeviceChange: (@MainActor () -> Void)? = nil,
               onLevel: @escaping @MainActor (Float) -> Void,
               onRouteFailure: @escaping @MainActor (String) -> Void)
        throws -> BufferedMicrophoneAudio {
        try Task.checkCancellation()
        try checkSession()
        if !phoneInputOnly && !handsFreeSpeaker && playbackFormat != nil {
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
        if UserDefaults.standard.bool(forKey: "assist.haptic"), !session.allowHapticsAndSystemSoundsDuringRecording {
            do {
                try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                restoreHaptics = true
            } catch { /* Haptics are optional and must not interrupt capture. */ }
        }
        rawInputDB = nil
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
                let decibels = meter.lastDecibels
                Task { @MainActor in
                    guard let self, self.routeGeneration == token else { return }
                    self.rawInputDB = decibels
                    self.ambient.observe(decibels)
                    onLevel(level)
                }
            }
        }
        tapInstalled = true
        engine.prepare()
        try engine.start()
        try validateRoute()
        if !phoneInputOnly { updateCaptureSnapshot() }
        observeRoute(onInputStatus: onInputStatus, onDeviceChange: onDeviceChange, onFailure: onRouteFailure)
        return capture
    }

    /// A model load can finish before the pending hardware-change callback.
    /// Validate the live route again before publishing the new conversation.
    func validateOpeningCapture(_ fifo: BufferedMicrophoneAudio) throws {
        try Task.checkCancellation()
        try validateRoute()
        guard capturedAudio === fifo, tapInstalled, engine.isRunning, hardwareFormatsMatch else {
            throw PipelineError.message("收音设备在模型加载期间发生变化，请重新开始。")
        }
    }

    /// A route may move between negotiation and engine.start(), before observers
    /// are installed. Retry this narrow race without starting a new listening session.
    func startListening(source: CaptureSource, side: OutputSide, mixWithOthers: Bool = false, farField: Bool = true,
                        beforeStart: @MainActor () throws -> Void = {},
                        onInputStatus: (@MainActor (AudioSnapshot) -> Void)? = nil,
                        onDeviceChange: @escaping @MainActor () -> Void,
                        onLevel: @escaping @MainActor (Float) -> Void,
                        onFailure: @escaping @MainActor (String) -> Void) async throws -> BufferedMicrophoneAudio {
        for attempt in 1...3 {
            let initial = session.currentRoute
            do {
                _ = try await configure(source: source, side: side, farField: farField, allowPhoneOnly: true,
                                        mixWithOthers: mixWithOthers)
                try Task.checkCancellation()
                try beforeStart()
                return try start(side: side, onInputStatus: onInputStatus, onDeviceChange: onDeviceChange,
                                 onLevel: onLevel, onRouteFailure: onFailure)
            } catch {
                try Task.checkCancellation()
                if error is ControlReadinessError || error is CancellationError { throw error }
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

    /// Take only the output, after verifying the exact route already running.
    /// No category, preferred rate, input tap or engine connection changes.
    func beginLiveReplay(side: OutputSide, speed: ReplaySpeed) throws -> UUID {
        try Task.checkCancellation()
        guard liveReplay == nil, let output = expectedOutputUID else {
            throw PipelineError.message("当前没有空闲的耳机播放通道。")
        }
        let lease = LiveReplayLease(route: routeGeneration, outputUID: output, side: side, speed: speed)
        try validateLiveReplay(lease, id: lease.id)
        // A failed preflight leaves the current live utterance intact.
        stopAllPlayback()
        if speed != .normal {
            replayStretch?.reset()
            replayStretch?.rate = speed.multiplier
        }
        liveReplay = lease
        return lease.id
    }

    func endLiveReplay(_ id: UUID) {
        guard liveReplay?.id == id else { return }
        stopAllPlayback()
    }

    private func validateLiveReplay(_ lease: LiveReplayLease, id: UUID?) throws {
        try validateRoute()
        guard ownsActiveSession, !handoffRequested, !phoneInputOnly, !partnerSpeaker,
              (captureRequired && tapInstalled && capturedAudio != nil) || mixingSourcePlayback,
              engine.isRunning, playbackFormat != nil, hardwareFormatsMatch,
              player.engine === engine, expectedOutputUID == lease.outputUID,
              lease.accepts(id, route: routeGeneration, outputUID: session.currentRoute.outputs.first?.uid,
                            selected: selectedSide, output: inspectRoute().output) else {
            throw PipelineError.message("当前耳机或耳侧尚未就绪，无法边听译边补听。")
        }
        if lease.speed != .normal, stretchedPlayer?.engine !== engine || replayStretch?.engine !== engine {
            throw PipelineError.message("当前输出不支持变速补听。")
        }
    }

    private func validatePlayback(_ id: UUID?) throws {
        guard liveReplay?.id == id else { throw CancellationError() }
        if let liveReplay { try validateLiveReplay(liveReplay, id: id) }
        else { try validateRoute() }
    }

    private func beginPacketStream(_ id: UUID?) throws -> AVAudioPlayerNode {
        try Task.checkCancellation()
        try validatePlayback(id)
        // Alternating replay is strictly serial, even with a valid lease.
        guard playbackCompletionContinuation == nil else { throw CancellationError() }
        return activePlayer
    }

    private func speechKey(id: UUID, text: String, language: AppLanguage, voice: AVSpeechSynthesisVoice,
                           rate: Float, format: AVAudioFormat) -> PreparedSpeech.Key? {
        guard liveReplay == nil, captureRequired || mixingSourcePlayback, !partnerSpeaker, !phoneInputOnly, engine.isRunning,
              hardwareFormatsMatch,
              snapshot.output.permits(selectedSide), let output = expectedOutputUID else { return nil }
        return PreparedSpeech.Key(id: id, text: text, language: language, voiceID: voice.identifier, rate: rate,
                                  route: routeGeneration, output: output, side: selectedSide, format: format)
    }

    func prepareSpeech(id: UUID, text: String, language: AppLanguage, rate: Float) {
        guard !Task.isCancelled, let format = playbackFormat,
              let voice = AVSpeechSynthesisVoice(language: language.speechLocale),
              let key = speechKey(id: id, text: text, language: language, voice: voice, rate: rate, format: format)
        else { cancelPreparedSpeech(); return }
        do { try validateRoute() } catch { cancelPreparedSpeech(); return }
        guard preparedSpeech?.key != key else { return }
        cancelPreparedSpeech()
        guard let prepared = PreparedSpeech(key: key) else { return }
        preparedSpeech = prepared
        prepared.start(voice: voice)
    }

    func cancelPreparedSpeech() {
        preparedSpeech?.cancel()
        preparedSpeech = nil
    }

    func speak(_ text: String, language: AppLanguage, rate: Float, preparedID: UUID? = nil, liveReplayID: UUID? = nil,
               onFirstBufferScheduled: (@MainActor () -> Void)? = nil) async throws {
        let output = try beginPacketStream(liveReplayID)
        let adaptive = liveReplayID == nil && tapInstalled && !partnerSpeaker &&
            UserDefaults.standard.bool(forKey: "assist.volume") && Self.headphonesSelected
        output.volume = adaptive ? ambient.gain : 1
        lastSpeechUsedPrefetch = false
        var candidate = preparedSpeech
        preparedSpeech = nil
        defer { candidate?.cancel() }
        guard let playbackFormat else { throw PipelineError.message("音频尚未启动。") }
        guard let voice = AVSpeechSynthesisVoice(language: language.speechLocale) else {
            throw PipelineError.message("没有所选语言的系统语音，请在系统设置中安装对应声音。")
        }
        guard text.count <= 1800 else { throw PipelineError.oversizedSegment }
        let token = UUID()
        playbackGeneration = token
        let packets: SpeechPCMProducer.Stream
        let completions = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingOldest(4))
        playbackCompletionContinuation = completions.continuation
        var completionIterator = completions.stream.makeAsyncIterator()
        if let preparedID,
           let key = speechKey(id: preparedID, text: text, language: language, voice: voice, rate: rate, format: playbackFormat),
           let ready = candidate?.take(matching: key) {
            packets = ready
            lastSpeechUsedPrefetch = true
        } else {
            candidate?.cancel()
            // Normal synthesis retains its own lead bound and tiny-chunk handling.
            // Keep 80 ms live packets for fast route cancellation. A longer
            // manual chunk can use the same 32 MiB ceiling as paused replay.
            let capacity: Int
            if liveReplayID != nil {
                capacity = SpeechPCMProducer.replayPacketCapacity(playbackFormat)
            } else { capacity = 512 }
            let pair = SpeechPCMProducer.Stream.makeStream(bufferingPolicy: .bufferingOldest(capacity))
            packets = pair.stream
            synthesisContinuation = pair.continuation
            let producer = SpeechPCMProducer(format: playbackFormat, side: selectedSide,
                                             live: captureRequired || mixingSourcePlayback,
                                             continuation: pair.continuation)
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = voice
            utterance.rate = min(max(rate, 0.35), 0.65)
            if liveReplayID != nil {
                // Do not enqueue behind a live synthesizer still cancelling.
                let voiceEngine = replaySynthesizer ?? AVSpeechSynthesizer()
                voiceEngine.usesApplicationAudioSession = true
                replaySynthesizer = voiceEngine
                voiceEngine.write(utterance, toBufferCallback: producer.receive)
            } else {
                synthesizer.write(utterance, toBufferCallback: producer.receive)
            }
        }
        // Release a missed buffer before the first callback can warm the next
        // sentence. An accepted stream now owns only the packets being played.
        candidate = nil
        var inFlight = 0
        var started = false
        var scheduledFinalBuffer = false
        do {
            for try await packet in packets {
                try Task.checkCancellation()
                guard playbackGeneration == token else { throw CancellationError() }
                try validatePlayback(liveReplayID)
                guard engine.isRunning else { throw PipelineError.message("当前音频引擎已停止。") }
                output.scheduleBuffer(packet.buffer, completionCallbackType: packet.completionType) { _ in
                    completions.continuation.yield(())
                }
                if packet.isFinal { scheduledFinalBuffer = true }
                hasScheduledSpeech = true
                if !output.isPlaying { output.play() }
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
            if liveReplayID != nil { try validatePlayback(liveReplayID) }
            guard scheduledFinalBuffer else { throw PipelineError.message("语音播放未完成。") }
        } catch {
            if playbackGeneration == token { stopAllPlayback() }
            throw error
        }
        if playbackGeneration == token {
            hasScheduledSpeech = false
            synthesisContinuation = nil
            playbackCompletionContinuation?.finish()
            playbackCompletionContinuation = nil
        }
    }

    /// Only paused playback or an explicit live microphone replay may use the
    /// original. A screen-audio or Control Center session never owns raw clips.
    func playOriginal(_ samples: [Int16], liveReplayID: UUID? = nil) async throws {
        let output = try beginPacketStream(liveReplayID)
        output.volume = 1
        guard !samples.isEmpty, !mixingSourcePlayback, !partnerSpeaker,
              !captureRequired || (liveReplayID != nil && !session.categoryOptions.contains(.mixWithOthers)),
              let playbackFormat, engine.isRunning, let inputFormat = AVAudioFormat(
                standardFormatWithSampleRate: Double(OriginalSpeechArchive.sampleRate), channels: 1) else {
            throw PipelineError.message("当前没有可用的耳机原声回听通道。")
        }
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
            try validatePlayback(liveReplayID)
            try PCMUtilities.isolate(buffer, side: selectedSide)
            output.scheduleBuffer(buffer, completionCallbackType: final ? .dataPlayedBack : .dataConsumed) { _ in
                completions.continuation.yield(())
            }
            hasScheduledSpeech = true
            if !output.isPlaying { output.play() }
            scheduled += 1
            if scheduled >= 4 {
                guard try await iterator.next() != nil else { throw CancellationError() }
                scheduled -= 1
            }
        }
        do {
            var last: AVAudioPCMBuffer?
            let blockSize = liveReplayID == nil ? OriginalSpeechArchive.sampleRate / 5
                : OriginalSpeechArchive.sampleRate * 80 / 1_000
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
            try validatePlayback(liveReplayID)
            hasScheduledSpeech = false
            playbackCompletionContinuation?.finish()
            playbackCompletionContinuation = nil
        } catch {
            if playbackGeneration == token { stopAllPlayback() }
            throw error
        }
    }

    func stopSpeech() {
        // A delayed cancellation from the automatic speaker cannot silence a
        // newer manual replay. Route loss always calls stopAllPlayback instead.
        guard liveReplay == nil else { return }
        stopAllPlayback()
    }

    private func stopAllPlayback() {
        let wasStretched = liveReplay.map { $0.speed != .normal } ?? false
        liveReplay = nil
        cancelPreparedSpeech()
        lastSpeechUsedPrefetch = false
        hasScheduledSpeech = false
        playbackGeneration = UUID()
        synthesisContinuation?.finish(throwing: CancellationError())
        synthesisContinuation = nil
        synthesizer.stopSpeaking(at: .immediate)
        replaySynthesizer?.stopSpeaking(at: .immediate)
        replaySynthesizer = nil
        playbackCompletionContinuation?.finish(throwing: CancellationError())
        playbackCompletionContinuation = nil
        if player.engine != nil { player.stop() }
        if let stretchedPlayer, stretchedPlayer.engine != nil { stretchedPlayer.stop() }
        if wasStretched { replayStretch?.reset() }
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
        ambient = AmbientSpeechLevel()
        if restoreHaptics {
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(false)
            restoreHaptics = false
        }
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
        stopAllPlayback()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        capturedAudio?.discard()
        capturedAudio = nil
        playbackFormat = nil
        stretchedPlayer = nil
        replayStretch = nil
        expectedHardwareOutput = nil
        expectedInputUID = nil
        expectedOutputUID = nil
        pronunciationRoute = nil
        captureRequired = false
        mixingSourcePlayback = false
        phoneInputOnly = false
        handsFreeSpeaker = false
        followsDevices = false
        automaticInput = false
        fieldPolicy = .off
        micNegotiation = AutomaticMicNegotiation(requestingFarField: false)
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
            if captureRequired || mixingSourcePlayback {
                // Build before engine.start(). The normal live path stays
                // direct; only non-1x manual playback uses the second input.
                let alternate = AVAudioPlayerNode()
                let stretch = AVAudioUnitTimePitch()
                engine.attach(alternate)
                engine.attach(stretch)
                engine.connect(alternate, to: stretch, format: format)
                engine.connect(stretch, to: engine.mainMixerNode, format: format)
                stretchedPlayer = alternate
                replayStretch = stretch
            }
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
        if captureRequired, let input {
            if input.portType == .builtInMic { result.microphone = .phone }
            else if Self.accepts(input, source: .headset) { result.microphone = .headset }
            result.hardwareSampleRate = session.sampleRate
            result.inputChannelCount = session.inputNumberOfChannels
            let capabilities = Self.fieldCapabilities(input)
            result.farFieldSupported = capabilities.supported
            result.farFieldEnabled = capabilities.enabled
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
                                         active: AVAudioSessionPortDescription?, hint: RoutePortIdentity? = nil) -> RoutePortIdentity? {
        if output?.portType == .headphones {
            if let active, active.portType == .headsetMic { return identity(active) }
            let wired = available.filter { $0.portType == .headsetMic }
            return wired.count == 1 ? identity(wired[0]) : nil
        }
        let routedHeadset = output.flatMap { isHeadphone($0) ? identity($0) : nil } ?? hint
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

    private func requestAvailableHeadset(report: (@MainActor (AudioSnapshot) -> Void)?) {
        guard automaticInput, selectedSource == .phone else { return }
        let inputs = session.availableInputs ?? []
        let route = session.currentRoute
        let candidate = Self.preferredHeadset(in: inputs, output: route.outputs.first, active: route.inputs.first)
        guard inputRetry.shouldRequest(candidate?.uid, routed: Self.headphonesSelected, now: ProcessInfo.processInfo.systemUptime),
              let candidate, let port = inputs.first(where: { $0.uid == candidate.uid }) else { return }
        do { try session.setPreferredInput(port) }
        catch {
            updateCaptureSnapshot(reason: "系统未接受耳机麦克风切换，正在使用 iPhone 麦克风。", report: report)
        }
    }

    private func requestHandoff(_ action: @MainActor () -> Void) {
        guard !handoffRequested else { return }
        handoffRequested = true
        stopAllPlayback()
        action()
    }

    private static func fieldCapabilities(_ port: AVAudioSessionPortDescription?) -> (supported: Bool, enabled: Bool) {
        if #available(iOS 26.2, *), let field = port?.bluetoothMicrophoneExtension?.farFieldCapture {
            return (field.isSupported, field.isEnabled)
        }
        return (false, false)
    }

    /// Only report the route we validated. The port UID may stay unchanged
    /// when the system starts or stops processing distant speech.
    private func updateCaptureSnapshot(reason: String? = nil, report: (@MainActor (AudioSnapshot) -> Void)? = nil) {
        guard captureRequired, !phoneInputOnly else { return }
        let route = session.currentRoute
        guard let input = route.inputs.first, input.uid == expectedInputUID,
              let output = route.outputs.first, output.uid == expectedOutputUID else { return }
        let capabilities = Self.fieldCapabilities(input)
        let old = snapshot
        snapshot.inputName = input.portName
        snapshot.outputName = output.portName
        snapshot.microphone = selectedSource
        snapshot.hardwareSampleRate = session.sampleRate
        snapshot.inputChannelCount = session.inputNumberOfChannels
        snapshot.farFieldSupported = capabilities.supported
        snapshot.farFieldEnabled = capabilities.enabled
        let fallback = micNegotiation.reason(for: selectedSource, policy: fieldPolicy,
                                             supported: capabilities.supported, enabled: capabilities.enabled)
        snapshot.fallbackReason = reason ?? (selectedSource == .phone ? old.fallbackReason ?? fallback : fallback)
        let mode = snapshot.inputModeLabel
        let outputDetail = snapshot.output.isHeadphones ? "\(output.portName) 播放" : "仅显示字幕"
        snapshot.detail = "\(mode) · \(outputDetail)"
        if let fallbackReason = snapshot.fallbackReason { snapshot.detail += "。\(fallbackReason)" }
        if old.detail != snapshot.detail || old.farFieldSupported != snapshot.farFieldSupported ||
            old.farFieldEnabled != snapshot.farFieldEnabled || old.inputName != snapshot.inputName ||
            old.hardwareSampleRate != snapshot.hardwareSampleRate || old.inputChannelCount != snapshot.inputChannelCount {
            report?(snapshot)
        }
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
        if let pronunciationRoute {
            guard !captureRequired, session.category == .playback, route.outputs.count == 1,
                  let port = route.outputs.first,
                  pronunciationRoute.accepts(outputID: port.uid, headphones: Self.isHeadphone(port),
                                              phoneSpeaker: port.portType == .builtInSpeaker) else {
                throw PipelineError.message("朗读设备已切换，已停止播放。")
            }
            return
        }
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
        if handsFreeSpeaker {
            guard captureRequired, session.category == .playAndRecord, route.inputs.count == 1,
                  let input = route.inputs.first, input.portType == .builtInMic, input.uid == expectedInputUID,
                  route.outputs.count == 1, let output = route.outputs.first,
                  output.portType == .builtInSpeaker, output.uid == expectedOutputUID else {
                throw PipelineError.message("通话免提音频路由已变化，请重新打开系统免提。")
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
        if captureRequired && requiresFarField {
            let field = Self.fieldCapabilities(route.inputs.first)
            guard fieldPolicy.accepts(supported: field.supported, enabled: field.enabled) else {
                throw PipelineError.message("系统已停用耳机远场收音，未切换到手机。" + routeSummary())
            }
        }
    }

    private func observeRoute(onInputStatus: (@MainActor (AudioSnapshot) -> Void)? = nil,
                              onDeviceChange: (@MainActor () -> Void)? = nil,
                              onFailure: @escaping @MainActor (String) -> Void) {
        sessionFailureHandler = onFailure
        let token = routeGeneration
        let center = NotificationCenter.default
        var names: [Notification.Name] = [AVAudioSession.routeChangeNotification,
                                         .AVAudioEngineConfigurationChange,
                                         UIAccessibility.monoAudioStatusDidChangeNotification]
        if followsDevices { names.append(AVAudioSession.availableInputsChangeNotification) }
        if followsDevices || requiresFarField {
            // Re-read the active route, including just after observer installation.
            // Some Bluetooth notifications precede the HFP/A2DP inventory update.
            routeWatch = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do {
                        guard let self, self.routeGeneration == token, self.sessionFailure == nil else { return }
                        if let onDeviceChange, self.needsDeviceSwitch {
                            self.requestHandoff(onDeviceChange)
                            return
                        }
                        if self.requiresFarField {
                            // Strict mode must never keep recording through a
                            // fallback, even without a route-change notification.
                            do {
                                try self.validateRoute()
                                guard self.engine.isRunning, self.hardwareFormatsMatch else {
                                    throw PipelineError.message("耳机远场收音已中断或音频格式改变，未切换到手机。")
                                }
                            }
                            catch {
                                self.snapshot = self.inspectRoute()
                                self.snapshot.detail = error.localizedDescription
                                self.stopAllPlayback()
                                onFailure(error.localizedDescription + " 已暂停，请手动恢复。")
                                return
                            }
                        }
                        if self.session.category == .playAndRecord {
                            self.updateCaptureSnapshot(report: onInputStatus)
                            self.requestAvailableHeadset(report: onInputStatus)
                        }
                    }
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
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
                    let playerStopped = signal == .engineChanged && self.hasScheduledSpeech && !self.activePlayer.isPlaying
                    if playerStopped, self.followsDevices, invalid == nil, let onDeviceChange {
                        self.requestHandoff(onDeviceChange)
                        return
                    }
                    if signal == .routeChanged, formatsOK {
                        self.updateCaptureSnapshot(report: onInputStatus)
                        if self.followsDevices { self.requestAvailableHeadset(report: onInputStatus) }
                    }
                    let reason = signal.pauseReason(routeFailure: invalid, engineRunning: running, formatMatches: formatsOK)
                        ?? (playerStopped ? "系统重新配置音频引擎时中止了当前播报。" : nil)
                    if let reason {
                        self.snapshot = self.inspectRoute()
                        self.snapshot.detail = reason
                        self.stopAllPlayback()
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
                    self.stopAllPlayback()
                    self.sessionFailureHandler?(reason + " 已暂停，请手动恢复。")
                }
            })
        }
    }
}

/// Used by one serial audio tap; throttles UI metering to roughly 10 Hz.
final class InputLevelMeter: @unchecked Sendable {
    private var window = InputMeterWindow()
    var lastDecibels: Float? { window.lastDecibels }

    func measure(_ buffer: AVAudioPCMBuffer) -> Float? {
        let frames = Int(buffer.frameLength)
        let count = Int(buffer.format.channelCount)
        guard frames > 0, count > 0 else { return nil }
        let interleaved = buffer.format.isInterleaved
        let planes = interleaved ? 1 : count
        let width = interleaved ? frames * count : frames
        func energy<T>(_ channels: UnsafePointer<UnsafeMutablePointer<T>>, _ normalized: (T) -> Double) -> Double {
            var sum = 0.0
            for plane in 0..<planes {
                let samples = channels[plane]
                for index in 0..<width {
                    let value = normalized(samples[index])
                    sum += value * value
                }
            }
            return sum
        }
        let sum: Double
        if let channels = buffer.floatChannelData { sum = energy(channels) { Double($0) } }
        else if let channels = buffer.int16ChannelData { sum = energy(channels) { Double($0) / 32_768 } }
        else if let channels = buffer.int32ChannelData { sum = energy(channels) { Double($0) / 2_147_483_648 } }
        else { return nil }
        return window.append(squareSum: sum, frameCount: frames, channelCount: count, sampleRate: buffer.format.sampleRate)
    }
}

