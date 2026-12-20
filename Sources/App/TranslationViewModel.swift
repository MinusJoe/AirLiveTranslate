import AVFAudio
import Combine
import SwiftUI
import UIKit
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
    private var activityFlush: Task<Void, Never>?
    private var activityRows: [UUID: Date] = [:]
    @Published private(set) var lockScreenCaptions: LockScreenCaptions
    @Published private(set) var activityNotice = ""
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
    let voip = VoIPCallManager()
    @Published private(set) var languagePair: LiveLanguagePair
    @Published private(set) var automaticSource: Bool
    @Published private(set) var listeningTiming: ListeningTiming
    @Published private(set) var interpretationSpeed: InterpretationSpeed
    @Published private(set) var recognitionQuality: ListeningQuality
    @Published private(set) var noiseFilter: ListeningNoise
    private var listeningPace = ListeningPace()
    private var languageLock = ListeningLanguageLock()
    private var latestSpeechEnd: Double = 0
    @Published private(set) var speechPreset: WhisperPreset
    @Published var accentAssist: Bool { didSet { defaults.set(accentAssist, forKey: "live.accentAssist") } }
    @Published var enhanceHeadset: Bool { didSet { defaults.set(enhanceHeadset, forKey: "live.enhanceHeadset") } }
    @Published private(set) var translationMode: LiveTranslationMode
    @Published private(set) var inputDiagnostics = LiveInputDiagnostics()
    @Published private(set) var appliedGain: Float = 1
    @Published private(set) var inputHint: String?
    @Published private(set) var probeSeconds: Int?
    @Published private(set) var headsetProbe = HeadsetProbe()
    @Published private(set) var streamStatus = "尚未翻译"
    @Published private(set) var lastModelResponseSeconds: Double?
    @Published private(set) var providerNotice: String?
    private var preferenceObserver: AnyCancellable?
    private weak var monitoredCapture: BufferedMicrophoneAudio?
    let translationTool: TranslationTool
    var effectiveTranslationMode: LiveTranslationMode {
        guard modelPreferences.translationConnection(translationTool) != nil else { return .local }
        return translationMode
    }
    var liveConnection: MeetingConnection? {
        liveProfile.connection
    }
    var liveProfile: TranslationProfile {
        modelPreferences.catalog.profile(for: translationTool, localOnly: effectiveTranslationMode == .local)
    }
    private var canShowLocalDraft: Bool {
        listeningTiming == .clause
    }
    @Published private(set) var homeLanguage: AppLanguage
    var isBidirectional: Bool { automaticSource && target != homeLanguage }
    var direction: LiveDirection { automaticSource ? .automatic(target, home: homeLanguage) : .fixed(languagePair) }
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
    @Published var adaptiveRateEnabled: Bool { didSet { defaults.set(adaptiveRateEnabled, forKey: "live.adaptiveRate") } }
    @Published var playbackStrategy: SimultaneousPlayback {
        didSet { defaults.set(playbackStrategy.rawValue, forKey: "live.simultaneousPlayback") }
    }
    @Published var replaySpeed: ReplaySpeed {
        didSet { defaults.set(replaySpeed.rawValue, forKey: "live.replaySpeed") }
    }
    // Permission to retain original speech is deliberately not persisted.
    @Published private(set) var originalReplayEnabled = false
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
    @Published private(set) var dialogueOwnsAudio = false
    lazy var dialogue = DialogueCoordinator(listener: self, defaults: defaults)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        lockScreenCaptions = LockScreenCaptions.restored(from: defaults)
        _controlReceipts = Published(initialValue: ControlTapReceipt.restore(from: defaults))
        let savedPreferences = MeetingModelPreferences(defaults: defaults)
        modelPreferences = savedPreferences
        let pair = LiveLanguagePair.restore(defaults.stringArray(forKey: "live.languagePair"))
        languagePair = pair
        homeLanguage = LiveDirection.homeLanguage(from: defaults)
        if case .automatic = LiveDirection.restored(from: defaults) { automaticSource = true }
        else { automaticSource = false }
        speechPreset = defaults.string(forKey: "live.whisperPreset").flatMap(WhisperPreset.init(rawValue:)) ?? .base
        accentAssist = defaults.object(forKey: "live.accentAssist") as? Bool ?? true
        enhanceHeadset = defaults.object(forKey: "live.enhanceHeadset") as? Bool ?? true
        listeningTiming = ListeningTiming.restored(from: defaults)
        recognitionQuality = ListeningQuality.restored(defaults)
        noiseFilter = defaults.string(forKey: ListeningNoise.key).flatMap(ListeningNoise.init(rawValue:)) ?? .standard
        // Pin the previously active profile, including an explicit local override.
        // Selecting a different timing must never redirect speech to another service.
        let oldMode = defaults.string(forKey: "live.interpretationMode")
        let catalog = savedPreferences.catalog
        let legacyLive = oldMode == "live" || (oldMode == nil &&
            catalog.selectedModel(for: .live) != catalog.selectedModel(for: .simultaneous))
        let savedSlot = defaults.string(forKey: "live.profileSlot")
        let useLive = savedSlot.map { $0 == TranslationTool.live.rawValue } ?? legacyLive
        translationTool = useLive ? .live : .simultaneous
        if savedSlot == nil {
            defaults.set(useLive ? TranslationTool.live.rawValue : TranslationTool.simultaneous.rawValue,
                         forKey: "live.profileSlot")
        }
        let modeKey = useLive ? "live.unifiedTranslationMode" : "live.translationMode"
        translationMode = defaults.string(forKey: modeKey).flatMap(LiveTranslationMode.init(rawValue:)) ?? .provider
        interpretationSpeed = defaults.string(forKey: "live.interpretationSpeed").flatMap(InterpretationSpeed.init(rawValue:)) ?? .balanced
        sourceVariant = Self.preferredVariant(for: pair.source, in: defaults)
        captureSource = CaptureSource(rawValue: defaults.string(forKey: "live.microphone") ?? "") ?? .automatic
        let savedInput = LiveAudioInput(rawValue: defaults.string(forKey: "live.input") ?? "") ?? .microphone
        liveInput = savedInput == .appPlayback && !LiveAudioInput.supportsAppPlayback ? .microphone : savedInput
        outputSide = OutputSide(rawValue: defaults.string(forKey: "live.outputSide") ?? "") ?? .both
        adaptiveRateEnabled = defaults.object(forKey: "live.adaptiveRate") as? Bool ?? true
        if let data = defaults.data(forKey: "live.briefingService") {
            permittedBriefingService = try? JSONDecoder().decode(MeetingConnection.self, from: data)
        }
        playbackStrategy = defaults.string(forKey: "live.simultaneousPlayback").flatMap(SimultaneousPlayback.init(rawValue:)) ?? .catchUp
        replaySpeed = defaults.string(forKey: "live.replaySpeed").flatMap(ReplaySpeed.init(rawValue:)) ?? .normal
        let rate = defaults.object(forKey: "live.speakingRate") as? Double ?? 0.5
        speakingRate = (0.35...0.6).contains(rate) ? rate : 0.5
        preferenceObserver = modelPreferences.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        notebook.observe(minutes)
    }

    private static func preferredVariant(for language: AppLanguage, in defaults: UserDefaults) -> SpeechVariant {
        guard let id = defaults.string(forKey: "live.region." + language.rawValue),
              let variant = SpeechVariant(rawValue: id), variant.language == language else { return .defaultVariant(for: language) }
        return variant
    }

    func selectLanguagePair(_ pair: LiveLanguagePair) {
        selectDirection(.fixed(pair))
    }

    func selectTiming(_ timing: ListeningTiming) {
        guard canConfigure, listeningTiming != timing else { return }
        listeningTiming = timing
        defaults.set(timing.rawValue, forKey: ListeningTiming.key)
    }

    func selectInterpretationSpeed(_ speed: InterpretationSpeed) {
        guard canConfigure, interpretationSpeed != speed else { return }
        interpretationSpeed = speed
        defaults.set(speed.rawValue, forKey: "live.interpretationSpeed")
    }

    func selectRecognitionQuality(_ quality: ListeningQuality) {
        guard canConfigure else { return }
        recognitionQuality = quality
        defaults.set(quality.rawValue, forKey: ListeningQuality.key)
    }

    func selectNoiseFilter(_ filter: ListeningNoise) {
        guard canConfigure else { return }
        noiseFilter = filter
        defaults.set(filter.rawValue, forKey: ListeningNoise.key)
    }

    func selectSpeechPreset(_ preset: WhisperPreset) {
        guard canConfigure, speechPreset != preset else { return }
        speechPreset = preset
        defaults.set(preset.rawValue, forKey: "live.whisperPreset")
        multilingual = nil
        if automaticSource { invalidatePreparation() }
    }

    func selectTranslationMode(_ mode: LiveTranslationMode) {
        guard canConfigure, translationMode != mode else { return }
        translationMode = mode
        defaults.set(mode.rawValue, forKey: translationTool == .live ? "live.unifiedTranslationMode" : "live.translationMode")
        invalidatePreparation()
    }

    func selectHomeLanguage(_ language: AppLanguage) {
        guard canConfigure, language != homeLanguage, dialogue.canConfigureDialogue else { return }
        if automaticSource {
            // Keep one-way listening one-way. Choosing the second side swaps a pair.
            let next = target == homeLanguage ? language : (target == language ? homeLanguage : target)
            selectDirection(.automatic(next, home: language))
        } else {
            updateHomeLanguage(language)
        }
    }

    private func updateHomeLanguage(_ language: AppLanguage) {
        guard language != homeLanguage else { return }
        let previous = homeLanguage
        homeLanguage = language
        defaults.set(language.rawValue, forKey: "live.homeLanguage")
        dialogue.homeChanged(from: previous)
    }

    func selectDirection(_ choice: LiveDirection) {
        guard canConfigure, choice != direction else { return }
        let pair = choice.storedPair(previous: languagePair)
        guard pair.source != pair.target else { return }
        if case .automatic(_, let home) = choice {
            automaticSource = true
            updateHomeLanguage(home)
        } else { automaticSource = false }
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

    private var nearbyOwnsAudio = false

    func reserveNearbyAudio() -> Bool {
        guard canConfigure, reserveDialogueAudio() else { return false }
        nearbyOwnsAudio = true
        return true
    }

    func releaseNearbyAudio() {
        guard nearbyOwnsAudio else { return }
        nearbyOwnsAudio = false
        releaseDialogueAudio()
    }

    func reserveDialogueAudio() -> Bool {
        guard !nearbyOwnsAudio else { return false }
        guard !isRunning, !isBusy, !isReplaying else { return false }
        stopPronunciation()
        dialogueOwnsAudio = true
        return true
    }

    func releaseDialogueAudio() { if !nearbyOwnsAudio { dialogueOwnsAudio = false } }
    @Published private(set) var state: SessionState = .idle {
        didSet {
            if isBusy || isRunning { stopPronunciation() }
            let wasCapturing = oldValue == .buffering || oldValue == .listening
            guard wasCapturing != inputActive else { return }
            if inputActive {
                intervalStart = audioOriginUptime > 0 ? audioOriginUptime : ProcessInfo.processInfo.systemUptime
            } else {
                previousDuration = listeningDuration
                intervalStart = nil
            }
        }
    }
    // Only the status label ticks. Pauses and model setup do not advance the clock.
    private var previousDuration: TimeInterval = 0
    private var intervalStart: TimeInterval?
    var listeningDuration: TimeInterval {
        guard let intervalStart else { return previousDuration }
        return previousDuration + max(0, ProcessInfo.processInfo.systemUptime - intervalStart)
    }
    @Published private(set) var message = "开始听译时会检查语言资源和音频设备。"
    @Published private(set) var snapshot = AudioSnapshot()
    @Published private(set) var captions: [Caption] = [] {
        didSet { cachedParagraphs = nil; scheduleActivityUpdate() }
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
    private var missingPreviewPacks: Set<LiveLanguagePair> = []
    private var nextSystemPreview: ContinuousClock.Instant?
    private lazy var previewTranslator = LocalPreviewTranslator(translate: { [weak self] input in
        guard let self else { throw CancellationError() }
        let pair = LiveLanguagePair(source: input.source, target: input.target)
        guard !self.missingPreviewPacks.contains(pair) else { throw CancellationError() }
        // Apple Speech can revise a word many times between two Whisper
        // windows. Coalesce these updates without delaying committed phrases.
        if !self.automaticSource, let next = self.nextSystemPreview, next > ContinuousClock.now {
            try await Task.sleep(until: next, clock: .continuous)
        }
        try Task.checkCancellation()
        guard self.canShowLocalDraft, self.queue.items.isEmpty,
              self.activeTranslationID == nil || (self.activeLiveConnection != nil && self.localAssistTask == nil)
        else { throw CancellationError() }
        if !self.automaticSource {
            let response = self.listeningPace.response(self.interpretationSpeed, at: self.latestSpeechEnd)
            self.nextSystemPreview = ContinuousClock.now.advanced(by: response.systemPreviewInterval)
        }
        if self.previewPool == nil { self.previewPool = try TextTranslationPool(connection: nil, use: .live, contextual: false) }
        guard let pool = self.previewPool else { throw CancellationError() }
        do {
            return try await pool.translate(input.original, from: input.source, to: input.target)
        } catch let error as MissingTranslationPack {
            // Never prompt for or repeatedly query a pack just for a draft.
            if !Task.isCancelled { self.missingPreviewPacks.insert(pair) }
            throw error
        }
    }, cancelSession: { [weak self] in
        self?.previewPool?.cancel()
        self?.previewPool = nil
    }, display: { [weak self] text in
        guard let self else { return }
        self.draftTranslation = text
        if !text.isEmpty { self.latestMetrics.localDraftsShown += 1 }
    })
    @Published private(set) var pendingCount = 0 { didSet { scheduleActivityUpdate() } }
    @Published private(set) var pendingSpeechCount = 0 { didSet { scheduleActivityUpdate() } }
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
    @Published private(set) var isReplaying = false { didSet { scheduleActivityUpdate() } }
    @Published private(set) var replayMessage = ""
    @Published private(set) var replayNotice: String?
    private var replayNoticeTask: Task<Void, Never>?

    private let audio = AudioController()
    private var pronunciationTask: Task<Void, Never>?
    @Published private(set) var pronunciationID: UUID?

    func stopPronunciation() {
        guard pronunciationID != nil else { return }
        pronunciationID = nil
        pronunciationTask?.cancel()
        pronunciationTask = nil
        audio.stop()
    }

    func pronounce(_ text: String, language: AppLanguage, onFailure: @escaping @MainActor (String) -> Void) {
        stopPronunciation()
        guard canConfigure else {
            onFailure("当前正在听译或播放，请先暂停再朗读。")
            return
        }
        let parts = ReplayPolicy.chunks(for: text)
        guard !parts.isEmpty else { return }
        let id = UUID()
        let privateOutput = AudioController.headphonesSelected
        pronunciationID = id
        pronunciationTask = Task { [weak self] in
            guard let self, pronunciationID == id, !Task.isCancelled else { return }
            defer {
                if pronunciationID == id {
                    pronunciationID = nil
                    pronunciationTask = nil
                    audio.stop()
                }
            }
            do {
                guard canConfigure else { return }
                try await audio.configurePronunciation(requestedHeadphones: privateOutput) { [weak self] reason in
                    guard let self, self.pronunciationID == id else { return }
                    self.stopPronunciation()
                    onFailure(reason)
                }
                for part in parts {
                    try Task.checkCancellation()
                    guard pronunciationID == id, canConfigure else { return }
                    try await audio.speak(part, language: language, rate: Float(speakingRate))
                }
            } catch {
                if pronunciationID == id && !Task.isCancelled { onFailure(error.localizedDescription) }
            }
        }
    }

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

    /// A legacy choice of local summarization does not grant online access.
    @Published private(set) var permittedBriefingService: MeetingConnection?
    var briefingService: MeetingConnection? {
        guard !modelPreferences.travelLocalOnly, effectiveTranslationMode != .local else { return nil }
        return liveConnection
    }

    func permitCurrentBriefing(_ enabled: Bool) {
        guard canConfigure else { return }
        permittedBriefingService = enabled ? briefingService : nil
        if let permittedBriefingService, let data = try? JSONEncoder().encode(permittedBriefingService) {
            defaults.set(data, forKey: "live.briefingService")
        } else { defaults.removeObject(forKey: "live.briefingService") }
    }
    private var speechAgeLimit: Double {
        playbackStrategy.ageLimit
    }
    private var invalidatedIDs: Set<UUID> = []
    private var subtitleOnlyIDs: Set<UUID> = []
    private var scheduledAudioIDs: Set<UUID> = []
    private var activeTranslationID: UUID?
    private var localAssistTask: Task<Void, Never>?
    private var localAssistPool: TextTranslationPool?
    private var localAssistResult: (id: UUID, text: String)?
    private var streamingAudioID: UUID?
    private var streamLead = StreamSpeechLead()
    private var activeSpeechID: UUID? { activeSpeechJob?.captionID ?? streamingAudioID }
    private var activeSpeechJob: SpeechJob?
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
    private var replayMode: ListeningReplayMode?
    private var replayExclusions: Set<UUID> = []
    private var replayHandoff: TimeInterval?
    private var liveReplayID: UUID?
    var replayingWhileListening: Bool { isReplaying && liveReplayID != nil }
    private var audioOrigin = Date()
    private var audioOriginUptime: TimeInterval = 0
    let notebook = ListeningNotebook()
    private let listeningAlerts = ListeningAlerts()
    private var minutes = MeetingMinutes() {
        didSet { notebook.observe(minutes) }
    }
    private var finishedMinutes: MeetingMinutes?
    @Published private(set) var removedCaptionID: UUID?
    private var removedCaption: (session: UUID, item: Caption, line: MeetingLine, position: Int, tail: Int)?
    private var undoDeadline: Task<Void, Never>?

    func canDeleteCaption(_ row: Caption) -> Bool {
        !row.isProvisional && ![CaptionStatus.waiting, .translating, .superseded, .unconfirmed].contains(row.status)
            && minutes.index(of: row.id) != nil && !committer.pendingIDs.contains(row.id)
            && !automaticInterpreter.pendingIDs.contains(row.id)
    }

    func deleteCaption(_ id: UUID) {
        guard let i = captions.firstIndex(where: { $0.id == id }), canDeleteCaption(captions[i]),
              let slot = minutes.index(of: id), let line = minutes.removeTurn(id) else { return }
        if replayExclusions.contains(id) { stopReplay(resumeLiveAudio: false) }
        if activeSpeechID == id { cancelSpeechWorker() }
        briefing.discard([id])
        _ = speechQueue.remove(captionIDs: [id])
        pendingSpeechCount = speechQueue.items.count
        translationPool?.resetContext()
        let row = captions.remove(at: i)
        originals.retain(Set(captions.map(\.id)))
        activityRows[id] = nil
        if isRunning { publishActivity(); drainSpeech(token: epoch.value) }
        forgetDeletedCaption()
        removedCaptionID = id
        removedCaption = (minutes.id, row, line, slot, captions.count - i)
        undoDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.forgetDeletedCaption()
        }
    }

    func undoDeleteCaption() {
        guard let snapshot = removedCaption, snapshot.session == minutes.id,
              minutes.index(of: snapshot.item.id) == nil else { return }
        let appended = max(0, minutes.lines.count - snapshot.position - snapshot.tail)
        minutes.restoreTurn(snapshot.line, at: snapshot.position)
        var row = snapshot.item
        if row.status == .speaking || row.status == .readyToSpeak {
            row.status = .unspoken
            row.note = "已恢复，点按可回听译文。"
        }
        captions.insert(row, at: max(0, captions.count - snapshot.tail - appended))
        forgetDeletedCaption()
    }

    private func forgetDeletedCaption() {
        undoDeadline?.cancel()
        undoDeadline = nil
        removedCaption = nil
        removedCaptionID = nil
    }
    var readableMinutes: MeetingMinutes { minutes.lines.isEmpty ? (finishedMinutes ?? minutes) : minutes }
    var minutesForReview: MeetingMinutes {
        if minutes.lines.isEmpty, let finishedMinutes { return finishedMinutes }
        return notebook.snapshot(minutes)
    }
    var hasEarlierReading: Bool {
        guard let first = minutes.lines.first else { return false }
        return !captions.contains { $0.id == first.id } || minutes.lines.count > captions.count
    }

    var languageKey: String {
        "\(automaticSource ? "auto-" + homeLanguage.rawValue + "-" + speechPreset.rawValue : sourceVariant.rawValue)>\(target.rawValue):\(effectiveTranslationMode.rawValue)"
    }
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
    var canSelectMicrophone: Bool { liveInput.usesMicrophone && (canConfigure || inputActive) }
    var microphoneLabel: String {
        if inputActive, let mic = snapshot.microphone {
            if !snapshot.output.isHeadphones { return "iPhone · 仅字幕" }
            return mic == .phone ? "手机收音 · 耳机播报" : snapshot.inputModeLabel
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
        guard liveInput.usesMicrophone, isRunning || state == .buffering || state == .starting else { return }
        guard activeLiveConnection == liveConnection else {
            stop(reason: "翻译服务已变更，请点继续听译确认。")
            return
        }
        stopReplay(reason: "正在切换音频设备，回听已停止。", resumeLiveAudio: false)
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
    var listeningWithoutHeadphones: Bool { inputActive && liveInput.usesMicrophone && !snapshot.output.isHeadphones }

    func canReplay(_ caption: Caption) -> Bool { ReplayPolicy.canReplay(caption) }

    func setOriginalReplayEnabled(_ enabled: Bool) {
        if enabled {
            guard canConfigure, liveInput.usesMicrophone else { return }
            originalReplayEnabled = true
        } else {
            if let replayMode, replayMode != .translation { stopReplay(reason: "原声缓存已清除。") }
            originals.clear()
            originalReplayEnabled = false
        }
    }

    func hasOriginal(_ caption: Caption) -> Bool {
        originalReplayEnabled && (!inputActive || (liveInput.usesMicrophone && activeControlReceipt == nil))
            && !caption.isProvisional && caption.status != .superseded
            && caption.status != .unconfirmed && originals.contains(caption.id)
    }

    func cachedSpeech(_ id: UUID) -> [Float]? {
        guard let row = captions.first(where: { $0.id == id }), hasOriginal(row) else { return nil }
        return originals.clip(id)?.map { Float($0) / 32767 }
    }

    func requestListeningReplay(_ id: UUID, mode: ListeningReplayMode, following: Bool = false) {
        guard !dialogueOwnsAudio, !isBusy else { return }
        let request = ListeningReplayRequest(id: id, mode: mode, epoch: epoch.value, following: following)
        performListeningReplay(request)
    }

    func performListeningReplay(_ request: ListeningReplayRequest) {
        guard epoch.accepts(request.epoch), !isBusy, !dialogueOwnsAudio else { return }
        guard AudioController.headphonesSelected else {
            reportReplayIssue("请连接耳机后回听。")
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
            reportReplayIssue("这句原声已超出缓存范围或尚未定稿。")
            message = replayMessage
            return
        }
        if request.mode == .alternating && !canReplay(caption) {
            reportReplayIssue("这句暂时没有可播放的译文。")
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
        let localTranslation = liveConnection == nil
        let automatic = automaticSource
        let preset = speechPreset
        let required = ModelResource.live(variant: variant, target: pair.target, localTranslation: localTranslation,
                                          automatic: automatic, preset: preset)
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
                if modelPreferences.travelLocalOnly,
                   let missing = required.first(where: { modelLibrary.states[$0] != .installed }) {
                    throw PipelineError.message("离线模式缺少 \(missing.title)。请在「翻译 → 旅行包」或模型中心准备。")
                }
                let cached = modelLibrary.states[.whisper(preset)]
                if automatic, cached != .installed, cached != .cached {
                    let joining: Bool
                    if case .preparing = cached { joining = true } else { joining = false }
                    guard preset == .base || joining else {
                        throw PipelineError.message("请先在「模型 → 本机资源」下载 \(preset.label)，或切回 Whisper Base。")
                    }
                    let manager = try await modelLibrary.loadWorldSpeech(preset)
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

    /// Explicit foreground-only level check. No recognizer, archive, model
    /// request or playback is started; the user's input preference is unchanged.
    func checkHeadsetSignal() {
        guard canConfigure, controlRequest == nil, liveInput.usesMicrophone else { return }
        let token = epoch.advance()
        let cleanup = cleanupTask
        state = .checking
        headsetProbe = HeadsetProbe()
        snapshot = AudioSnapshot()
        inputLevel = 0
        probeSeconds = 0
        message = "正在单独连接耳机远场麦克风…"
        launchTask = Task { [weak self] in
            guard let self else { return }
            await cleanup?.value
            var connecting = false
            do {
                try Task.checkCancellation()
                try await self.requireMicrophonePermission()
                guard self.epoch.accepts(token), self.probeSeconds != nil else { return }
                connecting = true
                let fifo = try await self.audio.startListening(source: .headset, side: .both, onDeviceChange: { [weak self] in
                    guard let self, self.epoch.accepts(token) else { return }
                    self.snapshot = AudioSnapshot()
                    self.cancelProbe("测试时耳机路由已变化，请重新测试。")
                }, onLevel: { [weak self] value in
                    guard let self, self.epoch.accepts(token), self.probeSeconds != nil else { return }
                    self.inputLevel = value
                    self.headsetProbe.sample(value, decibels: self.audio.rawInputDB)
                }, onFailure: { [weak self] reason in
                    guard let self, self.epoch.accepts(token) else { return }
                    self.snapshot = self.audio.snapshot.farFieldEnabled ? AudioSnapshot() : self.audio.snapshot
                    self.cancelProbe(reason)
                })
                let drain = Task {
                    var reader = fifo.makeReader()
                    while !Task.isCancelled, let _ = try? await reader.next() { }
                }
                defer { drain.cancel(); fifo.discard() }
                try Task.checkCancellation()
                guard self.epoch.accepts(token) else { return }
                self.snapshot = self.audio.snapshot
                self.message = "保持手机在远处，在耳机附近以正常音量播放英文。"
                for second in (1...10).reversed() {
                    self.probeSeconds = second
                    try await Task.sleep(for: .seconds(1))
                    guard self.epoch.accepts(token) else { return }
                }
                self.cancelProbe(self.headsetProbe.result)
            } catch {
                guard self.epoch.accepts(token), !Task.isCancelled else { return }
                self.snapshot = connecting && !self.audio.snapshot.farFieldEnabled ? self.audio.snapshot : AudioSnapshot()
                self.cancelProbe(error.localizedDescription)
            }
        }
    }

    func cancelProbe(_ reason: String = "已停止测试。") {
        guard probeSeconds != nil else { return }
        epoch.advance()
        launchTask?.cancel()
        launchTask = nil
        audio.stop()
        inputLevel = 0
        probeSeconds = nil
        state = .idle
        message = reason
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

    func start(approved: TranslationProfile? = nil) {
        guard canConfigure, resourcesReady, source != target, liveProfile.allowsStart(approved: approved) else { return }
        launchSession(switchingMicrophone: false)
    }

    func pauseFromActivity(_ id: String) {
        if dialogue.endFromActivity(id) { return }
        guard controlActivity.sessionID == id else { return }
        stop(reason: "已暂停听译。")
    }

    func selectLockDisplay(_ mode: LockScreenCaptions) {
        guard lockScreenCaptions != mode else { return }
        lockScreenCaptions = mode
        activityRows.removeAll()
        defaults.set(mode.rawValue, forKey: "live.lockCaptions")
        activityNotice = ""
        activityFlush?.cancel()
        activityFlush = nil
        if dialogueOwnsAudio { dialogue.displayChanged(); return }
        if mode == .off && !controlActivity.startedFromControl {
            controlActivity.finish(failed: false)
        } else if state == .buffering {
            startOptionalActivity()
            controlActivity.show(.buffering)
        } else if isRunning {
            startOptionalActivity()
            publishActivity()
        } else if mode == .off || mode == .status {
            controlActivity.show(.connecting)
        }
    }

    private func startOptionalActivity() {
        guard lockScreenCaptions != .off, controlActivity.sessionID == nil else { return }
        do {
            _ = try controlActivity.begin(fromControl: false) { [weak self] id in
                guard let self, self.controlActivity.sessionID == id else { return }
                // Removing a display that was optional must not stop an
                // in-app session. Explicit pause buttons still stop it.
                self.activityFlush?.cancel()
                self.activityFlush = nil
                self.activityRows.removeAll()
                self.controlActivity.finish(failed: false)
                self.activityNotice = "实时活动已关闭，App 内听译继续。"
            }
            activityNotice = ""
        } catch {
            // Optional when started in the app. Never fail microphone capture
            // just because the lock screen is unavailable or disabled.
            activityNotice = "未能显示实时活动，请在系统设置中检查 VoxTranslate 的实时活动权限。"
        }
    }

    private func scheduleActivityUpdate() {
        guard isRunning, let session = controlActivity.sessionID, activityFlush == nil else { return }
        activityFlush = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard let self, self.controlActivity.sessionID == session else { return }
            self.activityFlush = nil
            if self.isRunning { self.publishActivity() }
        }
    }

    private func publishActivity() {
        guard controlActivity.sessionID != nil else { return }
        let preview = lockScreenCaptions.preview(in: captions, expiresByID: activityRows)
        let from = preview?.source?.name ?? sourceLabel
        let to = preview?.target ?? target
        controlActivity.show(.listening, direction: from + " → " + to.name,
                             pending: pendingCount + pendingSpeechCount, replaying: replayingWhileListening,
                             simultaneous: listeningTiming == .clause, preview: preview,
                             handsFree: liveInput == .handsFreeCall)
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

    func startHandsFreeCallFromControl(confirm: @escaping @MainActor (MeetingConnection) async throws -> Void) async throws {
        if inputActive || state == .starting {
            stop(reason: "已从快捷指令暂停听译。")
            return
        }
        liveInput = .handsFreeCall
        defaults.set(LiveAudioInput.handsFreeCall.rawValue, forKey: "live.input")
        try await toggleFromControl(origin: .shortcut, confirm: confirm)
    }

    private func updateControlReceipt(_ id: UUID, status: String) {
        guard let index = controlReceipts.firstIndex(where: { $0.id == id }) else { return }
        controlReceipts[index].status = status
    }

    func toggleFromControl(origin: ControlEntry = .tile, confirm: @MainActor (MeetingConnection) async throws -> Void) async throws {
        let receipt = recordControl(origin, status: "主 App 已收到点按")
        func report(_ status: String) {
            updateControlReceipt(receipt.id, status: status)
        }
        do {
            try await handleControlTap(receiptID: receipt.id, foreground: origin == .foregroundShortcut,
                                       confirm: confirm, report: report)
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

    private func handleControlTap(receiptID: UUID, foreground: Bool, confirm: @MainActor (MeetingConnection) async throws -> Void,
                                  report: (String) -> Void) async throws {
        guard !dialogueOwnsAudio, !isReplaying || replayingWhileListening else { throw ControlReadinessError("请先结束当前对话或重播。") }
        guard liveInput.usesMicrophone else { throw ControlReadinessError("控制中心用于麦克风听译。其他 App 音频需要在 VoxTranslate 中确认系统共享。") }
        if inputActive || state == .starting {
            stop(reason: "已从控制中心暂停听译。")
            report("已暂停听译")
            return
        }
        guard canConfigure, controlRequest == nil else { throw ControlReadinessError("VoxTranslate 正在准备，请稍后再试。") }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw ControlReadinessError("请先在 VoxTranslate 中开始一次麦克风听译，允许使用麦克风。")
        }
        let request = UUID()
        controlRequest = request
        defer { if controlRequest == request { controlRequest = nil } }
        let previousEpoch = epoch.value
        let key = languageKey
        let mode = listeningTiming
        let profile = liveProfile
        let remote = profile.connection
        func validateRequest() throws {
            try Task.checkCancellation()
            guard controlRequest == request, epoch.accepts(previousEpoch), canConfigure, liveInput.usesMicrophone,
                  listeningTiming == mode, languageKey == key, liveProfile == profile else { throw CancellationError() }
        }
        guard automaticSource || sourceVariant.language == source else { throw ControlReadinessError("请先在 VoxTranslate 中选择识别地区。") }
        let required = ModelResource.live(variant: sourceVariant, target: target, localTranslation: remote == nil,
                                          automatic: automaticSource, preset: speechPreset)
        report("检查语种资源")
        await modelLibrary.refresh(required)
        try validateRequest()
        for resource in required {
            let state = modelLibrary.states[resource]
            guard state == .installed || state == .cached else {
                throw ControlReadinessError("请先在 VoxTranslate 的模型中心准备「\(resource.title)」。")
            }
        }
        if let remote {
            report("等待系统确认")
            try await confirm(remote)
            try validateRequest()
        }
        let requiredID: String?
        if foreground {
            report("等待主 App 打开")
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while UIApplication.shared.applicationState != .active && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                try validateRequest()
            }
            guard UIApplication.shared.applicationState == .active else {
                throw ControlReadinessError("请解锁并打开 VoxTranslate 后重试。")
            }
            requiredID = nil
        } else {
            report("创建实时活动")
            requiredID = try controlActivity.begin { [weak self] in self?.pauseFromActivity($0) }
        }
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
                guard activeControlReceipt == receiptID,
                      requiredID == nil || controlActivity.sessionID == requiredID else {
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
            if activeControlReceipt == receiptID { stop(reason: error.localizedDescription, failed: !(error is CancellationError)) }
            throw error
        }
    }

    private func launchSession(switchingMicrophone: Bool) {
        originals.close(generation: captureGeneration)
        briefing.reset()
        switchingLiveRoute = switchingMicrophone
        if !switchingMicrophone { providerNotice = nil }
        replayMessage = ""
        let token = switchingMicrophone ? epoch.value : epoch.advance()
        let generation = UUID()
        captureGeneration = generation
        let requestedSource = source
        let requestedVariant = sourceVariant
        let simultaneous = listeningTiming == .clause
        let speed: InterpretationSpeed = simultaneous ? interpretationSpeed : .balanced
        let quality = recognitionQuality
        let noise: ListeningNoise = liveInput.usesMicrophone ? noiseFilter : .off
        let pace = ListeningPace()
        listeningPace = pace
        languageLock = ListeningLanguageLock()
        latestSpeechEnd = 0
        let requestedLowLatency = simultaneous
        let requestedDirection = direction
        let requestedTarget = requestedDirection.primaryTarget
        let requestedCapture = captureSource
        let automatic = automaticSource
        let requestedInput = liveInput
        let profile = liveProfile
        let remote = profile.connection
        let preset = speechPreset
        let useAccentAssist = accentAssist
        inputDiagnostics = LiveInputDiagnostics()
        monitoredCapture = nil
        inputHint = nil
        inputLevel = 0
        appliedGain = 1
        activeLiveConnection = remote
        let requestedSide = outputSide
        state = .starting
        controlActivity.show(.connecting)
        if switchingMicrophone { reportControlStage("正在切换音频设备") }
        if switchingMicrophone { message = "正在切换音频设备…" }
        else {
            switch requestedInput {
            case .appPlayback: message = "正在连接耳机，稍后请在系统窗口确认共享。"
            case .handsFreeCall: message = "正在准备通话免提收音。请先在系统通话中打开免提。"
            case .microphone: message = "正在连接麦克风。看到“已收音”后即可讲话。"
            }
        }
        draft = ""
        previewTranslator.clear(release: true)
        nextSystemPreview = nil
        missingPreviewPacks.removeAll()
        previewTranslator.onIncrement = { [weak self] in self?.latestMetrics.incrementalDrafts += 1 }
        committer = StreamingCommitter(timing: listeningTiming, language: requestedSource, speed: speed, pace: pace)
        automaticInterpreter = AutomaticInterpretationStream(speed: speed, pace: pace)
        if !switchingMicrophone {
            latestSessionCaptionID = nil
            activityRows.removeAll()
            activityNotice = ""
            queue.removeAll()
            speechQueue = playbackStrategy.queue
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
                guard self.epoch.accepts(token), self.captureGeneration == generation else { return }
                let capturedSeconds = capture.capturedSeconds
                self.monitoredCapture = capture
                let headsetInput = requestedInput.usesMicrophone && self.snapshot.microphone == .headset
                let amplify = headsetInput && self.enhanceHeadset
                capture.configureNoise(noise)
                self.latestMetrics.voiceDetector = "基础检测"
                if requestedInput.usesMicrophone, noise != .off,
                   let detector = LiveVoiceMonitor(mode: noise, report: { [weak self] status in
                       guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                       self.latestMetrics.voiceDetector = status
                   }) {
                    self.latestMetrics.voiceDetector = "基础检测 · 正在准备 Silero"
                    capture.attachVoiceMonitor(detector)
                    detector.start(library: self.modelLibrary, offline: self.modelPreferences.travelLocalOnly)
                }
                if amplify { capture.enableHeadsetEnhancement() }
                if self.originalReplayEnabled, requestedInput.usesMicrophone, self.activeControlReceipt == nil,
                   self.captureGeneration == generation,
                   let recorder = LivePlaybackRecorder(archive: self.originals, generation: generation) {
                    capture.enableOriginalPlayback(recorder)
                }
                self.audioOrigin = Date().addingTimeInterval(-capturedSeconds)
                self.audioOriginUptime = ProcessInfo.processInfo.systemUptime - capturedSeconds
                self.state = .buffering
                if !switchingMicrophone { self.startOptionalActivity() }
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
                    self.lastModelResponseSeconds = nil
                    self.translationPool = try TextTranslationPool(connection: remote, use: .live, simultaneous: simultaneous,
                                                                  instructions: profile.instructions, automaticFallback: profile.automaticFallback)
                }
                self.streamStatus = self.translationPool?.streamStatus ?? "尚未翻译"
                if automatic {
                    let recognizer: MultilingualSpeech
                    if let ready = self.multilingual { recognizer = ready }
                    else {
                        if self.modelPreferences.travelLocalOnly && !WhisperSpeech.hasLocalAssets(preset) {
                            self.preparedKey = nil
                            throw PipelineError.message("本机识别文件不可用，请在旅行包重新准备。")
                        }
                        let manager = try await self.modelLibrary.loadWorldSpeech(preset)
                        try Task.checkCancellation()
                        recognizer = MultilingualSpeech(whisper: manager)
                        self.multilingual = recognizer
                    }
                    try Task.checkCancellation()
                    guard self.epoch.accepts(token), self.captureGeneration == generation else { return }
                    self.actualLocaleIdentifier = "等待识别语种"
                    self.state = .listening
                    self.publishActivity()
                    self.reportControlStage("已开始听译")
                    self.phase = "正在自动识别语种"
                    self.message = self.snapshot.detail
                    try await recognizer.listen(to: capture, fast: requestedLowLatency, simultaneous: simultaneous, speed: speed,
                                                farField: amplify, accentAssist: useAccentAssist,
                                                quality: quality, noiseMode: requestedInput.usesMicrophone ? noise : .standard,
                                                pace: simultaneous ? pace : nil,
                                                canSplit: { [weak self] in
                        guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return false }
                        return !simultaneous || self.automaticInterpreter.pendingIDs.isEmpty
                    },
                                                onWindow: { [weak self] began in
                        guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                        self.inputDiagnostics.window(began)
                    }) { [weak self] update, source in
                        guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                        if !update.text.isEmpty, capture.detectedNoise(update) {
                            if update.isFinal {
                                self.latestMetrics.rejectedNoise += 1
                                if simultaneous {
                                    let batch = self.automaticInterpreter.process(update.silenced, source: nil,
                                        target: requestedTarget, now: ProcessInfo.processInfo.systemUptime)
                                    self.publish(batch, originalLanguage: nil, destination: requestedTarget, token: token)
                                }
                            }
                            return
                        }
                        guard self.languageLock.accepts(update, language: source) else {
                            self.latestMetrics.heldLanguageChanges += 1
                            return
                        }
                        if update.reviewed { self.latestMetrics.reviewedWindows += 1 }
                        var update = update.applyingTerminology(for: source)
                        if update.capturedSeconds == nil { update.capturedSeconds = capture.capturedSeconds }
                        if !update.text.isEmpty {
                            self.inputDiagnostics.received(at: ProcessInfo.processInfo.systemUptime, final: update.isFinal)
                            self.inputHint = nil
                        }
                        // A rejected final must revoke speculative subtitles without
                        // changing the displayed language or starting a translation.
                        if !update.text.isEmpty { self.actualLocaleIdentifier = source?.name ?? "未确定" }
                        guard update.text.count <= 12_000 else {
                            self.stop(reason: "识别片段过长，听译已暂停。", failed: true)
                            return
                        }
                        let destination = requestedDirection.destination(for: source)
                        let batch: CommitBatch
                        if simultaneous {
                            self.observePace(update, language: source)
                            batch = self.automaticInterpreter.process(update, source: source, target: destination,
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
                        self.publish(batch, originalLanguage: source, destination: destination, token: token)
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
                try await self.speech.start(variant: requestedVariant, lowLatency: requestedLowLatency,
                                            speed: quality.recognition, pace: simultaneous ? pace : nil,
                                            onLocale: { [weak self] locale in
                    guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                    self.actualLocaleIdentifier = locale
                }, audio: capture,
                onResult: { [weak self] update in
                    guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                    if !update.text.isEmpty, capture.detectedNoise(update) {
                        if update.isFinal {
                            self.latestMetrics.rejectedNoise += 1
                            self.receive(update.silenced, token: token)
                        }
                        return
                    }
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
                self.publishActivity()
                self.reportControlStage("已开始听译")
                self.phase = requestedLowLatency ? "正在听译，稳定的句子或分句可以先播。" : "正在听译，等待识别定稿。"
                self.message = requestedInput == .appPlayback
                    ? "请在其他 App 播放内容，回到 VoxTranslate 可查看字幕。如果播放器有声音但输入电平一直为零，内容可能限制捕获。"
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
                let receipt = self.activeControlReceipt
                self.stop(reason: error.localizedDescription, failed: true)
                if let receipt, let readiness = error as? ControlReadinessError {
                    self.updateControlReceipt(receipt, status: readiness.reason)
                }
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
            if input == .microphone {
                let now = ProcessInfo.processInfo.systemUptime
                self.inputDiagnostics.measure(value, at: now, decibels: self.audio.rawInputDB)
                self.appliedGain = self.monitoredCapture?.headsetGain ?? 1
                let hint = self.snapshot.microphone == .headset && self.isRunning
                    ? self.inputDiagnostics.warning(at: now, automatic: self.automaticSource) : nil
                if self.inputHint != hint { self.inputHint = hint }
            }
            self.inputLevel = value
        }
        let stopped: @MainActor (String, Bool) -> Void = { [weak self] reason, failed in
            guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
            self.snapshot = self.audio.snapshot
            self.stop(reason: reason, failed: failed)
        }
        switch input {
        case .microphone, .handsFreeCall:
            let fromControl = controlActivity.startedFromControl
            if fromControl {
                guard controlActivity.permitsCapture else { throw PipelineError.message("实时活动已结束，请重新点按听译控件。") }
                guard AVAudioApplication.shared.recordPermission == .granted else { throw PipelineError.message("请在系统设置中允许 VoxTranslate 使用麦克风。") }
            } else { try await requireMicrophonePermission() }
            try Task.checkCancellation()
            let requireForeground = activeControlReceipt != nil && !fromControl && !switchingLiveRoute
            if input == .handsFreeCall {
                let capture = try await audio.startPhoneHandsFree(side: side, beforeStart: { [weak self] in
                    guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { throw CancellationError() }
                    if requireForeground, UIApplication.shared.applicationState != .active {
                        throw ControlReadinessError("前台快捷指令需保持 VoxTranslate 打开至收音开始。")
                    }
                    if fromControl, !self.controlActivity.permitsCapture {
                        throw ControlReadinessError("实时活动已结束，请重新点按听译控件。")
                    }
                }, onInputStatus: { [weak self] current in
                    guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                    self.snapshot = current
                    if self.inputActive { self.message = current.detail }
                }, onDeviceChange: { [weak self] in self?.restartMicrophone() }, onLevel: level,
                onRouteFailure: { [weak self] reason in self?.stop(reason: reason, failed: true) })
                try Task.checkCancellation()
                snapshot = audio.snapshot
                return capture
            }
            let capture = try await audio.startListening(source: microphone, side: side, mixWithOthers: fromControl,
                                                         beforeStart: { [weak self] in
                guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { throw CancellationError() }
                if requireForeground, UIApplication.shared.applicationState != .active {
                    throw ControlReadinessError("前台快捷指令需保持 VoxTranslate 打开至收音开始。")
                }
                if fromControl, !self.controlActivity.permitsCapture {
                    throw ControlReadinessError("实时活动已结束，请重新点按听译控件。")
                }
            },
                                                         onInputStatus: { [weak self] current in
                guard let self, self.epoch.accepts(token), self.captureGeneration == generation else { return }
                self.snapshot = current
                if self.inputActive { self.message = current.detail }
            }, onDeviceChange: { [weak self] in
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
            message = "请在系统窗口确认共享整个屏幕，VoxTranslate 只读取播放声音。"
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
        stopPronunciation()
        providerNotice = nil
        probeSeconds = nil
        originals.close(generation: captureGeneration)
        briefing.reset()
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
        stopReplay(reason: "回听已停止，尚未播完的内容可再次补听。", resumeLiveAudio: false)
        epoch.advance()
        preparationEpoch = nil
        preparingPair = nil
        preparationResources = []
        translationConfiguration = nil
        launchTask?.cancel()
        launchTask = nil
        pipelineTask?.cancel()
        pipelineTask = nil
        cancelLocalAssist()
        speechEpoch.advance()
        speechTask?.cancel()
        speechTask = nil
        streamingAudioID = nil
        streamLead = StreamSpeechLead()
        translationPool?.cancel()
        finishUnconfirmedCaptions()
        translationPool = nil
        activeLiveConnection = nil
        let sharingStopped = playbackSharing?.stop()
        playbackSharing = nil
        audio.stop()
        activityFlush?.cancel()
        activityFlush = nil
        activityRows.removeAll()
        controlActivity.finish(failed: failed)
        let previousCleanup = cleanupTask
        cleanupTask = Task { [speech] in
            await previousCleanup?.value
            await speech.stop()
            await sharingStopped?.value
        }
        queue.removeAll()
        _ = speechQueue.removeAll()
        replayHandoff = nil
        replayNoticeTask?.cancel()
        replayNotice = nil
        activeTranslationID = nil
        activeSpeechJob = nil
        pendingCount = 0
        pendingSpeechCount = 0
        draft = ""
        previewTranslator.clear(release: true)
        phase = ""
        monitoredCapture = nil
        inputHint = nil
        inputLevel = 0
        lastPlaybackSound = nil
        for index in captions.indices where [.waiting, .translating, .readyToSpeak, .speaking].contains(captions[index].status) {
            captions[index].partialTranslation = ""
            captions[index].partialIsLocal = false
            captions[index].status = .interrupted
        }
        state = failed ? .failed : (end ? .idle : .paused)
        message = reason
    }

    func end(keepMinutes: Bool = false) {
        forgetDeletedCaption()
        stop(reason: "会话已结束，当前会话字幕已清空。", end: true)
        multilingual = nil
        previousDuration = 0
        finishedMinutes = keepMinutes ? notebook.snapshot(minutes) : nil
        minutes = MeetingMinutes()
        captions.removeAll()
        skippedAudioCount = 0
        replayMessage = ""
    }

    func clearCaptions() {
        guard canConfigure else { return }
        forgetDeletedCaption()
        originals.clear()
        originalReplayEnabled = false
        finishedMinutes = nil
        previousDuration = 0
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

    private func reportReplayIssue(_ reason: String) {
        replayMessage = reason
        guard isRunning else { return }
        replayNoticeTask?.cancel()
        replayNotice = reason
        replayNoticeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.replayNotice = nil
        }
    }

    /// An active capture keeps its own route and recognition epoch throughout replay.
    func replayCaption(_ id: UUID) {
        guard let caption = captions.first(where: { $0.id == id }) else {
            reportReplayIssue("此条字幕已不在当前内存中，无法重播。")
            return
        }
        if let reason = replayUnavailableReason(caption) {
            reportReplayIssue(reason)
            return
        }
        beginReplay(from: [caption])
    }

    func replayUnheard() {
        // Snapshot the selected list. New omissions belong to the next batch.
        let candidates = unheardCaptions
        guard !candidates.isEmpty else {
            reportReplayIssue("当前没有可补听的未完整播出译文。")
            return
        }
        beginReplay(from: candidates)
    }

    /// Re-evaluate the live queue at hand-off, on every arrival and once more
    /// before returning to live playback. Do not rewind previously heard speech.
    private func holdLiveSpeech(_ incoming: SpeechJob? = nil, interrupted: SpeechJob? = nil) {
        let excluded = Set(replayPlanIDs).union(scheduledAudioIDs).union(invalidatedIDs)
        let dropped = speechQueue.holdForLiveReplay(incoming, interrupted: interrupted,
                                                     now: ProcessInfo.processInfo.systemUptime,
                                                     excluding: excluded, cutoff: playbackCutoffUptime)
        if let id = interrupted?.captionID, speechQueue.items.contains(where: { $0.captionID == id }) {
            update(id) { $0.status = .readyToSpeak }
        }
        for job in dropped {
            guard let id = job.captionID, !invalidatedIDs.contains(id),
                  let row = captions.first(where: { $0.id == id }),
                  row.status == .readyToSpeak || row.status == .speaking else { continue }
            if scheduledAudioIDs.contains(id) || replayPlanIDs.contains(id) {
                update(id) { $0.status = .interrupted }
                briefing.discard([id])
            } else {
                markUnspoken(id, reason: "回听期间已保留这句字幕，可随时补听。")
            }
        }
        pendingSpeechCount = speechQueue.items.count
    }

    func stopReplay(reason: String? = nil, resumeLiveAudio: Bool = true) {
        guard isReplaying else { return }
        let live = liveReplayID
        replayProgress.cancel()
        replayTask?.cancel()
        replayTask = nil
        for id in replayPlanIDs {
            update(id) {
                if $0.replayStatus == .queued || $0.replayStatus == .playing { $0.replayStatus = .interrupted }
            }
        }
        if let live {
            holdLiveSpeech()
            replayHandoff = ProcessInfo.processInfo.systemUptime
            audio.endLiveReplay(live)
        } else {
            // Only standalone replay owns a separate playback session.
            audio.stop()
        }
        replayPlanIDs.removeAll()
        replayMode = nil
        replayExclusions.removeAll()
        replayingCaptionID = nil
        liveReplayID = nil
        isReplaying = false
        replayMessage = reason ?? (live == nil ? "已停止回听。" : "已返回实时听译。")
        message = replayMessage
        if live != nil, resumeLiveAudio, isRunning, !switchingLiveRoute, !speechQueue.items.isEmpty {
            drainSpeech(token: epoch.value)
        }
    }

    private func beginReplay(from candidates: [Caption], mode: ListeningReplayMode = .translation) {
        guard !dialogueOwnsAudio, !isBusy, !switchingLiveRoute else {
            reportReplayIssue("当前音频设备忙，请稍后回听。")
            return
        }
        let live = isRunning
        guard AudioController.headphonesSelected, !live || snapshot.output.isHeadphones else {
            reportReplayIssue("连接耳机后即可补听。")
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
            reportReplayIssue("所选内容不可重播。需有有效译文，且每条不超过 1800 字。")
            return
        }
        if isReplaying { stopReplay(resumeLiveAudio: false) }
        replayNoticeTask?.cancel()
        replayNotice = nil
        let side = outputSide
        let rate = Float(speakingRate)
        let speed = replaySpeed
        let liveID: UUID?
        if live {
            do {
                liveID = try audio.beginLiveReplay(side: side, speed: speed)
            } catch {
                reportReplayIssue("无法回听：\(error.localizedDescription)")
                message = replayMessage
                if !speechQueue.items.isEmpty { drainSpeech(token: epoch.value) }
                return
            }
        } else { liveID = nil }
        let token = replayProgress.begin()
        let cleanup = cleanupTask
        liveReplayID = liveID
        replayMode = mode
        replayExclusions = Set(plan.items.map(\.id))
        replayPlanIDs = mode == .original ? [] : plan.items.map(\.id)
        if live {
            let interrupted = activeSpeechJob
            cancelSpeechWorker()
            holdLiveSpeech(interrupted: interrupted)
        }
        for id in replayPlanIDs { update(id) { $0.replayStatus = .queued } }
        stopPronunciation()
        isReplaying = true
        replayMessage = "准备回听 \(plan.items.count) 条"
        if plan.omittedCount > 0 { replayMessage += " · 另有 \(plan.omittedCount) 条留待下一批" }
        replayTask = Task { [weak self] in
            guard let self else { return }
            do {
                if liveID == nil {
                    await cleanup?.value
                    try Task.checkCancellation()
                    guard self.replayProgress.accepts(token), self.isReplaying else { return }
                    let replaySnapshot = try await self.audio.configurePlayback(side: side, replaySpeed: speed) { [weak self] reason in
                        guard let self, self.replayProgress.accepts(token) else { return }
                        self.snapshot = self.audio.snapshot
                        self.stopReplay(reason: "回听已停止：\(reason)")
                    }
                    try Task.checkCancellation()
                    guard self.replayProgress.accepts(token), self.isReplaying else { return }
                    self.snapshot = replaySnapshot
                }
                var expired = 0
                for (index, item) in plan.items.enumerated() {
                    try Task.checkCancellation()
                    guard self.replayProgress.accepts(token), self.isReplaying else { return }
                    guard let caption = self.captions.first(where: { $0.id == item.id }),
                          mode == .original || (ReplayPolicy.canReplay(caption) && caption.translated == item.text &&
                          caption.targetLanguage == item.language) else {
                        throw PipelineError.message("字幕已变化，请重新选择。")
                    }
                    guard self.replayProgress.startItem(item.id, token: token) else { return }
                    self.replayingCaptionID = item.id
                    if mode != .translation {
                        guard self.hasOriginal(caption), let original = self.originals.clip(item.id) else {
                            if liveID != nil && plan.items.count > 1 {
                                expired += 1
                                self.update(item.id) { $0.replayStatus = .interrupted }
                                _ = self.replayProgress.finishItem(item.id, token: token)
                                self.replayingCaptionID = nil
                                continue
                            }
                            throw PipelineError.message("这段原声已不在缓存中。")
                        }
                        self.replayMessage = "原声 \(index + 1)/\(plan.items.count) · \(speed.rawValue)"
                        try await self.audio.playOriginal(original, liveReplayID: liveID)
                        try Task.checkCancellation()
                        guard self.replayProgress.accepts(token), self.isReplaying else { return }
                    }
                    if mode != .original {
                        self.update(item.id) { $0.replayStatus = .playing }
                        self.replayMessage = "译音 \(index + 1)/\(plan.items.count) · \(speed.rawValue)"
                    }
                    for chunk in item.chunks {
                        try Task.checkCancellation()
                        guard self.replayProgress.accepts(token), self.isReplaying else { return }
                        if chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                        try await self.audio.speak(chunk, language: item.language, rate: rate, liveReplayID: liveID,
                                                   onFirstBufferScheduled: { [weak self] in
                            guard let self, liveID != nil, self.replayProgress.accepts(token) else { return }
                            self.scheduledAudioIDs.insert(item.id)
                        })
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
                guard self.replayProgress.accepts(token), !Task.isCancelled else { return }
                self.replayTask = nil
                var done = "已回听 \(plan.items.count - expired) 条\(mode.rawValue)。"
                if plan.omittedCount > 0 { done += "还有 \(plan.omittedCount) 条可补听。" }
                if live { done += "已返回实时听译。" }
                self.stopReplay(reason: done)
                if expired > 0 { self.reportReplayIssue(done + "另有 \(expired) 条原声已过期。") }
            } catch {
                guard self.replayProgress.accepts(token), !Task.isCancelled else { return }
                if mode != .original, let id = self.replayingCaptionID { self.update(id) { $0.replayStatus = .failed } }
                self.replayTask = nil
                self.stopReplay(reason: "回听未完成：\(error.localizedDescription)")
                self.reportReplayIssue(self.replayMessage)
            }
        }
    }

    func skipToLive() {
        guard isRunning else { return }
        stopReplay(resumeLiveAudio: false)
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

    private func observePace(_ update: RecognitionUpdate, language: AppLanguage?) {
        guard listeningTiming == .clause, update.end.isFinite else { return }
        latestSpeechEnd = update.end
        listeningPace.observe(update, language: language, pending: queue.items.count,
                              audio: speechQueue.estimatedDuration)
        let fast = listeningPace.accelerated(at: update.end)
        if latestMetrics.accelerating != fast { latestMetrics.accelerating = fast }
    }

    private func receive(_ recognition: RecognitionUpdate, token: UInt64) {
        guard epoch.accepts(token) else { return }
        guard recognition.text.count <= 12_000 else {
            stop(reason: "识别片段过长，已暂停以限制内存。请稍后重新开始。", failed: true)
            return
        }
        if !recognition.text.isEmpty {
            inputDiagnostics.received(at: ProcessInfo.processInfo.systemUptime, final: recognition.isFinal)
            inputHint = nil
        }
        observePace(recognition, language: source)
        let batch = committer.process(recognition, now: ProcessInfo.processInfo.systemUptime)
        if listeningTiming == .clause {
            latestMetrics.earlyClauses += batch.segments.filter(\.isProvisional).count
        }
        if let captured = recognition.capturedSeconds, !recognition.text.isEmpty, recognition.end.isFinite {
            latestMetrics.recognitionLagSeconds = max(0, captured - recognition.end)
            if let committed = batch.segments.last {
                latestMetrics.commitLagSeconds = max(0, captured - committed.segment.end)
            }
        }
        publish(batch, originalLanguage: source, destination: target, token: token)
    }

    private func publish(_ batch: CommitBatch, originalLanguage: AppLanguage?, destination: AppLanguage, token: UInt64) {
        if draft != batch.draft { draft = batch.draft }
        guard !batch.segments.isEmpty || !batch.revisedIDs.isEmpty || !batch.confirmedIDs.isEmpty else {
            if canShowLocalDraft {
                if let input = LocalPreviewText(draft, source: originalLanguage, target: destination) {
                    previewTranslator.submit(input)
                } else { previewTranslator.clear() }
            }
            return
        }
        let preview = previewTranslator.isIncremental ? nil : previewTranslator.visible
        let previewText = draftTranslation
        previewTranslator.clear()
        let previousCount = minutes.lines.count
        minutes.ingest(batch, audioOrigin: audioOrigin, source: originalLanguage, target: destination)
        for line in minutes.lines.dropFirst(previousCount) { listeningAlerts.receive(line) }
        if !batch.revisedIDs.isEmpty { revoke(batch.revisedIDs, token: token) }
        for id in batch.confirmedIDs { update(id) { $0.isProvisional = false } }
        if !batch.confirmedIDs.isEmpty { prefetchNextSpeech() }
        do {
            for committed in batch.segments {
                var segment = committed.segment
                segment.sourceLanguage = originalLanguage
                segment.targetLanguage = destination
                if originalReplayEnabled {
                    originals.associate(segment.id, start: segment.start, end: segment.end, generation: captureGeneration)
                }
                segment.audioEndUptime = min(audioOriginUptime + segment.end, segment.committedAtUptime)
                if listeningTiming == .clause {
                    if let preview, canShowLocalDraft, activeLiveConnection == nil || translationMode == .hybrid,
                       preview.source == originalLanguage,
                       preview.target == destination, preview.original == segment.text, !previewText.isEmpty {
                        segment.localTranslation = previewText
                    }
                }
                var caption = Caption(id: segment.id, original: segment.text, targetLanguage: destination, sourceLanguage: originalLanguage,
                                      speechTime: audioOrigin.addingTimeInterval(segment.start))
                if accentAssist, originalLanguage == .english, destination != .english, !committed.subtitleOnly {
                    let recent = captions.suffix(2).filter {
                        $0.sourceLanguage == originalLanguage && $0.targetLanguage == destination &&
                        ($0.speechTime ?? .distantPast) >= audioOrigin && !$0.isProvisional &&
                        $0.status != .superseded && $0.status != .unconfirmed
                    }.map(\.original)
                    if let fix = ListeningContextRepair.repair(segment.text, source: originalLanguage, target: destination,
                                                               recent: recent, preferences: .load(defaults)) {
                        segment.contextCorrection = fix.text
                        segment.localTranslation = nil
                        caption.note = fix.note
                        latestMetrics.accentCorrections += 1
                    }
                }
                if automaticSource { caption.detectedLanguage = originalLanguage }
                caption.isProvisional = committed.isProvisional
                caption.originatingTool = translationTool
                if committed.subtitleOnly && committed.replacesIDs.contains(where: scheduledAudioIDs.contains) {
                    subtitleOnlyIDs.insert(segment.id)
                    caption.note = "更正：此前识别已变化。此条仅更新字幕，不自动重播整段。"
                } else if committed.subtitleOnly {
                    caption.note = "识别已更正。旧译音尚未开始，已撤销；将播报这条更正后的内容。"
                }
                latestSessionCaptionID = caption.id
                if lockScreenCaptions.sharesText, controlActivity.sessionID != nil {
                    activityRows[caption.id] = Date().addingTimeInterval(45)
                }
                if automaticSource, let reason = SpokenLanguage.originalOnlyReason(source: originalLanguage, target: destination) {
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
            // A commit can leave the beginning of the next clause in the
            // same recognition update. Do not wait for another callback.
            if canShowLocalDraft, let next = LocalPreviewText(batch.draft, source: originalLanguage, target: destination) {
                previewTranslator.submit(next)
            }
        } catch {
            trimCaptions()
            stop(reason: error.localizedDescription, failed: true)
        }
    }

    func reviewSelection(_ id: UUID) -> RepairSelection? {
        guard let tool = captions.first(where: { $0.id == id })?.originatingTool else { return nil }
        return RepairSelection.select(captions, id: id, tool: tool, extract: { $0.originatingTool == tool ? $0.repairLine : nil })
    }

    func adoptMemory(_ match: PersonalTranslationMatch, entry: PersonalTranslationEntry, for id: UUID) {
        guard match.canAdopt, match.entry == entry,
              let caption = captions.first(where: { $0.id == id }), caption.personalMatch == match,
              let selected = reviewSelection(id),
              PersonalTranslationLibrary.shared.isCurrent(match, original: selected.line.original,
                                                          source: selected.line.source, target: selected.line.target)
        else { return }
        // A similar sentence never replaces the speaker's original words.
        let candidate = CaptionRepairCandidate(original: selected.line.original, translated: entry.translated, warnings: [])
        if adoptRepair(candidate, for: selected) {
            update(id) { $0.note = "已采用个人记忆中的译文，点按可回听。" }
        }
    }

    func adoptRepair(_ candidate: CaptionRepairCandidate, for selected: RepairSelection) -> Bool {
        let id = selected.id
        guard selected.tool == .live || selected.tool == .simultaneous,
              let index = captions.firstIndex(where: { $0.id == id }),
              !invalidatedIDs.contains(id), !committer.pendingIDs.contains(id),
              !automaticInterpreter.pendingIDs.contains(id) else { return false }
        var row = captions[index]
        guard row.adopt(candidate, for: selected.line) else { return false }
        if minutes.index(of: id) != nil, !minutes.adopt(candidate, for: selected.line) { return false }
        if replayExclusions.contains(id) {
            stopReplay(reason: "内容已更正，旧回听已停止。", resumeLiveAudio: false)
        }
        if activeSpeechID == id { cancelSpeechWorker() }
        _ = speechQueue.remove(captionIDs: [id])
        pendingSpeechCount = speechQueue.items.count
        briefing.discard([id])
        translationPool?.resetContext()
        captions[index] = row
        if isRunning && !switchingLiveRoute {
            prefetchNextSpeech()
            if !speechQueue.items.isEmpty { drainSpeech(token: epoch.value) }
        }
        return true
    }

    func completeLocalCaption(_ id: UUID, pair: LiveLanguagePair, text: String) {
        guard captions.contains(where: { $0.id == id && $0.status == .originalOnly && $0.missingPack == pair }) else { return }
        update(id) { $0.translated = text; $0.missingPack = nil; $0.note = nil; $0.status = .unspoken }
        minutes.setTranslation(text, for: id)
    }

    private func invalidateTranslations(_ ids: Set<UUID>) {
        if !ids.isEmpty { latestMetrics.latency.discard(ids) }
        if !ids.isEmpty { translationPool?.resetContext() }
        invalidatedIDs.formUnion(ids)
        queue.remove(ids: ids)
        guard listeningTiming == .clause, let id = activeTranslationID,
              ids.contains(id), let worker = pipelineTask else { return }
        // Cancel the in-flight request without waiting for its response. The old
        // worker checks cancellation after its await, before touching shared state.
        worker.cancel()
        cancelLocalAssist()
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
        if !replayExclusions.isDisjoint(with: revised) {
            stopReplay(reason: "识别已修订，已停止回听旧字幕。", resumeLiveAudio: false)
        }
        prefetchNextSpeech()
        for id in ids {
            update(id) {
                $0.partialTranslation = ""
                $0.status = .superseded
                $0.isProvisional = false
                $0.note = "后续识别修订了这段原文，旧译文不再可靠；请查看更正字幕。"
            }
        }
        if let activeSpeechID, revised.contains(activeSpeechID) { cancelSpeechWorker() }
        if hadScheduledAudio {
            let notice: String?
            let language = captions.last(where: { revised.contains($0.id) && scheduledAudioIDs.contains($0.id) })?.targetLanguage ?? target
            switch language {
            case .chinese: notice = "刚才的识别有修正，请查看字幕。"
            case .english: notice = "An earlier transcript was corrected. Please check the screen."
            case .japanese: notice = "先ほどの認識が修正されました。字幕を確認してください。"
            case .korean: notice = "앞선 인식 결과가 수정되었습니다. 자막을 확인해 주세요."
            default: notice = nil
            }
            if let notice {
                let now = ProcessInfo.processInfo.systemUptime
                enqueueSpeech(SpeechJob(id: UUID(), captionID: nil, language: language, text: notice, committedAtUptime: now,
                                        queuedAtUptime: now, estimatedSeconds: SpeechPacing.estimatedDuration(text: notice, language: language)), token: token)
            } else { drainSpeech(token: token) }
        } else {
            drainSpeech(token: token)
        }
        message = hadScheduledAudio ? "识别修订了提前播报的内容：最终更正仅保留字幕，不重复播整段。"
                                    : "识别已修订：尚未开始的旧译音已撤销，将只播放更正后的内容。"
        pendingCount = queue.items.count
    }

    private func keepOriginal(_ id: UUID, reason: String, missingPack: LiveLanguagePair? = nil) {
        if streamingAudioID == id { cancelSpeechWorker() }
        update(id) {
            $0.partialTranslation = ""
            $0.partialIsLocal = false
            $0.status = .originalOnly
            $0.note = reason
            $0.missingPack = missingPack
        }
    }

    /// An online provider may stall while the microphone keeps advancing.
    /// Preserve each omitted original without stopping the entire capture.
    private func enqueueTranslation(_ segment: SpeechSegment) throws {
        guard listeningTiming == .clause || activeLiveConnection != nil else {
            try queue.append(segment)
            return
        }
        var skipped: [(UUID, PipelineError)] = []
        try queue.appendWhileListening(segment) { skipped.append(($0, $1)) }
        for (id, reason) in skipped {
            keepOriginal(id, reason: reason == .oversizedSegment ? "这段超过单次翻译长度，已保留原文。"
                         : "翻译积压，这段保留原文，继续翻译后面的讲话。")
        }
    }

    private func nextTranslation() throws -> SpeechSegment? {
        guard listeningTiming == .clause || activeLiveConnection != nil else { return try queue.pop() }
        var expired: [UUID] = []
        let next = try queue.nextWhileListening { expired.append($0) }
        if !expired.isEmpty {
            pendingCount = queue.items.count
            for id in expired { keepOriginal(id, reason: "这段等待翻译超过 20 秒，已保留原文。") }
        }
        return next
    }

    private func cancelLocalAssist() {
        localAssistTask?.cancel()
        localAssistTask = nil
        localAssistPool?.cancel()
        localAssistPool = nil
        localAssistResult = nil
    }

    // A local translation and a remote request can run together. Only the
    // final result becomes durable text and feeds the playback queue.
    private func startLocalAssist(_ segment: SpeechSegment, from: AppLanguage, to destination: AppLanguage, token: UInt64) {
        localAssistResult = nil
        guard activeLiveConnection != nil, translationMode == .hybrid else { return }
        let id = segment.id
        if let ready = segment.localTranslation, !ready.isEmpty {
            localAssistResult = (id, ready)
            update(id) { $0.partialTranslation = ready; $0.partialIsLocal = true }
            return
        }
        if localAssistPool == nil {
            localAssistPool = try? TextTranslationPool(connection: nil, use: .live, contextual: false)
        }
        guard let pool = localAssistPool else { return }
        localAssistTask = Task { [weak self] in
            let text = try? await pool.translate(segment.translationInput, from: from, to: destination)
            guard let self, !Task.isCancelled, self.epoch.accepts(token), self.activeTranslationID == id,
                  !self.invalidatedIDs.contains(id) else { return }
            self.localAssistTask = nil
            guard let text, !text.isEmpty, let caption = self.captions.first(where: { $0.id == id }),
                  caption.status == .translating else { return }
            self.localAssistResult = (id, text)
            guard text.count > caption.partialTranslation.count else { return }
            self.update(id) { $0.partialTranslation = text; $0.partialIsLocal = true }
            self.latestMetrics.localDraftsShown += 1
        }
    }

    /// Reuse the parallel Apple result only after the transport has classified
    /// a recoverable failure. Never substitute an unfinished stream.
    private func localFallback(for id: UUID, token: UInt64) async throws -> String? {
        guard translationMode == .hybrid, activeLiveConnection != nil else { return nil }
        try Task.checkCancellation()
        guard epoch.accepts(token), activeTranslationID == id, !invalidatedIDs.contains(id) else { throw CancellationError() }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(400))
        while localAssistTask != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            guard epoch.accepts(token), activeTranslationID == id, !invalidatedIDs.contains(id) else { throw CancellationError() }
        }
        try Task.checkCancellation()
        guard epoch.accepts(token), activeTranslationID == id, !invalidatedIDs.contains(id) else { throw CancellationError() }
        guard let local = localAssistResult, local.id == id else { return nil }
        return local.text
    }

    private func handleStream(_ text: String, segment: SpeechSegment, token: UInt64, began: TimeInterval) {
        let id = segment.id
        guard !Task.isCancelled, epoch.accepts(token), activeTranslationID == id,
              !invalidatedIDs.contains(id), !text.isEmpty,
              let row = captions.first(where: { $0.id == id }), row.status == .translating else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        latestMetrics.latency.record(.token, id: id, at: began + elapsed)
        if latestMetrics.firstModelTextSeconds == nil { latestMetrics.firstModelTextSeconds = elapsed }
        latestMetrics.streamUpdates += 1
        let status = translationPool?.streamStatus ?? "流式接收"
        if streamStatus != status { streamStatus = status }
        // Avoid replacing a complete on-device preview with a single token.
        if !row.partialIsLocal || text.count >= row.partialTranslation.count {
            let display = StreamSpeechLead.presentation(text, language: row.targetLanguage)
            update(id) { $0.partialTranslation = display; $0.partialIsLocal = false }
        }
        if streamingAudioID == id && !streamLead.stillMatches(text) {
            cancelSpeechWorker()
            return
        }
        streamLead.push(text)
        playStablePart(segment, token: token)
    }

    private func playStablePart(_ segment: SpeechSegment, token: UInt64) {
        let id = segment.id
        guard epoch.accepts(token), activeTranslationID == id, !invalidatedIDs.contains(id),
              listeningTiming == .clause, playbackStrategy == .catchUp, interpretationSpeed != .accurate,
              let row = captions.first(where: { $0.id == id }), row.status == .translating,
              !row.isProvisional, !subtitleOnlyIDs.contains(id),
              isRunning, !switchingLiveRoute, snapshot.output.isHeadphones, !isReplaying, liveReplayID == nil,
              speechTask == nil, speechQueue.items.isEmpty, segment.committedAtUptime >= playbackCutoffUptime,
              ProcessInfo.processInfo.systemUptime - segment.committedAtUptime < playbackLimit(for: segment.committedAtUptime),
              let lead = streamLead.next(original: row.original, language: row.targetLanguage),
              AVSpeechSynthesisVoice(language: row.targetLanguage.speechLocale) != nil else { return }
        let playback = speechEpoch.advance()
        streamingAudioID = id
        speechTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.speechEpoch.accepts(playback), self.epoch.accepts(token) else { return }
            let started = ProcessInfo.processInfo.systemUptime
            do {
                let sourcePace = SpeechPacing.sourcePace(text: segment.text, language: segment.sourceLanguage,
                                                         duration: segment.end - segment.start)
                let rate = SpeechPacing.rate(base: Float(self.speakingRate),
                                             queuedSeconds: self.speechQueue.estimatedDuration,
                                             adaptive: self.adaptiveRateEnabled,
                                             sourcePace: sourcePace)
                try await self.audio.speak(lead, language: row.targetLanguage, rate: rate,
                                           onFirstBufferScheduled: { [weak self] in
                    guard let self, self.speechEpoch.accepts(playback), self.epoch.accepts(token),
                          self.activeTranslationID == id else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let first = self.streamLead.scheduledAt == nil
                    self.streamLead.scheduled(at: now)
                    self.scheduledAudioIDs.insert(id)
                    self.latestMetrics.latency.record(.audio, id: id, at: now)
                    self.latestMetrics.streamedLeads += 1
                    self.latestMetrics.synthesisSeconds = now - started
                    if first { self.latestMetrics.firstBufferScheduledSeconds = now - segment.committedAtUptime }
                    if self.streamLead.modelBoundary { self.latestMetrics.modelBreaks += 1 }
                })
            } catch {
                guard self.speechEpoch.accepts(playback), self.epoch.accepts(token) else { return }
                self.interruptStreamLead()
                if self.audio.needsDeviceSwitch && self.liveInput.usesMicrophone {
                    self.restartMicrophone()
                    return
                }
            }
            guard self.speechEpoch.accepts(playback), self.epoch.accepts(token) else { return }
            if self.captions.first(where: { $0.id == id })?.status == .speaking,
               !self.speechQueue.items.contains(where: { $0.captionID == id }) {
                self.update(id) { $0.status = .complete }
            }
            self.streamingAudioID = nil
            self.speechTask = nil
            if !self.speechQueue.items.isEmpty { self.drainSpeech(token: token) }
            else { self.playStablePart(segment, token: token) }
        }
    }

    private func interruptStreamLead() {
        guard let id = streamingAudioID else { return }
        streamingAudioID = nil
        if activeTranslationID == id { streamLead.interrupt() }
        else if scheduledAudioIDs.contains(id) {
            _ = speechQueue.remove(captionIDs: [id])
            pendingSpeechCount = speechQueue.items.count
            markUnspoken(id, reason: "分段播报中断，可补听完整译文。")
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
                    self.streamLead = StreamSpeechLead()
                    self.pendingCount = self.queue.items.count
                    guard let from = segment.sourceLanguage, let destination = segment.targetLanguage,
                          from != destination else {
                        self.keepOriginal(segment.id, reason: "无法确定翻译方向")
                        self.activeTranslationID = nil
                        continue
                    }
                    if self.translationPool == nil, self.activeLiveConnection == nil {
                        self.translationPool = try TextTranslationPool(connection: nil, use: .live)
                    }
                    guard let translator = self.translationPool else { throw CancellationError() }
                    self.phase = "正在识别与翻译，译音独立播放"
                    self.update(segment.id) { $0.status = .translating }
                    let began = ProcessInfo.processInfo.systemUptime
                    self.latestMetrics.latency.begin(segment, at: began)
                    let schedule = ListeningSchedule(segment: segment, now: began, pending: self.queue.items.count,
                                                     queuedAudio: self.speechQueue.estimatedDuration,
                                                     simultaneous: self.listeningTiming == .clause,
                                                     strategy: self.playbackStrategy,
                                                     speed: self.listeningPace.response(self.interpretationSpeed, at: segment.end))
                    self.startLocalAssist(segment, from: from, to: destination, token: token)
                    let segmentID = segment.id
                    defer {
                        if self.localAssistResult?.id == segmentID { self.localAssistResult = nil }
                    }
                    let onPartial: TranslationPartialHandler = { [weak self] text in
                        self?.handleStream(text, segment: segment, token: token, began: began)
                    }
                    translator.onStatusChange = { [weak self] status, seconds in
                        guard let self, !Task.isCancelled, self.epoch.accepts(token),
                              self.activeTranslationID == segmentID, !self.invalidatedIDs.contains(segmentID) else { return }
                        if self.streamStatus != status { self.streamStatus = status }
                        if let seconds { self.lastModelResponseSeconds = seconds }
                    }
                    let assist: TranslationLocalFallback?
                    let ready: (@MainActor @Sendable () -> Bool)?
                    if self.activeLiveConnection != nil && self.effectiveTranslationMode == .hybrid {
                        ready = { [weak self] in
                            guard let self, self.epoch.accepts(token), self.activeTranslationID == segmentID,
                                  !self.invalidatedIDs.contains(segmentID) else { return false }
                            return self.localAssistResult?.id == segmentID
                        }
                        assist = { [weak self] in
                            guard let self else { throw CancellationError() }
                            return try await self.localFallback(for: segmentID, token: token)
                        }
                    } else { assist = nil; ready = nil }
                    let response: String
                    do {
                        let translated = try await translator.translate(segment.translationInput, from: from, to: destination,
                                                                         cachedLocal: segment.localTranslation,
                                                                         localFallback: assist, localReady: ready,
                                                                         listening: schedule, onPartial: onPartial)
                        try Task.checkCancellation()
                        guard self.epoch.accepts(token) else { return }
                        response = translated
                        if self.streamStatus != translator.streamStatus { self.streamStatus = translator.streamStatus }
                        if translator.usedLocalFallback {
                            if self.providerNotice != translator.streamStatus { self.providerNotice = translator.streamStatus }
                            self.update(segmentID) { row in
                                row.note = [row.note, translator.streamStatus].compactMap { $0 }.joined(separator: " · ")
                            }
                        } else if translator.firstResponseSeconds != nil {
                            self.providerNotice = nil
                        }
                    } catch {
                        try Task.checkCancellation()
                        guard self.epoch.accepts(token) else { return }
                        if self.invalidatedIDs.contains(segment.id) {
                            self.activeTranslationID = nil
                            continue
                        }
                        guard ListeningSchedule.keepListening(after: error, simultaneous: self.listeningTiming == .clause,
                                                              remote: self.activeLiveConnection != nil,
                                                              automaticLanguage: self.automaticSource) else { throw error }
                        if self.localAssistTask != nil { self.cancelLocalAssist() }
                        let issue = TranslationServiceIssue.classify(error)
                        self.streamStatus = (issue?.label ?? "翻译未完成") + " · 保留原文"
                        if let rejection = error as? TranslationEndpointFailure, rejection.blocksSession {
                            self.streamStatus = "模型已停用 · HTTP \(rejection.code)"
                            self.providerNotice = "检查模型设置，暂停后重试"
                        } else if issue != nil {
                            self.providerNotice = self.streamStatus
                            translator.resetContext()
                        } else { self.providerNotice = nil }
                        let pack = (error as? MissingTranslationPack).flatMap { $0.supported ? $0.pair : nil }
                            ?? (issue != nil ? translator.missingFallbackPack : nil)
                        self.keepOriginal(segment.id, reason: error.localizedDescription, missingPack: pack)
                        self.activeTranslationID = nil
                        continue
                    }
                    try Task.checkCancellation()
                    guard self.epoch.accepts(token) else { return }
                    if self.localAssistTask != nil { self.cancelLocalAssist() }
                    guard !self.invalidatedIDs.contains(segment.id) else {
                        self.activeTranslationID = nil
                        continue
                    }
                    let raw = response.trimmingCharacters(in: .whitespacesAndNewlines)
                    let text = self.listeningTiming == .clause ? StreamSpeechLead.presentation(raw, language: destination) : raw
                    guard !text.isEmpty else {
                        guard self.listeningTiming == .clause else { throw PipelineError.message("翻译未返回内容，已暂停。") }
                        self.keepOriginal(segment.id, reason: "翻译没有返回内容，这段保留原文。")
                        self.activeTranslationID = nil
                        continue
                    }
                    let now = ProcessInfo.processInfo.systemUptime
                    self.latestMetrics.translationSeconds = now - began
                    self.latestMetrics.latency.record(.final, id: segment.id, at: now)
                    if self.listeningTiming == .clause, self.latestMetrics.firstInterpretation == nil, segment.audioEndUptime != nil {
                        self.latestMetrics.firstInterpretation = FirstInterpretationTiming(segment: segment, translatedAt: now)
                        if let time = self.streamLead.scheduledAt {
                            self.latestMetrics.firstInterpretation?.scheduled(id: segment.id, at: time)
                        }
                    }
                    let match = translator.memoryMatch
                    if let match, match.isExact,
                       !PersonalTranslationLibrary.shared.isCurrent(match, original: segment.translationInput, source: from, target: destination) {
                        self.keepOriginal(segment.id, reason: "个人记忆已更改，请手动重译。")
                        self.activeTranslationID = nil
                        continue
                    }
                    let replacement = segment.contextCorrection == nil ? match?.replacement : nil
                    self.minutes.setTranslation(text, for: segment.id, replacingOriginalWith: replacement)
                    if let index = self.minutes.index(of: segment.id) { self.listeningAlerts.receive(self.minutes.lines[index]) }
                    self.update(segment.id) {
                        $0.personalMatch = match
                        if let replacement { $0.original = replacement }
                        $0.partialTranslation = ""
                        $0.translated = text
                        $0.processingSeconds = now - segment.committedAtUptime
                    }
                    let remainder = self.streamLead.reconcile(raw)
                    if self.streamingAudioID == segment.id && (self.streamLead.isPending || remainder == .full || remainder == .corrected) {
                        self.cancelSpeechWorker()
                    }
                    if remainder == .corrected {
                        self.markUnspoken(segment.id, reason: "预播内容有变化或中断，点按可听完整译文。")
                    } else if remainder == .complete {
                        let playing = self.streamingAudioID == segment.id
                        self.update(segment.id) { $0.status = playing ? .speaking : .complete }
                    } else if self.subtitleOnlyIDs.contains(segment.id) {
                        self.update(segment.id) { $0.status = .corrected }
                    } else if text.count > ReplayPolicy.maximumCaptionCharacters {
                        self.markUnspoken(segment.id, reason: "译文超过单次播报的字数上限，已保留完整字幕。")
                    } else if segment.committedAtUptime < self.playbackCutoffUptime ||
                                now - segment.committedAtUptime > self.playbackLimit(for: segment.committedAtUptime) {
                        self.markUnspoken(segment.id, reason: "译文已过时或已跳到当前，仅保留字幕。")
                    } else {
                        self.update(segment.id) { $0.status = .readyToSpeak }
                        let spoken: String
                        if case .tail(let tail) = remainder {
                            spoken = StreamSpeechLead.presentation(tail, language: destination)
                        } else { spoken = text }
                        self.enqueueSpeech(SpeechJob(id: UUID(), captionID: segment.id, language: destination, text: spoken,
                                                     committedAtUptime: segment.committedAtUptime, queuedAtUptime: now,
                                                     estimatedSeconds: SpeechPacing.estimatedDuration(text: spoken, language: destination),
                                                     sourcePace: SpeechPacing.sourcePace(text: segment.text, language: from,
                                                                                         duration: segment.end - segment.start)), token: token)
                    }
                    self.activeTranslationID = nil
                }
                guard self.epoch.accepts(token) else { return }
                self.pipelineTask = nil
                if self.canShowLocalDraft, !self.draft.isEmpty {
                    self.previewTranslator.resumeLatestIfNeeded()
                }
                self.phase = self.speechTask == nil ? "正在听，等待下一个片段。" : "正在听译，继续播报"
            } catch {
                guard self.epoch.accepts(token), !Task.isCancelled else { return }
                if let id = self.activeTranslationID { self.update(id) { $0.status = .failed } }
                self.stop(reason: error.localizedDescription, failed: true)
            }
        }
    }

    private(set) var switchingLiveRoute = false

    private func playbackLimit(for committed: TimeInterval) -> TimeInterval {
        SpeechPlaybackQueue.playbackLimit(committed: committed, handoff: replayHandoff, normal: speechAgeLimit)
    }

    private func enqueueSpeech(_ job: SpeechJob, token: UInt64) {
        let delivery = LiveSpeechDelivery(starting: state == .starting, switching: switchingLiveRoute, headphones: snapshot.output.isHeadphones)
        if delivery == .captions || AVSpeechSynthesisVoice(language: job.language.speechLocale) == nil {
            if let id = job.captionID { update(id) { $0.status = .unspoken } }
            return
        }
        if liveReplayID != nil {
            holdLiveSpeech(job)
            return
        }
        for omitted in speechQueue.append(job) {
            if let id = omitted.captionID { markUnspoken(id, reason: "为跟上当前讲话，已跳过这段译音，可在「补听」中收听。") }
        }
        if playbackStrategy == .concise,
           let service = activeLiveConnection, permittedBriefingService == service, briefingService == service,
           let id = job.captionID, speechQueue.items.contains(where: { $0.id == job.id }),
           let caption = captions.first(where: { $0.id == id }), !caption.isProvisional,
           let brief = SpeechBrief(original: caption.original, source: caption.sourceLanguage,
                                   translation: job.text, target: job.language) {
            briefing.prepare(id, brief: brief, connection: service) { [weak self] in
                guard let self else { return false }
                return self.activeLiveConnection == service && self.briefingService == service && self.permittedBriefingService == service
            }
        }
        pendingSpeechCount = speechQueue.items.count
        if delivery == .play {
            if activeSpeechID != nil { prefetchNextSpeech() }
            drainSpeech(token: token)
        }
    }

    /// A single look-ahead. Never let a corrected, provisional, or obsolete
    /// translation own prefetched audio. The audio layer validates again at use.
    private func prefetchNextSpeech() {
        guard liveReplayID == nil else { return }
        guard playbackStrategy != .concise,
              !switchingLiveRoute, activeSpeechID != nil, snapshot.output.isHeadphones,
              let next = speechQueue.items.first, let id = next.captionID,
              !invalidatedIDs.contains(id), next.committedAtUptime >= playbackCutoffUptime,
              ProcessInfo.processInfo.systemUptime - next.committedAtUptime < playbackLimit(for: next.committedAtUptime),
              let row = captions.first(where: { $0.id == id }), !row.isProvisional,
              row.status == .readyToSpeak, row.targetLanguage == next.language, row.translated == next.text else {
            audio.cancelPreparedSpeech()
            return
        }
        let after = max(0, speechQueue.estimatedDuration - next.estimatedSeconds)
        let rate = ListeningSchedule.voiceRate(job: next, base: Float(speakingRate), following: after,
                                               adaptive: adaptiveRateEnabled, simultaneous: true, strategy: playbackStrategy)
        audio.prepareSpeech(id: next.id, text: next.text, language: next.language, rate: rate)
    }

    private func drainSpeech(token: UInt64) {
        guard speechTask == nil, !isReplaying, liveReplayID == nil else { return }
        let playbackToken = speechEpoch.advance()
        speechTask = Task { [weak self] in
            guard let self else { return }
            do {
                while self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken), let job = self.speechQueue.pop() {
                    try Task.checkCancellation()
                    self.pendingSpeechCount = self.speechQueue.items.count
                    if let id = job.captionID, self.invalidatedIDs.contains(id) { continue }
                    let now = ProcessInfo.processInfo.systemUptime
                    let held = self.replayHandoff.map { job.committedAtUptime <= $0 } ?? false
                    let ageLimit = self.playbackLimit(for: job.committedAtUptime)
                    if (held || job.captionID != nil) && (job.committedAtUptime < self.playbackCutoffUptime ||
                                                          now - job.committedAtUptime > ageLimit) {
                        if let id = job.captionID { self.markUnspoken(id, reason: "译音已过时，仅保留字幕。") }
                        continue
                    }
                    self.activeSpeechJob = job
                    var spoken = job.text
                    if let id = job.captionID {
                        switch self.playbackStrategy {
                        case .complete: break
                        case .catchUp:
                            let backlog = max(self.speechQueue.estimatedDuration, now - job.committedAtUptime)
                            let source = self.captions.first { $0.id == id }?.original
                            spoken = SimultaneousPlayback.catchUpText(job.text, original: source, backlog: backlog)
                            if spoken != job.text { self.latestMetrics.shortenedForDelay += 1 }
                        case .concise:
                            if let brief = try await self.briefing.take(id) { spoken = brief }
                            try Task.checkCancellation()
                            guard self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken),
                                  !self.invalidatedIDs.contains(id) else { return }
                        }
                        if spoken != job.text, self.playbackStrategy == .concise {
                            self.update(id) { row in
                                let note = "AI 精简播报，字幕和重播保留完整译文。"
                                row.note = [row.note, note].compactMap { $0 }.joined(separator: " · ")
                            }
                        }
                    }
                    if let id = job.captionID { self.update(id) { $0.status = .speaking } }
                    self.latestMetrics.playbackQueueSeconds = ProcessInfo.processInfo.systemUptime - job.queuedAtUptime
                    let rate = ListeningSchedule.voiceRate(job: job, base: Float(self.speakingRate),
                                                           following: self.speechQueue.estimatedDuration,
                                                           adaptive: self.adaptiveRateEnabled, simultaneous: true,
                                                           strategy: self.playbackStrategy)
                    do {
                        let synthesisStart = ProcessInfo.processInfo.systemUptime
                        try await self.audio.speak(spoken, language: job.language, rate: rate,
                                                   preparedID: job.id,
                                                   onFirstBufferScheduled: { [weak self] in
                            guard let self, self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken) else { return }
                            let scheduled = ProcessInfo.processInfo.systemUptime
                            if let id = job.captionID {
                                self.scheduledAudioIDs.insert(id)
                                self.latestMetrics.latency.record(.audio, id: id, at: scheduled)
                                self.latestMetrics.firstInterpretation?.scheduled(id: id, at: scheduled)
                            }
                            self.latestMetrics.firstBufferScheduledSeconds = scheduled - job.committedAtUptime
                            self.latestMetrics.synthesisSeconds = max(0, scheduled - synthesisStart)
                            if self.audio.lastSpeechUsedPrefetch { self.latestMetrics.prefetchedUtterances += 1 }
                            self.prefetchNextSpeech()
                        })
                    } catch PipelineError.synthesisBacklog {
                        guard self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken) else { return }
                        guard let id = job.captionID else { throw PipelineError.synthesisBacklog }
                        self.markUnspoken(id, reason: "这段译音未播完，可在「补听」中重新收听。")
                        self.activeSpeechJob = nil
                        continue
                    }
                    try Task.checkCancellation()
                    guard self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken) else { return }
                    if let id = job.captionID {
                        let briefed = spoken != job.text
                        self.update(id) { $0.status = briefed ? .briefed : .complete }
                    }
                    self.activeSpeechJob = nil
                }
                guard self.epoch.accepts(token), self.speechEpoch.accepts(playbackToken) else { return }
                self.audio.cancelPreparedSpeech()
                self.speechTask = nil
                self.activeSpeechJob = nil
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
        interruptStreamLead()
        speechEpoch.advance()
        speechTask?.cancel()
        speechTask = nil
        audio.stopSpeech()
        activeSpeechJob = nil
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
        if !activityRows.isEmpty {
            let now = Date()
            activityRows = activityRows.filter { live.contains($0.key) && $0.value > now }
        }
    }

    private func trimCaptions() {
        var protected = Set(queue.items.map(\.id))
        protected.formUnion(replayExclusions)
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

