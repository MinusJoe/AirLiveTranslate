import AVFAudio
import Combine
import SwiftUI
import Translation

enum SessionState: String {
    case idle = "尚未开始"
    case preparing = "准备语言资源"
    case checking = "检查音频设备"
    case starting = "正在启动"
    case buffering = "已收音 · 识别预热中"
    case listening = "正在听译"
    case paused = "已暂停"
    case failed = "需要处理"
}

@MainActor
final class TranslationViewModel: ObservableObject {
    static let shared: TranslationViewModel = {
        ControlRecordingActivity.endOrphansAtProcessLaunch()
        return TranslationViewModel()
    }()
    private let controlActivity = ControlRecordingActivity()
    private var controlRequest: UUID?
    private var activeControlReceipt: UUID?
    @Published private(set) var controlReceipts: [ControlTapReceipt] {
        didSet {
            if let data = try? JSONEncoder().encode(controlReceipts) {
                defaults.set(data, forKey: ControlTapReceipt.historyKey)
            }
        }
    }
    var lastControlTap: ControlTapReceipt? { controlReceipts.first }
    let modelPreferences: MeetingModelPreferences
    private let defaults: UserDefaults
    let modelLibrary = ModelLibrary()
    @Published private(set) var languagePair: LiveLanguagePair
    @Published private(set) var automaticSource: Bool
    @Published private(set) var interpretationMode: InterpretationMode
    var direction: LiveDirection { automaticSource ? .automatic(target) : .fixed(languagePair) }
    var sourceLabel: String { automaticSource ? "自动识别" : source.name }
    var source: AppLanguage { languagePair.source }
    var target: AppLanguage { languagePair.target }
    @Published var sourceVariant: SpeechVariant {
        didSet {
            guard oldValue != sourceVariant else { return }
            defaults.set(sourceVariant.rawValue, forKey: "live.region." + sourceVariant.language.rawValue)
            invalidatePreparation()
        }
    }
    @Published private(set) var availableVariants: [SpeechVariant] = []
    @Published private(set) var actualLocaleIdentifier = "尚未启动"
    @Published var lowLatencyEnabled: Bool { didSet { defaults.set(lowLatencyEnabled, forKey: "live.lowLatency") } }
    @Published var adaptiveRateEnabled: Bool { didSet { defaults.set(adaptiveRateEnabled, forKey: "live.adaptiveRate") } }
    @Published var playbackStrategy: SimultaneousPlayback {
        didSet { defaults.set(playbackStrategy.rawValue, forKey: "live.simultaneousPlayback") }
    }
    @Published var replaySpeed: ReplaySpeed {
        didSet { defaults.set(replaySpeed.rawValue, forKey: "live.replaySpeed") }
    }
    // Permission to retain original speech is deliberately not persisted.
    @Published private(set) var originalReplayEnabled = false
    @Published var pendingListeningReplay: ListeningReplayRequest?
    @Published var liveInput: LiveAudioInput {
        didSet {
            if oldValue != liveInput {
                defaults.set(liveInput.rawValue, forKey: "live.input")
                snapshot = AudioSnapshot()
            }
        }
    }
    @Published var captureSource: CaptureSource {
        didSet {
            if oldValue != captureSource { stopReplay(reason: "收音设置已变化，已停止重播。") }
            snapshot = AudioSnapshot()
        }
    }
    @Published var outputSide: OutputSide {
        didSet {
            if oldValue != outputSide {
                defaults.set(outputSide.rawValue, forKey: "live.outputSide")
                stopReplay(reason: "播放耳侧已变化，已停止重播。")
            }
        }
    }
    @Published var speakingRate: Double { didSet { defaults.set(speakingRate, forKey: "live.speakingRate") } }
    @Published var awarenessConfirmed = false
    @Published private(set) var dialogueOwnsAudio = false
    lazy var dialogue = DialogueCoordinator(listener: self, defaults: defaults)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        _controlReceipts = Published(initialValue: ControlTapReceipt.restore(from: defaults))
        modelPreferences = MeetingModelPreferences(defaults: defaults)
        let pair = LiveLanguagePair.restore(defaults.stringArray(forKey: "live.languagePair"))
        languagePair = pair
        automaticSource = defaults.bool(forKey: "live.automaticSource")
        interpretationMode = defaults.string(forKey: "live.interpretationMode").flatMap(InterpretationMode.init(rawValue:)) ?? .live
        sourceVariant = Self.preferredVariant(for: pair.source, in: defaults)
        captureSource = CaptureSource(rawValue: defaults.string(forKey: "live.microphone") ?? "") ?? .automatic
        liveInput = LiveAudioInput.supportsAppPlayback && defaults.string(forKey: "live.input") == LiveAudioInput.appPlayback.rawValue ? .appPlayback : .microphone
        outputSide = OutputSide(rawValue: defaults.string(forKey: "live.outputSide") ?? "") ?? .both
        lowLatencyEnabled = defaults.object(forKey: "live.lowLatency") as? Bool ?? true
        adaptiveRateEnabled = defaults.object(forKey: "live.adaptiveRate") as? Bool ?? true
        playbackStrategy = defaults.string(forKey: "live.simultaneousPlayback").flatMap(SimultaneousPlayback.init(rawValue:)) ?? .catchUp
        replaySpeed = defaults.string(forKey: "live.replaySpeed").flatMap(ReplaySpeed.init(rawValue:)) ?? .normal
        let rate = defaults.object(forKey: "live.speakingRate") as? Double ?? 0.5
        speakingRate = (0.35...0.6).contains(rate) ? rate : 0.5
    }

    private static func preferredVariant(for language: AppLanguage, in defaults: UserDefaults) -> SpeechVariant {
        guard let id = defaults.string(forKey: "live.region." + language.rawValue),
              let variant = SpeechVariant(rawValue: id), variant.language == language else { return .defaultVariant(for: language) }
        return variant
    }

    func selectLanguagePair(_ pair: LiveLanguagePair) {
        selectDirection(.fixed(pair))
    }

    func selectInterpretationMode(_ mode: InterpretationMode) {
        guard canConfigure, interpretationMode != mode else { return }
        interpretationMode = mode
        defaults.set(mode.rawValue, forKey: "live.interpretationMode")
    }

    func selectDirection(_ choice: LiveDirection) {
        guard canConfigure, choice != direction else { return }
        let pair: LiveLanguagePair
        switch choice {
        case .fixed(let fixed):
            guard fixed.source != fixed.target else { return }
            pair = fixed
            automaticSource = false
        case .automatic(let to):
            let fallback = source != to ? source : (to == .english ? AppLanguage.chinese : .english)
            pair = LiveLanguagePair(source: fallback, target: to)
            automaticSource = true
        }
        let sourceChanged = source != pair.source
        languagePair = pair
        defaults.set(automaticSource, forKey: "live.automaticSource")
        defaults.set([pair.source.rawValue, pair.target.rawValue], forKey: "live.languagePair")
        if sourceChanged {
            availableVariants = []
            sourceVariant = Self.preferredVariant(for: pair.source, in: defaults)
            Task { await refreshVariants() }
        } else { invalidatePreparation() }
    }

    func reserveDialogueAudio() -> Bool {
        guard !isRunning, !isBusy, !isReplaying else { return false }
        dialogueOwnsAudio = true
        return true
    }

    func releaseDialogueAudio() { dialogueOwnsAudio = false }
    @Published private(set) var state: SessionState = .idle
    @Published private(set) var message = "开始听译时会检查语言资源和音频设备。"
    @Published private(set) var snapshot = AudioSnapshot()
    @Published private(set) var captions: [Caption] = [] {
        didSet { cachedParagraphs = nil }
    }
    private var cachedParagraphs: [ReadingParagraph<Caption>]?
    var readingParagraphs: [ReadingParagraph<Caption>] {
        if let cachedParagraphs { return cachedParagraphs }
        let paragraphs = ReadingParagraph.group(captions, line: ReadingLine.init(caption:))
        cachedParagraphs = paragraphs
        return paragraphs
    }
    private(set) var latestSessionCaptionID: UUID?
    @Published private(set) var draft = ""
    @Published private(set) var draftTranslation = ""
    private var previewPool: TextTranslationPool?
    private lazy var previewTranslator = LocalPreviewTranslator(translate: { [weak self] input in
        guard let self, self.activeLiveConnection == nil, self.automaticSource,
              self.interpretationMode == .simultaneous, self.activeTranslationID == nil,
              self.queue.items.isEmpty else { throw CancellationError() }
        if self.previewPool == nil { self.previewPool = try TextTranslationPool(connection: nil, use: .live, contextual: false) }
        guard let pool = self.previewPool else { throw CancellationError() }
        return try await pool.translate(input.original, from: input.source, to: input.target)
    }, cancelSession: { [weak self] in
        self?.previewPool?.cancel()
        self?.previewPool = nil
    }, display: { [weak self] text in
        guard let self else { return }
        self.draftTranslation = text
        if !text.isEmpty { self.latestMetrics.localDraftsShown += 1 }
    })
    @Published private(set) var pendingCount = 0
    @Published private(set) var pendingSpeechCount = 0
    @Published private(set) var skippedAudioCount = 0
    @Published private(set) var latestMetrics = ProcessingMetrics()
    @Published private(set) var phase = ""
    @Published private(set) var inputLevel: Float = 0
    private var lastPlaybackSound: Date?
    @Published private(set) var microphonePermission = "未请求"
    @Published private(set) var preparationResources: [ModelResource] = []
    @Published private(set) var preparedKey: String?
    @Published var translationConfiguration: TranslationSession.Configuration?
    @Published private(set) var replayingCaptionID: UUID?
    @Published private(set) var isReplaying = false
    @Published private(set) var replayMessage = ""

    private let audio = AudioController()
    private var activeLiveConnection: MeetingConnection?
    private var captureGeneration = UUID()
    private let speech = SpeechRecognizer()
    private var playbackSharing: PlaybackSharingSession?
    private var epoch = SessionEpoch()
    private var preparationEpoch: UInt64?
    private var committer = StreamingCommitter()
    private var automaticInterpreter = AutomaticInterpretationStream()
    private var queue = SegmentQueue(capacity: 8, characterLimit: 2400)
    private var speechQueue = SpeechPlaybackQueue()
    private let originals = OriginalSpeechArchive()
    private let briefing = LivePlaybackBriefing()
    private var speechAgeLimit: Double {
        interpretationMode == .simultaneous ? playbackStrategy.ageLimit : 15
    }
    private var invalidatedIDs: Set<UUID> = []
    private var subtitleOnlyIDs: Set<UUID> = []
    private var scheduledAudioIDs: Set<UUID> = []
    private var activeTranslationID: UUID?
    private var activeSpeechID: UUID?
    private var speechEpoch = SessionEpoch()
    private var playbackCutoffUptime: TimeInterval = 0
    private var translationPool: TextTranslationPool?
    private var multilingual: MultilingualSpeech?
    private var preparingPair: LiveLanguagePair?
    private var launchTask: Task<Void, Never>?
    private var pipelineTask: Task<Void, Never>?
    private var speechTask: Task<Void, Never>?
    private var cleanupTask: Task<Void, Never>?
    private var replayTask: Task<Void, Never>?
    private var replayProgress = ReplayProgress()
    private var replayPlanIDs: [UUID] = []
    private var audioOrigin = Date()
    private var audioOriginUptime: TimeInterval = 0
    private var minutes = MeetingMinutes()
    private var finishedMinutes: MeetingMinutes?
    var readableMinutes: MeetingMinutes { minutes.lines.isEmpty ? (finishedMinutes ?? minutes) : minutes }
    var hasEarlierReading: Bool {
        guard let first = minutes.lines.first else { return false }
        return !captions.contains { $0.id == first.id } || minutes.lines.count > captions.count
    }

    var languageKey: String { "\(automaticSource ? "auto" : sourceVariant.rawValue)>\(target.rawValue):\(modelPreferences.provider(for: .live).rawValue)" }
    var resourcesReady: Bool { preparedKey == languageKey }
    var isRunning: Bool { state == .listening }
    var inputActive: Bool { state == .buffering || isRunning }
    func waitingForPlaybackSound(at date: Date) -> Bool {
        guard liveInput == .appPlayback, inputActive, let lastPlaybackSound else { return false }
        return date.timeIntervalSince(lastPlaybackSound) >= 5
    }
    var isBusy: Bool { [.preparing, .checking, .starting, .buffering].contains(state) }
    var canConfigure: Bool { !dialogueOwnsAudio && !isBusy && !isRunning && !isReplaying }
    var canChangeSharedModel: Bool { !dialogueOwnsAudio && !isBusy && !isRunning }
    var canSelectMicrophone: Bool { liveInput == .microphone && (canConfigure || inputActive) }
    var microphoneLabel: String {
        if inputActive, let mic = snapshot.microphone {
            if !snapshot.output.isHeadphones { return "iPhone · 仅字幕" }
            return mic == .phone ? "手机收音 · 耳机播报" : "耳机听译"
        }
        return captureSource.name
    }

    func selectMicrophone(_ source: CaptureSource) {
        guard canSelectMicrophone, source != captureSource else { return }
        let restart = inputActive
        captureSource = source
        defaults.set(source.rawValue, forKey: "live.microphone")
        if restart { restartMicrophone() }
    }

    private func restartMicrophone() {
        guard liveInput == .microphone, isRunning || state == .buffering || state == .starting else { return }
        guard activeLiveConnection == modelPreferences.remote(for: .live) else {
            stop(reason: "翻译服务已变更，请点继续听译确认。")
            return
        }
        launchTask?.cancel()
        if let id = activeSpeechID { update(id) { $0.status = .interrupted } }
        for job in speechQueue.removeAll() {
            if let id = job.captionID { update(id) { $0.status = .unspoken } }
        }
        cancelSpeechWorker()
        pendingSpeechCount = 0
        audio.stop(keepingSessionActive: true)
        let previous = cleanupTask
        cleanupTask = Task { [speech] in
            await previous?.value
            await speech.stop()
        }
        finishUnconfirmedCaptions()
        launchSession(switchingMicrophone: true)
        // A cancelled preview may have had valid final phrases behind it.
        if !queue.items.isEmpty { drainTranslations(token: epoch.value) }
    }

    private func finishUnconfirmedCaptions() {
        let ids = Set(committer.pendingIDs + automaticInterpreter.pendingIDs)
        invalidateTranslations(ids)
        pendingCount = queue.items.count
        for i in captions.indices where captions[i].isProvisional {
            captions[i].finishUnconfirmed()
        }
        minutes.discardUnconfirmed()
    }
    var unheardCaptions: [Caption] { captions.filter(ReplayPolicy.needsCatchUp) }
    var listeningWithoutHeadphones: Bool { inputActive && liveInput == .microphone && !snapshot.output.isHeadphones }

    func canReplay(_ caption: Caption) -> Bool { ReplayPolicy.canReplay(caption) }

    func setOriginalReplayEnabled(_ enabled: Bool) {
        if enabled {
            guard canConfigure, liveInput == .microphone else { return }
            originalReplayEnabled = true
        } else {
            if isReplaying { stopReplay(reason: "原声缓存已清除。") }
            pendingListeningReplay = nil
            originals.clear()
            originalReplayEnabled = false
        }
    }

    func hasOriginal(_ caption: Caption) -> Bool {
        originalReplayEnabled && !caption.isProvisional && caption.status != .superseded
            && caption.status != .unconfirmed && originals.contains(caption.id)
    }

    func requestListeningReplay(_ id: UUID, mode: ListeningReplayMode, following: Bool = false) {
        guard !dialogueOwnsAudio, !isBusy else { return }
        let request = ListeningReplayRequest(id: id, mode: mode, epoch: epoch.value, following: following)
        if inputActive { pendingListeningReplay = request }
        else { performListeningReplay(request) }
    }

    func performListeningReplay(_ request: ListeningReplayRequest) {
        pendingListeningReplay = nil
        guard epoch.accepts(request.epoch), !isBusy, !dialogueOwnsAudio else { return }
        guard AudioController.headphonesSelected else {
            replayMessage = "请连接耳机后回听。"
            message = replayMessage
            return
        }
        guard let index = captions.firstIndex(where: { $0.id == request.id }) else { return }
        let caption = captions[index]
        if request.mode == .translation {
            replayCaption(caption.id)
            return
        }
        guard hasOriginal(caption) else {
            replayMessage = "这句原声已超出缓存范围或尚未定稿。"
            message = replayMessage
            return
        }
        if request.mode == .alternating && !canReplay(caption) {
            replayMessage = "这句暂时没有可播放的译文。"
            message = replayMessage
            return
        }
        let candidates = request.following
            ? captions[index...].filter { hasOriginal($0) && canReplay($0) } : [caption]
        beginReplay(from: candidates, mode: request.mode)
    }

    func replayUnavailableReason(_ caption: Caption) -> String? {
        if caption.status == .superseded { return "旧译文已修订，不能重播。" }
        if caption.translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "此条尚无译文，不能重播。" }
        if caption.translated.count > ReplayPolicy.maximumCaptionCharacters { return "译文超过单条 1800 字的重播上限。" }
        return nil
    }

    func refreshVariants() async {
        guard !automaticSource else { return }
        let language = source
        let supported = await SpeechRecognizer.availableVariants(for: language)
        guard !automaticSource, language == source, canConfigure else { return }
        availableVariants = supported
        if !supported.contains(sourceVariant), let first = supported.first { sourceVariant = first }
    }

    func requestPreparation() {
        guard canConfigure, source != target else { return }
        guard automaticSource || sourceVariant.language == source else {
            state = .failed
            message = "请选择与原文语言匹配的识别地区。"
            return
        }
        let token = epoch.advance()
        let variant = sourceVariant
        let pair = languagePair
        let localTranslation = modelPreferences.remote(for: .live) == nil
        let automatic = automaticSource
        let required = ModelResource.live(variant: variant, target: pair.target, localTranslation: localTranslation, automatic: automatic)
        let key = languageKey
        preparationEpoch = token
        preparationResources = required
        preparedKey = nil
        state = .preparing
        message = "正在检查本次听译所需模型"
        launchTask = Task {
            do {
                try await modelLibrary.checkForStartup(required, allowUnavailablePairs: automatic)
                guard epoch.accepts(token) else { return }
                let cached = modelLibrary.states[.worldSpeech]
                if automatic, cached != .installed, cached != .cached {
                    let manager = try await modelLibrary.loadWorldSpeech()
                    try Task.checkCancellation()
                    guard epoch.accepts(token) else { return }
                    multilingual = MultilingualSpeech(whisper: manager)
                } else if !automatic && modelLibrary.states[.speech(variant)] != .installed {
                    try await modelLibrary.installSpeech(variant)
                }
                try Task.checkCancellation()
                guard epoch.accepts(token) else { return }
                advancePreparation(key: key)
            } catch {
                guard epoch.accepts(token), !Task.isCancelled else { return }
                state = .failed
                message = error.localizedDescription
            }
        }
    }

    private func completePreparation(key: String) {
        preparedKey = key
        state = .idle
        let unavailable = preparationResources.contains { if case .unavailable = modelLibrary.states[$0] { return true }; return false }
        message = unavailable ? "多语种识别已就绪；不支持的翻译方向仅显示原文。" : "本次听译所需模型已就绪。"
    }

    private func advancePreparation(key: String) {
        for kind in preparationResources {
            guard case .translation(let from, let to) = kind, modelLibrary.states[kind] != .installed else { continue }
            if automaticSource, case .unavailable = modelLibrary.states[kind] { continue }
            let pair = LiveLanguagePair(source: from, target: to)
            message = "正在准备 " + pair.label
            if preparingPair == pair, translationConfiguration != nil { translationConfiguration?.invalidate() }
            else {
                preparingPair = pair
                translationConfiguration = .init(source: .init(identifier: from.rawValue), target: .init(identifier: to.rawValue))
            }
            return
        }
        preparingPair = nil
        completePreparation(key: key)
        translationConfiguration = nil
    }

    /// The SwiftUI-provided session is used only inside its translationTask lifetime for downloads.
    func prepareResources(using session: TranslationSession) async {
        guard let token = preparationEpoch, epoch.accepts(token), state == .preparing else { return }
        guard let pair = preparingPair else { return }
        let requestedSource = pair.source
        let requestedTarget = pair.target
        let requestedKey = languageKey
        guard session.sourceLanguage?.languageCode == Locale.Language(identifier: requestedSource.rawValue).languageCode,
              session.targetLanguage?.languageCode == Locale.Language(identifier: requestedTarget.rawValue).languageCode else { return }
        do {
            try await modelLibrary.prepareTranslation(session, from: requestedSource, to: requestedTarget)
            try Task.checkCancellation()
            guard epoch.accepts(token) else { return }
            advancePreparation(key: requestedKey)
        } catch {
            guard epoch.accepts(token), !Task.isCancelled else { return }
            state = .failed
            message = error.localizedDescription
        }
    }

    func checkAudio() {
        guard canConfigure else { return }
        let token = epoch.advance()
        let requestedSource = captureSource
        let input = liveInput
        state = .checking
        message = input == .appPlayback ? "正在检查耳机输出声道…" : "检查实际麦克风、远场能力和输出声道…"
        let cleanup = cleanupTask
        launchTask = Task { [weak self] in
            guard let self else { return }
            await cleanup?.value
            do {
                try Task.checkCancellation()
                if input == .appPlayback {
                    self.snapshot = try await self.audio.configurePlayback(side: .both, mixWithSource: true) { _ in }
                } else {
                    try await self.requireMicrophonePermission()
                    self.snapshot = try await self.audio.configure(source: requestedSource, probeStereo: true, allowPhoneOnly: true)
                }
                try Task.checkCancellation()
                guard self.epoch.accepts(token) else { return }
                self.audio.stop()
                self.state = .idle
                self.message = !self.snapshot.output.isHeadphones ? self.snapshot.detail : self.snapshot.output.supportsSingleEar
                    ? "检测到独立左右声道，可选择单耳。首次使用请确认实际听感。"
                    : "耳机路由已检查，当前仅可使用双耳。"
            } catch {
                guard self.epoch.accepts(token), !Task.isCancelled else { return }
                self.snapshot = self.audio.snapshot
                self.audio.stop()
                self.state = .failed
                self.message = error.localizedDescription
            }
        }
    }

    func start() {
        guard canConfigure, resourcesReady, source != target, liveInput == .appPlayback || awarenessConfirmed else { return }
        launchSession(switchingMicrophone: false)
    }

    func pauseFromActivity(_ id: String) {
        guard controlActivity.sessionID == id else { return }
        stop(reason: "已暂停" + interpretationMode.title + "。")
    }

    @discardableResult
    private func recordControl(_ origin: ControlEntry, status: String) -> ControlTapReceipt {
        let receipt = ControlTapReceipt(id: UUID(), time: Date(), status: status, origin: origin)
        // One entry per route. A foreground launch must not mask a delayed
        // success or error from an earlier microphone action on another route.
        controlReceipts = [receipt] + controlReceipts.filter { $0.origin != nil && $0.origin != origin }
        return receipt
    }

    func recordOpenControl() {
        recordControl(.openApp, status: "已收到打开请求，未改变听译状态")
    }

    private func updateControlReceipt(_ id: UUID, status: String) {
        guard let index = controlReceipts.firstIndex(where: { $0.id == id }) else { return }
        controlReceipts[index].status = status
    }

    func toggleFromControl(origin: ControlEntry = .tile, confirm: @MainActor (MeetingConnection?) async throws -> Void) async throws {
        let receipt = recordControl(origin, status: "主 App 已收到点按")
        func report(_ status: String) {
            updateControlReceipt(receipt.id, status: status)
        }
        do {
            try await handleControlTap(receiptID: receipt.id, confirm: confirm, report: report)
        } catch {
            if let readiness = error as? ControlReadinessError { report(readiness.reason) }
            else if error is CancellationError { report("操作已取消") }
            else if let latest = controlReceipts.first(where: { $0.id == receipt.id }) {
                let failure = error as NSError
                // Store the failing stage and system code only. Recognition text and service responses stay out of this record.
                report("\(latest.status)未完成（\(failure.domain) \(failure.code)）")
            }
            throw error
        }
    }

    private func reportControlStage(_ status: String) {
        guard let activeControlReceipt else { return }
        updateControlReceipt(activeControlReceipt, status: status)
    }

    private func handleControlTap(receiptID: UUID, confirm: @MainActor (MeetingConnection?) async throws -> Void,
                                  report: (String) -> Void) async throws {
        guard !dialogueOwnsAudio, !isReplaying else { throw ControlReadinessError("请先结束当前对话或重播。") }
        guard liveInput == .microphone else { throw ControlReadinessError("控制中心用于周围讲话。其他 App 音频需要在 DuoWave 中确认系统共享。") }
        if inputActive || state == .starting {
            stop(reason: "已从控制中心暂停听译。")
            report("已暂停听译")
            return
        }
        guard canConfigure, controlRequest == nil else { throw ControlReadinessError("DuoWave 正在准备，请稍后再试。") }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw ControlReadinessError("请先在 DuoWave 中开始一次麦克风听译，允许使用麦克风。")
        }
        let request = UUID()
        controlRequest = request
        defer { if controlRequest == request { controlRequest = nil } }
        let previousEpoch = epoch.value
        let key = languageKey
        let mode = interpretationMode
        let remote = modelPreferences.remote(for: .live)
        func validateRequest() throws {
            try Task.checkCancellation()
            guard controlRequest == request, epoch.accepts(previousEpoch), canConfigure, liveInput == .microphone,
                  interpretationMode == mode, languageKey == key, modelPreferences.remote(for: .live) == remote else { throw CancellationError() }
        }
        guard automaticSource || sourceVariant.language == source else { throw ControlReadinessError("请先在 DuoWave 中选择识别地区。") }
        let required = ModelResource.live(variant: sourceVariant, target: target, localTranslation: remote == nil, automatic: automaticSource)
        report("检查语种资源")
        await modelLibrary.refresh(required)
        try validateRequest()
        for resource in required {
            let state = modelLibrary.states[resource]
            guard state == .installed || state == .cached else {
                throw ControlReadinessError("请先在 DuoWave 的模型中心准备「\(resource.title)」。")
            }
        }
        let consentKey = "live.localControlConsent"
        if remote != nil || !defaults.bool(forKey: consentKey) {
            report("等待系统确认")
            try await confirm(remote)
            try validateRequest()
            if remote == nil { defaults.set(true, forKey: consentKey) }
        }
        report("创建实时活动")
        let id = try controlActivity.begin { [weak self] in self?.pauseFromActivity($0) }
        activeControlReceipt = receiptID
        preparedKey = key
        report("启动麦克风")
        launchSession(switchingMicrophone: false)
        do {
            // Keep the recording intent alive until AVAudioEngine has actually started.
            // Recognition warm-up continues with the microphone FIFO and Live Activity active.
            let deadline = ProcessInfo.processInfo.systemUptime + 15
            while true {
                try Task.checkCancellation()
                guard controlActivity.sessionID == id else {
                    // stop() has already recorded the stage for this specific run.
                    if let receipt = controlReceipts.first(where: { $0.id == receiptID }) {
                        throw ControlReadinessError(receipt.status)
                    }
                    throw CancellationError()
                }
                if inputActive { return }
                guard state == .starting, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw ControlReadinessError("未能连接麦克风，请检查 iPhone 的音频输出后重试。")
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            if controlActivity.sessionID == id { stop(reason: error.localizedDescription, failed: !(error is CancellationError)) }
            throw error
        }
    }

    private func launchSession(switchingMicrophone: Bool) {
        originals.close(generation: captureGeneration)
        briefing.reset()
        pendingListeningReplay = nil
        switchingLiveRoute = switchingMicrophone
        replayMessage = ""
        let token = switchingMicrophone ? epoch.value : epoch.advance()
        let generation = UUID()
        captureGeneration = generation
        let requestedSource = source
        let requestedVariant = sourceVariant
        let simultaneous = interpretationMode == .simultaneous
        let requestedLowLatency = lowLatencyEnabled || simultaneous
        let requestedTarget = target
        let requestedCapture = captureSource
        let automatic = automaticSource
        let requestedInput = liveInput
        let remote = modelPreferences.remote(for: .live)
        activeLiveConnection = remote
        let requestedSide = outputSide
        state = .starting
        controlActivity.show(.connecting)
        if switchingMicrophone { reportControlStage("正在切换音频设备") }
        if switchingMicrophone { message = "正在切换音频设备…" }
        else { message = requestedInput == .appPlayback ? "正在连接耳机，稍后请在系统窗口确认共享。" : "正在连接麦克风。看到“已收音”后即可讲话。" }
        draft = ""
        previewTranslator.clear(release: true)
        committer = StreamingCommitter(lowLatencyEnabled: requestedLowLatency, language: requestedSource, simultaneous: simultaneous)
        automaticInterpreter = AutomaticInterpretationStream()
        if !switchingMicrophone {
            latestSessionCaptionID = nil
            queue.removeAll()
            speechQueue = simultaneous ? playbackStrategy.queue : SpeechPlaybackQueue()
            invalidatedIDs.removeAll()
            subtitleOnlyIDs.removeAll()
            scheduledAudioIDs.removeAll()
            playbackCutoffUptime = 0
            latestMetrics = ProcessingMetrics()
            pendingCount = 0
            pendingSpeechCount = 0
        }
        let cleanup = cleanupTask
        launchTask = Task { [weak self] in
            guard let self else { return }
            await cleanup?.value
            do {
                try Task.checkCancellation()
                let capture = try await self.openLiveInput(requestedInput, microphone: requestedCapture,
                                                           side: requestedSide, token: token)
                try Task.checkCancellation()
                guard self.epoch.accepts(token) else { return }
                let capturedSeconds = capture.capturedSeconds
                if self.originalReplayEnabled, requestedInput == .microphone, self.controlActivity.sessionID == nil,
                   self.captureGeneration == generation,
                   let recorder = LivePlaybackRecorder(archive: self.originals, generation: generation) {
                    capture.enableOriginalPlayback(recorder)
                }
                self.audioOrigin = Date().addingTimeInterval(-capturedSeconds)
                self.audioOriginUptime = ProcessInfo.processInfo.systemUptime - capturedSeconds
                self.state = .buffering
                self.controlActivity.show(.buffering)
                self.reportControlStage("已收音，正在准备识别")
                if self.switchingLiveRoute {
                    self.switchingLiveRoute = false
                    if self.snapshot.output.isHeadphones {
                        if !self.speechQueue.items.isEmpty { self.drainSpeech(token: token) }
                    } else {
                        self.briefing.reset()
                        for item in self.speechQueue.removeAll() {
                            if let id = item.captionID { self.update(id) { $0.status = .unspoken } }
                        }
                        self.pendingSpeechCount = 0
                    }
                }
                self.finishedMinutes = nil
                self.message = requestedInput == .appPlayback
                    ? "共享已开启。现在可以切到播放器，识别预热期间会暂存开头的声音。"
                    : (switchingMicrophone ? self.snapshot.detail : "可以讲话了。开头语音已开始在内存中暂存，识别就绪后会从头处理。")
                if self.translationPool == nil {
                    self.translationPool = try TextTranslationPool(connection: remote, use: .live, simultaneous: simultaneous)
                }
                if automatic {
                    let recognizer: MultilingualSpeech
                    if let ready = self.multilingual { recognizer = ready }
                    else {
                        let manager = try await self.modelLibrary.loadWorldSpeech()
                        try Task.checkCancellation()
                        recognizer = MultilingualSpeech(whisper: manager)
                        self.multilingual = recognizer
                    }
                    try Task.checkCancellation()
                    guard self.epoch.accepts(token), self.captureGeneration == generation else { return }
                    self.actualLocaleIdentifier = "等待识别语种"
                    self.state = .listening
                    self.controlActivity.show(.listening)
                    self.reportControlStage("已开始" + self.interpretationMode.title)
                    self.phase = "正在自动识别语种"
                    self.message = self.snapshot.detail
                    try await recognizer.listen(to: capture, fast: requestedLowLatency, simultaneous: simultaneous) { [weak self] update, source in
                        guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                        let update = update.applyingTerminology(for: source)
                        self.actualLocaleIdentifier = source?.name ?? "未确定"
                        guard update.text.count <= 12_000 else {
                            self.stop(reason: "识别片段过长，听译已暂停。", failed: true)
                            return
                        }
                        let batch: CommitBatch
                        if simultaneous {
                            batch = self.automaticInterpreter.process(update, source: source, target: requestedTarget,
                                                                      now: ProcessInfo.processInfo.systemUptime)
                            if !update.isFinal { self.latestMetrics.automaticPreviews += 1 }
                            self.latestMetrics.earlyClauses += batch.segments.filter(\.isProvisional).count
                        } else {
                            let segment = SpeechSegment(text: update.text, start: update.start, end: update.end)
                            batch = CommitBatch(segments: [CommittedSegment(segment: segment, isProvisional: false, subtitleOnly: false)])
                        }
                        let captured = capture.capturedSeconds
                        self.latestMetrics.recognitionLagSeconds = max(0, captured - update.end)
                        if let last = batch.segments.last { self.latestMetrics.commitLagSeconds = max(0, captured - last.segment.end) }
                        self.publish(batch, originalLanguage: source, token: token)
                    }
                    try Task.checkCancellation()
                    guard self.epoch.accepts(token), self.captureGeneration == generation else { return }
                    throw PipelineError.message("多语种收音已结束，请重新开始。")
                }
                if remote == nil {
                    let status = await LanguageAvailability().status(from: Locale.Language(identifier: requestedSource.rawValue),
                                                                to: Locale.Language(identifier: requestedTarget.rawValue))
                    try Task.checkCancellation()
                    guard self.epoch.accepts(token) else { return }
                    guard status == .installed else {
                        self.preparedKey = nil
                        throw PipelineError.message("\(ModelResource.translation(requestedSource, requestedTarget).title) 未安装或已被系统移除，请重新准备。")
                    }
                }
                try Task.checkCancellation()
                guard self.epoch.accepts(token) else { return }
                try await self.speech.start(variant: requestedVariant, lowLatency: requestedLowLatency, onLocale: { [weak self] locale in
                    guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                    self.actualLocaleIdentifier = locale
                }, audio: capture,
                onResult: { [weak self] update in
                    guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                    self.receive(update.applyingTerminology(for: requestedSource), token: token)
                }, onError: { [weak self] error in
                    guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                    if self.audio.needsDeviceSwitch {
                        self.restartMicrophone()
                        return
                    }
                    self.stop(reason: "语音识别停止：\(error.localizedDescription)", failed: true)
                })
                try Task.checkCancellation()
                guard self.epoch.accepts(token) else { return }
                self.state = .listening
                self.controlActivity.show(.listening)
                self.reportControlStage("已开始" + self.interpretationMode.title)
                self.phase = requestedLowLatency ? "正在听译，稳定的句子或分句可以先播。" : "正在听译，等待识别定稿。"
                self.message = requestedInput == .appPlayback
                    ? "请在其他 App 播放内容，回到 DuoWave 可查看字幕。如果播放器有声音但输入电平一直为零，内容可能限制捕获。"
                    : self.snapshot.detail
            } catch PlaybackSelectionError.cancelled {
                guard self.epoch.accepts(token), !Task.isCancelled else { return }
                self.stop(reason: "已取消系统共享，听译已暂停。")
            } catch {
                guard self.epoch.accepts(token), self.captureGeneration == generation, !Task.isCancelled else { return }
                if self.inputActive, self.audio.needsDeviceSwitch {
                    self.restartMicrophone()
                    return
                }
                self.snapshot = self.audio.snapshot
                self.stop(reason: error.localizedDescription, failed: true)
            }
        }
    }

    private func requireMicrophonePermission() async throws {
        let permitted = await AudioController.requestPermission()
        try Task.checkCancellation()
        microphonePermission = permitted ? "已允许" : "未允许"
        guard permitted else { throw PipelineError.message("麦克风权限未开启，请到系统设置允许访问。") }
    }

    private func openLiveInput(_ input: LiveAudioInput, microphone: CaptureSource, side: OutputSide,
                               token: UInt64) async throws -> BufferedMicrophoneAudio {
        let generation = captureGeneration
        let level: @MainActor (Float) -> Void = { [weak self] value in
            guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
            if input == .appPlayback, value > 0 { self.lastPlaybackSound = Date() }
            self.inputLevel = value
        }
        let stopped: @MainActor (String, Bool) -> Void = { [weak self] reason, failed in
            guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
            self.snapshot = self.audio.snapshot
            self.stop(reason: reason, failed: failed)
        }
        switch input {
        case .microphone:
            let fromControl = controlActivity.sessionID != nil
            if fromControl {
                guard controlActivity.permitsCapture else { throw PipelineError.message("实时活动已结束，请重新点按听译控件。") }
                guard AVAudioApplication.shared.recordPermission == .granted else { throw PipelineError.message("请在系统设置中允许 DuoWave 使用麦克风。") }
            } else { try await requireMicrophonePermission() }
            try Task.checkCancellation()
            let capture = try await audio.startListening(source: microphone, side: side, mixWithOthers: fromControl, onDeviceChange: { [weak self] in
                guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                self.restartMicrophone()
            }, onLevel: level, onFailure: { stopped($0, true) })
            try Task.checkCancellation()
            snapshot = audio.snapshot
            return capture
        case .appPlayback:
            #if canImport(ScreenCaptureKit)
            guard #available(iOS 27, *) else { throw PipelineError.message("其他 App 播放声音需要 iOS 27 或更高版本。") }
            snapshot = try await audio.configurePlayback(side: side, mixWithSource: true) { stopped($0, true) }
            try Task.checkCancellation()
            message = "请在系统窗口确认共享整个屏幕，DuoWave 只读取播放声音。"
            let sharing = try AppPlaybackCapture(onLevel: level, onStop: stopped)
            playbackSharing = sharing
            let capture = try await sharing.start()
            try Task.checkCancellation()
            lastPlaybackSound = Date()
            return capture
            #else
            throw PipelineError.message("请在运行 iOS 27 或更高版本的 iPhone 上使用播放声音听译。")
            #endif
        }
    }

    func stop(reason: String = "已暂停。尚未播完的片段不会自动重播。", failed: Bool = false, end: Bool = false) {
        originals.close(generation: captureGeneration)
        briefing.reset()
        pendingListeningReplay = nil
        if end {
            originals.clear()
            originalReplayEnabled = false
        }
        if failed {
            switch state {
            case .starting: reportControlStage("连接麦克风失败，请检查音频设备")
            case .buffering: reportControlStage("收音已停止，语音识别或翻译未能就绪")
            default: reportControlStage("听译已中断，请检查首页提示")
            }
        } else { reportControlStage(end ? "听译已结束" : "听译已暂停") }
        activeControlReceipt = nil
        controlRequest = nil
        switchingLiveRoute = false
        stopReplay(reason: "已停止重播；尚未播完的内容可再次补听。")
        epoch.advance()
        preparationEpoch = nil
        preparingPair = nil
        preparationResources = []
        translationConfiguration = nil
        launchTask?.cancel()
        launchTask = nil
        pipelineTask?.cancel()
        pipelineTask = nil
        speechEpoch.advance()
        speechTask?.cancel()
        speechTask = nil
        translationPool?.cancel()
        finishUnconfirmedCaptions()
        translationPool = nil
        activeLiveConnection = nil
        let sharingStopped = playbackSharing?.stop()
        playbackSharing = nil
        audio.stop()
        controlActivity.finish(failed: failed)
        let previousCleanup = cleanupTask
        cleanupTask = Task { [speech] in
            await previousCleanup?.value
            await speech.stop()
            await sharingStopped?.value
        }
        queue.removeAll()
        _ = speechQueue.removeAll()
        activeTranslationID = nil
        activeSpeechID = nil
        pendingCount = 0
        pendingSpeechCount = 0
        draft = ""
        previewTranslator.clear(release: true)
        phase = ""
        inputLevel = 0
        lastPlaybackSound = nil
        for index in captions.indices where [.waiting, .translating, .readyToSpeak, .speaking].contains(captions[index].status) {
            captions[index].status = .interrupted
        }
        state = failed ? .failed : (end ? .idle : .paused)
        message = reason
    }

    func end(keepMinutes: Bool = false) {
        stop(reason: "会话已结束，当前会话字幕已清空。", end: true)
        multilingual = nil
        finishedMinutes = keepMinutes ? minutes : nil
        minutes = MeetingMinutes()
        captions.removeAll()
        skippedAudioCount = 0
        replayMessage = ""
    }

    func clearCaptions() {
        guard canConfigure else { return }
        originals.clear()
        originalReplayEnabled = false
        finishedMinutes = nil
        minutes = MeetingMinutes()
        captions.removeAll()
        draft = ""
    }

    private func invalidatePreparation() {
        stopReplay(reason: "语言设置已变化，已停止重播。")
        preparedKey = nil
        translationConfiguration = nil
        preparationEpoch = nil
        preparationResources = []
        preparingPair = nil
        if !automaticSource { multilingual = nil }
        if isRunning || isBusy { stop(reason: "语言已变化，请重新准备资源。") }
    }

    /// The UI confirms pausing live listening before calling these replay entry points.
    func replayCaption(_ id: UUID) {
        guard let caption = captions.first(where: { $0.id == id }) else {
            replayMessage = "此条字幕已不在当前内存中，无法重播。"
            return
        }
        if let reason = replayUnavailableReason(caption) {
            replayMessage = reason
            return
        }
        beginReplay(from: [caption])
    }

    func replayUnheard() {
        // Snapshot the list the person selected before pausing live work. Newly interrupted live
        // captions remain available for the next batch instead of silently joining this batch.
        let candidates = unheardCaptions
        guard !candidates.isEmpty else {
            replayMessage = "当前没有可补听的未完整播出译文。"
            return
        }
        beginReplay(from: candidates)
    }

    func stopReplay(reason: String = "已停止重播。未完成的条目可再次补听；实时收音不会自动恢复。") {
        guard isReplaying else { return }
        replayProgress.cancel()
        replayTask?.cancel()
        replayTask = nil
        for id in replayPlanIDs {
            update(id) {
                if $0.replayStatus == .queued || $0.replayStatus == .playing { $0.replayStatus = .interrupted }
            }
        }
        replayPlanIDs.removeAll()
        replayingCaptionID = nil
        audio.stop()
        isReplaying = false
        replayMessage = reason
        message = reason
        // Do not call start(): replay is never consent to resume environmental capture.
    }

    private func beginReplay(from candidates: [Caption], mode: ListeningReplayMode = .translation) {
        guard !dialogueOwnsAudio else {
            replayMessage = "请先结束面对面对话，再重播实时字幕。"
            return
        }
        guard !inputActive || AudioController.headphonesSelected else {
            replayMessage = "连接耳机后即可补听，当前继续显示字幕。"
            return
        }
        let plan: ReplayPlan
        if mode == .original, let first = candidates.first {
            let item = ReplayItem(id: first.id, text: "", language: first.sourceLanguage ?? first.targetLanguage, chunks: [])
            plan = ReplayPlan(items: [item], omittedCount: 0, unavailableCount: 0)
        } else {
            plan = ReplayPlan.make(from: candidates)
        }
        guard !plan.items.isEmpty else {
            replayMessage = "所选内容不可重播。需有有效译文，且每条不超过 1800 字。"
            return
        }
        stop(reason: interpretationMode.title + "已暂停。回听期间不采集周围声音。")
        let token = replayProgress.begin()
        let side = outputSide
        let rate = Float(speakingRate)
        let speed = replaySpeed
        let cleanup = cleanupTask
        replayPlanIDs = mode == .original ? [] : plan.items.map(\.id)
        for id in replayPlanIDs { update(id) { $0.replayStatus = .queued } }
        isReplaying = true
        replayMessage = "准备重播 \(plan.items.count) 条；麦克风保持关闭。"
        if plan.omittedCount > 0 { replayMessage += " 另有 \(plan.omittedCount) 条保留到下一批。" }
        if plan.unavailableCount > 0 { replayMessage += " \(plan.unavailableCount) 条不满足播放条件。" }
        replayTask = Task { [weak self] in
            guard let self else { return }
            await cleanup?.value
            do {
                try Task.checkCancellation()
                guard self.replayProgress.accepts(token), self.isReplaying else { return }
                let replaySnapshot = try await self.audio.configurePlayback(side: side, replaySpeed: speed) { [weak self] reason in
                    guard let self, self.replayProgress.accepts(token) else { return }
                    self.snapshot = self.audio.snapshot
                    self.stopReplay(reason: "重播已停止：\(reason) 实时收音未恢复。")
                }
                try Task.checkCancellation()
                guard self.replayProgress.accepts(token), self.isReplaying else { return }
                self.snapshot = replaySnapshot
                for (index, item) in plan.items.enumerated() {
                    try Task.checkCancellation()
                    guard self.replayProgress.accepts(token), self.isReplaying else { return }
                    guard let caption = self.captions.first(where: { $0.id == item.id }),
                          mode == .original || (ReplayPolicy.canReplay(caption) && caption.translated == item.text &&
                          caption.targetLanguage == item.language) else {
                        throw PipelineError.message("字幕内容或有效性已变化，已停止此次重播。")
                    }
                    guard self.replayProgress.startItem(item.id, token: token) else { return }
                    self.replayingCaptionID = item.id
                    if mode != .translation {
                        guard self.hasOriginal(caption), let original = self.originals.clip(item.id) else {
                            throw PipelineError.message("这段原声已不在缓存中。")
                        }
                        self.replayMessage = "正在回听原声 \(index + 1)/\(plan.items.count) · \(speed.rawValue)"
                        try await self.audio.playOriginal(original)
                        try Task.checkCancellation()
                        guard self.replayProgress.accepts(token), self.isReplaying else { return }
                    }
                    if mode != .original {
                        self.update(item.id) { $0.replayStatus = .playing }
                        self.replayMessage = "正在回听译音 \(index + 1)/\(plan.items.count) · \(speed.rawValue)"
                    }
                    for chunk in item.chunks {
                        try Task.checkCancellation()
                        guard self.replayProgress.accepts(token), self.isReplaying else { return }
                        if chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                        // Chunked synthesis is bounded but has no live 12-second/15-second expiry.
                        // The saved language belongs to the caption, not to the current settings.
                        try await self.audio.speak(chunk, language: item.language, rate: rate)
                        try Task.checkCancellation()
                        guard self.replayProgress.accepts(token), self.isReplaying else { return }
                    }
                    guard self.replayProgress.finishItem(item.id, token: token) else { return }
                    if mode != .original {
                        self.update(item.id) {
                            $0.replayStatus = .completed
                            $0.lastReplayAt = Date()
                        }
                    }
                    self.replayingCaptionID = nil
                }
                guard self.replayProgress.accepts(token), self.isReplaying else { return }
                self.audio.stop()
                self.replayPlanIDs.removeAll()
                self.replayTask = nil
                self.isReplaying = false
                self.replayMessage = "已回听 \(plan.items.count) 条\(mode.rawValue)。实时收音保持暂停。"
                if plan.omittedCount > 0 { self.replayMessage += " 还有 \(plan.omittedCount) 条可在下一批补听。" }
                self.message = self.replayMessage
            } catch {
                guard self.replayProgress.accepts(token), !Task.isCancelled else { return }
                if mode != .original, let id = self.replayingCaptionID { self.update(id) { $0.replayStatus = .failed } }
                self.stopReplay(reason: "重播未完成：\(error.localizedDescription) 未完成条目可重试；实时收音未恢复。")
            }
        }
    }

    func skipToLive() {
        guard isRunning else { return }
        briefing.reset()
        playbackCutoffUptime = ProcessInfo.processInfo.systemUptime
        if let activeSpeechID { markUnspoken(activeSpeechID, reason: "用户跳到当前，已中止这段播报。") }
        for job in speechQueue.removeAll() {
            if let id = job.captionID { markUnspoken(id, reason: "用户跳到当前，保留字幕但未播报。") }
        }
        cancelSpeechWorker()
        pendingSpeechCount = 0
        message = "已跳过旧译音。已接收内容继续生成字幕，只播报此后新提交的片段。"
    }

    private func receive(_ recognition: RecognitionUpdate, token: UInt64) {
        guard epoch.accepts(token) else { return }
        guard recognition.text.count <= 12_000 else {
            stop(reason: "识别片段过长，已暂停以限制内存。请稍后重新开始。", failed: true)
            return
        }
        let batch = committer.process(recognition, now: ProcessInfo.processInfo.systemUptime)
        if let captured = recognition.capturedSeconds, !recognition.text.isEmpty, recognition.end.isFinite {
            latestMetrics.recognitionLagSeconds = max(0, captured - recognition.end)
            if let committed = batch.segments.last {
                latestMetrics.commitLagSeconds = max(0, captured - committed.segment.end)
            }
        }
        publish(batch, originalLanguage: source, token: token)
    }

    private func publish(_ batch: CommitBatch, originalLanguage: AppLanguage?, token: UInt64) {
        if draft != batch.draft { draft = batch.draft }
        guard !batch.segments.isEmpty || !batch.revisedIDs.isEmpty || !batch.confirmedIDs.isEmpty else {
            if interpretationMode == .simultaneous && automaticSource && activeLiveConnection == nil {
                if let input = LocalPreviewText(draft, source: originalLanguage, target: target) {
                    previewTranslator.submit(input)
                } else { previewTranslator.clear() }
            }
            return
        }
        let preview = previewTranslator.visible
        let previewText = draftTranslation
        previewTranslator.clear()
        minutes.ingest(batch, audioOrigin: audioOrigin, source: originalLanguage, target: target)
        if !batch.revisedIDs.isEmpty { revoke(batch.revisedIDs, token: token) }
        for id in batch.confirmedIDs { update(id) { $0.isProvisional = false } }
        do {
            for committed in batch.segments {
                var segment = committed.segment
                segment.sourceLanguage = originalLanguage
                if originalReplayEnabled {
                    originals.associate(segment.id, start: segment.start, end: segment.end, generation: captureGeneration)
                }
                if interpretationMode == .simultaneous {
                    segment.audioEndUptime = min(audioOriginUptime + segment.end, segment.committedAtUptime)
                    if let preview, activeLiveConnection == nil,
                       preview.source == originalLanguage,
                       preview.target == target, preview.original == segment.text, !previewText.isEmpty {
                        segment.localTranslation = previewText
                    }
                }
                var caption = Caption(id: segment.id, original: segment.text, targetLanguage: target, sourceLanguage: originalLanguage,
                                      speechTime: audioOrigin.addingTimeInterval(segment.start))
                if automaticSource { caption.detectedLanguage = originalLanguage }
                caption.isProvisional = committed.isProvisional
                if committed.subtitleOnly && committed.replacesIDs.contains(where: scheduledAudioIDs.contains) {
                    subtitleOnlyIDs.insert(segment.id)
                    caption.note = "更正：此前识别已变化。此条仅更新字幕，不自动重播整段。"
                } else if committed.subtitleOnly {
                    caption.note = "识别已更正。旧译音尚未开始，已撤销；将播报这条更正后的内容。"
                }
                latestSessionCaptionID = caption.id
                if automaticSource, let reason = SpokenLanguage.originalOnlyReason(source: originalLanguage, target: target) {
                    caption.status = .originalOnly
                    caption.note = reason
                    captions.append(caption)
                    continue
                }
                captions.append(caption)
                try enqueueTranslation(segment)
            }
            trimCaptions()
            trimBookkeeping()
            pendingCount = queue.items.count
            drainTranslations(token: token)
        } catch {
            trimCaptions()
            stop(reason: error.localizedDescription, failed: true)
        }
    }

    func completeLocalCaption(_ id: UUID, pair: LiveLanguagePair, text: String) {
        guard captions.contains(where: { $0.id == id && $0.status == .originalOnly && $0.missingPack == pair }) else { return }
        update(id) { $0.translated = text; $0.missingPack = nil; $0.note = nil; $0.status = .unspoken }
        minutes.setTranslation(text, for: id)
    }

    private func invalidateTranslations(_ ids: Set<UUID>) {
        if !ids.isEmpty { translationPool?.resetContext() }
        invalidatedIDs.formUnion(ids)
        queue.remove(ids: ids)
        guard interpretationMode == .simultaneous, let id = activeTranslationID,
              ids.contains(id), let worker = pipelineTask else { return }
        // Cancel the in-flight request without waiting for its response. The old
        // worker checks cancellation after its await, before touching shared state.
        worker.cancel()
        pipelineTask = nil
        activeTranslationID = nil
        if activeLiveConnection == nil {
            // Cancel the old system session too. A late failure must not evict
            // a replacement session for the same pair. Keep remote credentials.
            translationPool?.cancel()
            translationPool = nil
        }
    }

    private func revoke(_ ids: [UUID], token: UInt64) {
        let revised = Set(ids)
        briefing.discard(revised)
        let hadScheduledAudio = ids.contains(where: scheduledAudioIDs.contains)
        invalidateTranslations(revised)
        _ = speechQueue.remove(captionIDs: revised)
        for id in ids {
            update(id) {
                $0.status = .superseded
                $0.isProvisional = false
                $0.note = "后续识别修订了这段原文，旧译文不再可靠；请查看更正字幕。"
            }
        }
        if let activeSpeechID, revised.contains(activeSpeechID) { cancelSpeechWorker() }
        if hadScheduledAudio {
            let notice: String?
            switch target {
            case .chinese: notice = "刚才的识别有修正，请查看字幕。"
            case .english: notice = "An earlier transcript was corrected. Please check the screen."
            case .japanese: notice = "先ほどの認識が修正されました。字幕を確認してください。"
            case .korean: notice = "앞선 인식 결과가 수정되었습니다. 자막을 확인해 주세요."
            default: notice = nil
            }
            if let notice {
                let now = ProcessInfo.processInfo.systemUptime
                enqueueSpeech(SpeechJob(id: UUID(), captionID: nil, text: notice, committedAtUptime: now,
                                        queuedAtUptime: now, estimatedSeconds: SpeechPacing.estimatedDuration(text: notice, language: target)), token: token)
            } else { drainSpeech(token: token) }
        } else {
            drainSpeech(token: token)
        }
        message = hadScheduledAudio ? "识别修订了提前播报的内容：最终更正仅保留字幕，不重复播整段。"
                                    : "识别已修订：尚未开始的旧译音已撤销，将只播放更正后的内容。"
        pendingCount = queue.items.count
    }

    private func keepOriginal(_ id: UUID, reason: String, missingPack: LiveLanguagePair? = nil) {
        update(id) {
            $0.status = .originalOnly
            $0.note = reason
            $0.missingPack = missingPack
        }
    }

    /// In simultaneous mode keep hearing the speaker when translation falls
    /// behind. Preserve omitted text in the transcript and confirmed minutes.
    private func enqueueTranslation(_ segment: SpeechSegment) throws {
        while true {
            do {
                try queue.append(segment)
                return
            } catch PipelineError.backlog where interpretationMode == .simultaneous {
                guard let oldest = queue.items.first else { throw PipelineError.backlog }
                queue.remove(ids: [oldest.id])
                keepOriginal(oldest.id, reason: "翻译积压，这段保留原文，继续翻译后面的讲话。")
            } catch PipelineError.oversizedSegment where interpretationMode == .simultaneous {
                keepOriginal(segment.id, reason: "这段超过单次翻译长度，已保留原文。")
                return
            }
        }
    }

    private func nextTranslation() throws -> SpeechSegment? {
        while true {
            do { return try queue.pop() }
            catch PipelineError.staleSegment where interpretationMode == .simultaneous {
                guard let oldest = queue.items.first else { return nil }
                queue.remove(ids: [oldest.id])
                pendingCount = queue.items.count
                keepOriginal(oldest.id, reason: "这段等待翻译超过 20 秒，已保留原文。")
            }
        }
    }

    /// This worker never waits for TTS playback; translations remain ordered while speech drains separately.
    private func drainTranslations(token: UInt64) {
        guard pipelineTask == nil else { return }
        pipelineTask = Task { [weak self] in
            guard let self else { return }
            do {
                while self.epoch.accepts(token), let segment = try self.nextTranslation() {
                    try Task.checkCancellation()
                    guard !self.invalidatedIDs.contains(segment.id) else { continue }
                    self.activeTranslationID = segment.id
                    self.pendingCount = self.queue.items.count
                    guard let from = segment.sourceLanguage else { throw PipelineError.message("缺少片段语种。") }
                    if self.translationPool == nil, self.activeLiveConnection == nil {
                        self.translationPool = try TextTranslationPool(connection: nil, use: .live)
                    }
                    guard let translator = self.translationPool else { throw CancellationError() }
                    self.phase = "正在识别与翻译，译音独立播放"
                    self.update(segment.id) { $0.status = .translating }
                    let began = ProcessInfo.processInfo.systemUptime
                    let response: String
                    do {
                        response = try await translator.translate(segment.text, from: from, to: self.target,
                                                                  cachedLocal: segment.localTranslation)
                    } catch {
                        try Task.checkCancellation()
                        guard self.epoch.accepts(token) else { return }
                        if self.invalidatedIDs.contains(segment.id) {
                            self.activeTranslationID = nil
                            continue
                        }
                        guard self.interpretationMode == .simultaneous ||
                                (self.automaticSource && self.activeLiveConnection == nil) else { throw error }
                        let pack = (error as? MissingTranslationPack).flatMap { $0.supported ? $0.pair : nil }
                        self.keepOriginal(segment.id, reason: error.localizedDescription, missingPack: pack)
                        self.activeTranslationID = nil
                        continue
                    }
                    try Task.checkCancellation()
                    guard self.epoch.accepts(token) else { return }
                    guard !self.invalidatedIDs.contains(segment.id) else {
                        self.activeTranslationID = nil
                        continue
                    }
                    let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else {
                        guard self.interpretationMode == .simultaneous else { throw PipelineError.message("翻译未返回内容，已暂停。") }
                        self.keepOriginal(segment.id, reason: "翻译没有返回内容，这段保留原文。")
                        self.activeTranslationID = nil
                        continue
                    }
                    let now = ProcessInfo.processInfo.systemUptime
                    self.latestMetrics.translationSeconds = now - began
                    if self.latestMetrics.firstInterpretation == nil, segment.audioEndUptime != nil {
                        self.latestMetrics.firstInterpretation = FirstInterpretationTiming(segment: segment, translatedAt: now)
                    }
                    self.minutes.setTranslation(text, for: segment.id)
                    self.update(segment.id) {
                        $0.translated = text
                        $0.processingSeconds = now - segment.committedAtUptime
                    }
                    if self.subtitleOnlyIDs.contains(segment.id) {
                        self.update(segment.id) { $0.status = .corrected }
                    } else if text.count > ReplayPolicy.maximumCaptionCharacters {
                        self.markUnspoken(segment.id, reason: "译文超过单次播报的字数上限，已保留完整字幕。")
                    } else if segment.committedAtUptime < self.playbackCutoffUptime || now - segment.committedAtUptime > self.speechAgeLimit {
                        self.markUnspoken(segment.id, reason: "译文已过时或已跳到当前，仅保留字幕。")
                    } else {
                        self.update(segment.id) { $0.status = .readyToSpeak }
                        self.enqueueSpeech(SpeechJob(id: UUID(), captionID: segment.id, text: text,
                                                     committedAtUptime: segment.committedAtUptime, queuedAtUptime: now,
                                                     estimatedSeconds: SpeechPacing.estimatedDuration(text: text, language: self.target)), token: token)
                    }
                    self.activeTranslationID = nil
                }
                guard self.epoch.accepts(token) else { return }
                self.pipelineTask = nil
                self.phase = self.speechTask == nil ? "正在听，等待下一个片段。" : "正在听译，继续播报"
            } catch {
                guard self.epoch.accepts(token), !Task.isCancelled else { return }
                if let id = self.activeTranslationID { self.update(id) { $0.status = .failed } }
                self.stop(reason: error.localizedDescription, failed: true)
            }
        }
    }

    private(set) var switchingLiveRoute = false

    private func enqueueSpeech(_ job: SpeechJob, token: UInt64) {
        let delivery = LiveSpeechDelivery(starting: state == .starting, switching: switchingLiveRoute, headphones: snapshot.output.isHeadphones)
        if delivery == .captions || AVSpeechSynthesisVoice(language: target.speechLocale) == nil {
            if let id = job.captionID { update(id) { $0.status = .unspoken } }
            return
        }
        for omitted in speechQueue.append(job) {
            if let id = omitted.captionID { markUnspoken(id, reason: "为跟上当前讲话，已跳过这段译音，可在「补听」中收听。") }
        }
        if interpretationMode == .simultaneous, playbackStrategy == .concise,
           let id = job.captionID, speechQueue.items.contains(where: { $0.id == job.id }),
           let caption = captions.first(where: { $0.id == id }), !caption.isProvisional,
           let brief = SpeechBrief(original: caption.original, source: caption.sourceLanguage,
                                   translation: job.text, target: target) {
            briefing.prepare(id, brief: brief)
        }
        pendingSpeechCount = speechQueue.items.count
        if delivery == .play { drainSpeech(token: token) }
    }

    private func drainSpeech(token: UInt64) {
        guard speechTask == nil else { return }
        let playbackToken = speechEpoch.advance()
        speechTask = Task { [weak self] in
            guard let self else { return }
            do {
                while self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken), let job = self.speechQueue.pop() {
                    try Task.checkCancellation()
                    self.pendingSpeechCount = self.speechQueue.items.count
                    if let id = job.captionID, self.invalidatedIDs.contains(id) { continue }
                    let now = ProcessInfo.processInfo.systemUptime
                    if job.captionID != nil && (job.committedAtUptime < self.playbackCutoffUptime ||
                                                now - job.committedAtUptime > self.speechAgeLimit) {
                        if let id = job.captionID { self.markUnspoken(id, reason: "译音已过时，仅保留字幕。") }
                        continue
                    }
                    self.activeSpeechID = job.captionID
                    var spoken = job.text
                    let simultaneous = self.interpretationMode == .simultaneous
                    if simultaneous, let id = job.captionID {
                        switch self.playbackStrategy {
                        case .complete: break
                        case .catchUp:
                            let backlog = max(self.speechQueue.estimatedDuration, now - job.queuedAtUptime)
                            spoken = SimultaneousPlayback.reducedFillers(job.text, backlog: backlog)
                        case .concise:
                            if let brief = try await self.briefing.take(id) { spoken = brief }
                            try Task.checkCancellation()
                            guard self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken),
                                  !self.invalidatedIDs.contains(id) else { return }
                        }
                        if spoken != job.text {
                            let label = self.playbackStrategy == .concise ? "AI 精简播报" : "智能追赶"
                            self.update(id) { $0.note = label + "，字幕和重播保留完整译文。" }
                        }
                    }
                    if let id = job.captionID { self.update(id) { $0.status = .speaking } }
                    self.latestMetrics.playbackQueueSeconds = ProcessInfo.processInfo.systemUptime - job.queuedAtUptime
                    let rate = SpeechPacing.rate(base: Float(self.speakingRate), queuedSeconds: self.speechQueue.estimatedDuration,
                                                 adaptive: self.adaptiveRateEnabled && (!simultaneous || self.playbackStrategy != .complete))
                    do {
                        try await self.audio.speak(spoken, language: self.target, rate: rate, onFirstBufferScheduled: { [weak self] in
                            guard let self, self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken) else { return }
                            let scheduled = ProcessInfo.processInfo.systemUptime
                            if let id = job.captionID {
                                self.scheduledAudioIDs.insert(id)
                                self.latestMetrics.firstInterpretation?.scheduled(id: id, at: scheduled)
                            }
                            self.latestMetrics.firstBufferScheduledSeconds = scheduled - job.committedAtUptime
                        })
                    } catch PipelineError.synthesisBacklog {
                        guard self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken) else { return }
                        guard let id = job.captionID else { throw PipelineError.synthesisBacklog }
                        self.markUnspoken(id, reason: "这段译音未播完，可在「补听」中重新收听。")
                        self.activeSpeechID = nil
                        continue
                    }
                    try Task.checkCancellation()
                    guard self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken) else { return }
                    if let id = job.captionID {
                        let briefed = simultaneous && self.playbackStrategy == .concise && spoken != job.text
                        self.update(id) { $0.status = briefed ? .briefed : .complete }
                    }
                    self.activeSpeechID = nil
                }
                guard self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken) else { return }
                self.speechTask = nil
                self.activeSpeechID = nil
                self.phase = self.pipelineTask == nil ? "正在听，等待下一个片段。" : "正在识别与翻译"
            } catch {
                guard self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken), !Task.isCancelled else { return }
                if self.audio.needsDeviceSwitch {
                    self.restartMicrophone()
                    return
                }
                if let id = self.activeSpeechID { self.update(id) { $0.status = .failed } }
                self.stop(reason: error.localizedDescription, failed: true)
            }
        }
    }

    private func cancelSpeechWorker() {
        speechEpoch.advance()
        speechTask?.cancel()
        speechTask = nil
        audio.stopSpeech()
        activeSpeechID = nil
    }

    private func markUnspoken(_ id: UUID, reason: String) {
        briefing.discard([id])
        guard let index = captions.firstIndex(where: { $0.id == id }),
              captions[index].status != .unspoken, captions[index].status != .superseded else { return }
        captions[index].status = .unspoken
        captions[index].note = reason
        skippedAudioCount += 1
        message = "播报未能覆盖全部内容：累计 \(skippedAudioCount) 段未完整播报，字幕已保留。"
    }

    private func trimBookkeeping() {
        var live = Set(captions.map(\.id))
        live.formUnion(committer.pendingIDs)
        live.formUnion(automaticInterpreter.pendingIDs)
        if let activeTranslationID { live.insert(activeTranslationID) }
        if let activeSpeechID { live.insert(activeSpeechID) }
        invalidatedIDs.formIntersection(live)
        subtitleOnlyIDs.formIntersection(live)
        scheduledAudioIDs.formIntersection(live)
    }

    private func trimCaptions() {
        var protected = Set(queue.items.map(\.id))
        protected.formUnion(speechQueue.items.compactMap(\.captionID))
        if let activeTranslationID { protected.insert(activeTranslationID) }
        if let activeSpeechID { protected.insert(activeSpeechID) }
        CaptionRetention.trim(&captions, protecting: protected)
        if originalReplayEnabled { originals.retain(Set(captions.lazy.filter { $0.status != .superseded }.map(\.id))) }
    }

    private func update(_ id: UUID, mutate: (inout Caption) -> Void) {
        guard let index = captions.firstIndex(where: { $0.id == id }) else { return }
        mutate(&captions[index])
    }
}
