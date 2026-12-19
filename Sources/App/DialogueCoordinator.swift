import AVFAudio
import Combine
import Translation

@MainActor
final class DialogueCoordinator: ObservableObject {
    enum Phase { case idle, preparing, capturing, finishing, enrolling, externalPlayback, privatePlayback, editing }
    struct SendApproval {
        let title: String
        let button: String
        let text: String
        let profile: TranslationProfile
        let epoch: UUID
        let phase: Phase
        let send: @MainActor () -> Void
    }
    @Published var pendingSend: SendApproval?
    unowned let listener: TranslationViewModel
    let reply = ConversationReplyModel()
    @Published private(set) var language: AppLanguage
    @Published private(set) var automaticLanguage: Bool
    @Published private(set) var recognitionSpeed: InterpretationSpeed
    private let recognition: DialogueRecognitionControl
    private let defaults: UserDefaults
    private var initialReplyLanguage: AppLanguage
    @Published private(set) var device: DialogueDevice = .phone
    @Published private(set) var phase: Phase = .idle { didSet { updateActivity() } }
    @Published private(set) var bufferingOpening = false
    private var openingFIFO: BufferedMicrophoneAudio?
    @Published private(set) var preparationResources: [ModelResource] = []
    @Published private(set) var entries: [DialogueEntry] = [] {
        didSet {
            cachedParagraphs = nil
            if let row = entries.last, row.savedSpeaker == nil, listener.lockScreenCaptions.sharesText,
               activity.sessionID != nil, !oldValue.contains(where: { $0.id == row.id }) {
                visibleTurn = (row.id, Date().addingTimeInterval(25))
            }
            updateActivity()
        }
    }
    private var cachedParagraphs: [ReadingParagraph<DialogueEntry>]?
    var readingParagraphs: [ReadingParagraph<DialogueEntry>] {
        if let cachedParagraphs { return cachedParagraphs }
        let paragraphs = ReadingParagraph.group(entries) { ReadingLine(entry: $0, time: minutes.time(of: $0.id)) }
        cachedParagraphs = paragraphs
        return paragraphs
    }
    @Published private(set) var editor: DialogueEditor?
    @Published private(set) var message = ""
    @Published private(set) var enrolled = false
    @Published private var typingFallback: DialogueEditor?
    var canShowTypingFallback: Bool { typingFallback != nil }
    @Published private(set) var pendingSpeakers: [UUID: VoiceParty] = [:]
    @Published private(set) var focusedGuest: Int?
    @Published private(set) var preview: DialogueTranslationPreview?
    var guestOptions: [Int] {
        let bound = gallery.recognizedGuests
        return DialogueEarItem.guests(in: entries, retaining: focusedGuest).filter { bound.contains($0) }
    }
    var translationStatus: String? {
        guard phase == .capturing, sessionConnection != nil, let pool = translationPool else { return nil }
        var status = pool.streamStatus
        if !pool.usedLocalFallback, let seconds = pool.firstResponseSeconds, seconds.isFinite, seconds >= 0 {
            status += String(format: " · 最近首响 %.2f 秒", seconds)
        }
        return status
    }
    @Published var configuration: TranslationSession.Configuration?
    private var models: GroupSpeechAnalyzer?
    private let audio = AudioController()
    private var gallery = VoiceGallery()
    private var owner: [[Float]] = []
    private var history = DialogueTranscript(existing: [])
    let notebook = ListeningNotebook()
    let archive: DialogueHistoryStore
    let didResume = PassthroughSubject<Void, Never>()
    @Published private(set) var lockedGuest: Int?
    @Published private(set) var cacheSpeech = false
    @Published var automaticExtraction: MeetingConnection?
    @Published private(set) var undoID: UUID?
    private var undoItem: (line: MeetingLine, position: Int, entry: DialogueEntry?, before: UUID?)?
    private var undoTask: Task<Void, Never>?
    private var speechCache = DialogueAudioCache()
    private var cacheExpiry: Task<Void, Never>?
    private var resumingID: UUID?
    private let activity = ControlRecordingActivity()
    private var visibleTurn: (id: UUID, expires: Date)?
    @Published private(set) var activityNotice = ""
    private var forgotten: UUID?
    private var beganConversation = false
    private let listeningAlerts = ListeningAlerts()
    private(set) var minutes = MeetingMinutes() {
        didSet {
            notebook.observe(minutes)
            let edited = oldValue.id == minutes.id && oldValue.structureRevision != minutes.structureRevision
            archive.observe(minutes, force: edited)
        }
    }
    var minutesForReview: MeetingMinutes { notebook.snapshot(minutes) }
    private var epoch = UUID()
    private var task: Task<Void, Never>?
    private var earWorker: Task<Void, Never>?
    private var earQueue: [DialogueEarItem] = []
    private var earRun = UUID()
    private var activeEar: DialogueEarItem?
    private var assignments: [UUID: (request: UUID, source: AppLanguage, online: Bool, task: Task<Void, Never>)] = [:]
    @Published private(set) var devicePreference: DialogueDevice?
    private var translationPool: TextTranslationPool?
    private var translationWorker: (pool: TextTranslationPool, profile: TranslationProfile, task: Task<Void, Never>)?
    private var translationQueue = DialogueTranslationQueue()
    private static let localProfile = TranslationProfile(connection: nil, instructions: "", automaticFallback: false)
    private var sessionProfile = DialogueCoordinator.localProfile
    private var sessionConnection: MeetingConnection? { sessionProfile.connection }
    var textProfile: TranslationProfile {
        phase == .idle ? listener.modelPreferences.catalog.profile(for: .dialogue) : sessionProfile
    }
    var textConnection: MeetingConnection? { textProfile.connection }
    private var preparePair: (AppLanguage, AppLanguage)?
    private var prepareWaiter: CheckedContinuation<Void, Error>?
    private var attempted = Set<LiveLanguagePair>()
    private var afterDrain: (() -> Void)?
    private var switchingDevice = false
    private var resumeAfterAction = false
    private var isEditingPlayback = false

    init(listener: TranslationViewModel, defaults: UserDefaults = .standard) {
        self.listener = listener
        self.defaults = defaults
        archive = DialogueHistoryStore(defaults: defaults)
        let speed = defaults.string(forKey: DialogueRecognition.key).flatMap(InterpretationSpeed.init(rawValue:)) ?? .balanced
        recognitionSpeed = speed
        recognition = DialogueRecognitionControl(speed)
        let saved: AppLanguage? = defaults.string(forKey: "dialogue.replyLanguage")
            .flatMap(AppLanguage.init(rawValue:)).flatMap { $0 == listener.homeLanguage ? nil : $0 }
        automaticLanguage = defaults.object(forKey: "dialogue.automaticLanguage") as? Bool ?? (saved == nil)
        let initial = saved ?? ConversationTurn.partnerLanguage(source: listener.source, target: listener.target, home: listener.homeLanguage)
        initialReplyLanguage = initial
        language = initial
        notebook.observe(minutes)
    }

    var realtimeBusy: Bool { listener.isBusy || listener.isRunning || listener.isReplaying }
    var playbackDevice: DialogueDevice { devicePreference ?? device }
    var canAct: Bool { !realtimeBusy && (phase == .idle || phase == .capturing) }
    var canBeginReply: Bool { canAct && editor == nil }
    var canConfigureDialogue: Bool { phase == .idle && !realtimeBusy }
    var amountQuestion: DialogueQuestion? {
        guard let last = entries.last(where: { $0.speaker == .partner }), last.kind == .heard,
              last.sourceLanguage == language else { return nil }
        return DialogueQuestion.contextual(in: last.original)
    }

    /// Browsing never acquires, releases, or reconfigures the microphone.
    func open() {
        if phase == .idle && devicePreference == nil {
            device = AudioController.headphonesSelected ? .headphones : .phone
        }
        do { enrolled = !(try WearerVoiceprint.read()).isEmpty }
        catch { message = error.localizedDescription }
    }

    var homeLanguage: AppLanguage { listener.homeLanguage }

    func homeChanged(from previous: AppLanguage) {
        if initialReplyLanguage == homeLanguage {
            initialReplyLanguage = previous
            defaults.set(previous.rawValue, forKey: "dialogue.replyLanguage")
        }
        if language == homeLanguage { language = initialReplyLanguage }
    }

    func selectLanguage(_ choice: AppLanguage?) {
        guard canConfigureDialogue, choice != homeLanguage else { return }
        automaticLanguage = choice == nil
        defaults.set(automaticLanguage, forKey: "dialogue.automaticLanguage")
        if let choice {
            initialReplyLanguage = choice
            language = choice
            defaults.set(choice.rawValue, forKey: "dialogue.replyLanguage")
        }
    }

    func selectRecognitionSpeed(_ speed: InterpretationSpeed) {
        guard canAct, speed != recognitionSpeed else { return }
        recognition.speed = speed
        recognitionSpeed = speed
        updateActivity()
        defaults.set(speed.rawValue, forKey: DialogueRecognition.key)
    }

    func selectDevice(_ choice: DialogueDevice?) {
        guard canAct, devicePreference != choice else { return }
        devicePreference = choice
        if phase == .capturing {
            drain(switchingDevice: true) { [weak self] in self?.launch() }
        } else {
            device = choice ?? (AudioController.headphonesSelected ? .headphones : .phone)
        }
    }

    func replaceArchived(_ record: SavedDialogue, with next: MeetingMinutes) async -> Bool {
        guard archive.available(record), resumingID != record.id,
              record.id != minutes.id || phase == .idle else { return false }
        if record.id == minutes.id { cancelTranslations() }
        guard await archive.replace(record, with: next) else { return false }
        if record.id == minutes.id, phase == .idle, let saved = SavedDialogue(next) {
            clearUndo()
            pendingSend = nil
            history = DialogueTranscript(resuming: saved)
            notebook.resume(next)
            minutes = next
            entries = history.entries
        }
        return true
    }

    func resume(_ record: SavedDialogue) {
        guard canConfigureDialogue, archive.available(record), !record.turns.isEmpty else { return }
        automaticExtraction = nil
        start(approved: textProfile, continuing: record)
        if resumingID == record.id { didResume.send() }
    }

    func start(enrollment: Bool = false, additional: Bool = false, approved: TranslationProfile? = nil,
               continuing record: SavedDialogue? = nil) {
        guard phase == .idle else { return }
        if !enrollment, !textProfile.allowsStart(approved: approved) {
            message = "翻译设置已变化，请重新确认后开始。"
            return
        }
        guard listener.reserveDialogueAudio() else { return }
        pendingSend = nil
        resumingID = record?.id
        if !enrollment { cancelTranslations() }
        gallery = VoiceGallery()
        if automaticLanguage && !enrollment {
            language = listener.isBidirectional ? listener.target : initialReplyLanguage
        }
        if !enrollment { beginActivity() }
        launch(enrollment: enrollment, newConversation: !enrollment, additional: additional, continuing: record)
    }

    private func launch(enrollment: Bool = false, newConversation: Bool = false, additional: Bool = false,
                        notice: String? = nil, continuing record: SavedDialogue? = nil) {
        switchingDevice = false
        preview = nil
        let token = UUID()
        epoch = token
        let analyzer = models ?? GroupSpeechAnalyzer()
        models = analyzer
        let restoring = !enrollment && !newConversation && translationPool != nil
        if !restoring { sessionProfile = enrollment ? Self.localProfile : textProfile }
        let remote = sessionConnection
        typingFallback = nil
        let required = ModelResource.dialogue(partner: language, enrollment: enrollment, localTranslation: remote == nil, automatic: automaticLanguage, home: homeLanguage)
        preparationResources = restoring ? [] : required
        attempted.removeAll()
        phase = .preparing
        message = restoring ? "正在恢复收音…" : "正在检查本次所需模型"
        task = Task {
            do {
                if !restoring {
                    try await listener.modelLibrary.checkForStartup(required, allowUnavailablePairs: automaticLanguage)
                    try validate(token)
                    if listener.modelPreferences.travelLocalOnly, let missing = required.first(where: {
                        let state = listener.modelLibrary.states[$0]
                        return state != .installed && state != .cached
                    }) {
                        throw PipelineError.message("离线旅行模式需要「\(missing.title)」。请先在旅行包或模型中心准备资源。")
                    }
                }
                if !restoring && (!enrollment || additional) {
                    owner = try WearerVoiceprint.read()
                    enrolled = !owner.isEmpty
                }
                if !enrollment && !restoring {
                    for pair in (automaticLanguage || remote != nil ? [] : LiveLanguagePair.dialoguePairs(partner: language, home: homeLanguage)) {
                        let from = pair.source, to = pair.target
                        let status = listener.modelLibrary.states[.translation(from, to)]
                        if status != .installed {
                            let source = Locale.Language(identifier: from.rawValue)
                            let target = Locale.Language(identifier: to.rawValue)
                            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                                prepareWaiter = waiter
                                preparePair = (from, to)
                                configuration = .init(source: source, target: target)
                                message = "正在准备本次所需模型"
                            }
                            try validate(token)
                        }
                    }
                    translationPool = try TextTranslationPool(
                        connection: remote, use: .dialogue,
                        instructions: sessionProfile.instructions, automaticFallback: sessionProfile.automaticFallback
                    )
                }
                try validate(token)
                guard await AudioController.requestPermission() else { throw PipelineError.message("请允许麦克风访问后重试。") }
                try validate(token)
                let localCount = required.filter { resource in
                    let state = listener.modelLibrary.states[resource]
                    return state == .installed || state == .cached
                }.count
                let order = DialogueStartup(enrollment: enrollment, restoring: restoring,
                                            required: required.count, onDevice: localCount)
                let wide = ModelResource.dialogueSpeech(partner: language, home: homeLanguage, automatic: automaticLanguage) == .worldSpeech
                if order == .prepareThenCapture {
                    message = enrollment ? "正在准备声纹模型，尚未收音。" : "正在准备本机资源，完成后开始收音。"
                    try await analyzer.prepare(enrollment: enrollment, wide: wide, library: listener.modelLibrary)
                    try validate(token)
                }
                if !enrollment && listener.modelPreferences.catalog.profile(for: .dialogue) != sessionProfile {
                    throw PipelineError.message("翻译设置已变化，请重新确认后开始。")
                }
                var changedDuringStart = false
                let changed: @MainActor () -> Void = { [weak self] in
                    guard let self, self.epoch == token else { return }
                    if self.phase == .preparing {
                        guard !changedDuringStart else { return }
                        if enrollment { self.fail("设备已变化，请重新开始采样。", token: token); return }
                        // Seal the old route immediately. Its one consumer drains
                        // validated opening samples before negotiating a new input.
                        changedDuringStart = true
                        self.audio.finishTurnCapture(keepingSessionActive: true)
                        self.bufferingOpening = false
                        self.message = "设备已变化，正在处理已收音的开头，随后重新连接。"
                    }
                    else if self.phase == .capturing { self.drain(switchingDevice: true) { [weak self] in self?.launch() } }
                    else if self.phase == .enrolling { self.fail("设备已变化，请重新开始采样。", token: token) }
                }
                let failed: @MainActor (String) -> Void = { [weak self] reason in self?.fail(reason, token: token) }
                let status: @MainActor (AudioSnapshot) -> Void = { [weak self] snapshot in
                    guard let self, self.epoch == token, self.phase == .capturing else { return }
                    self.message = snapshot.detail
                }
                let fifo: BufferedMicrophoneAudio
                if devicePreference == .phone {
                    device = .phone
                    try await audio.configurePhoneMicrophone()
                    try validate(token)
                    fifo = try audio.start(side: .both, onLevel: { _ in }, onRouteFailure: failed)
                } else if listener.captureSource == .headset {
                    device = .headphones
                    let side = listener.outputSide
                    _ = try await audio.configure(source: listener.captureSource, side: side, farField: !enrollment)
                    try validate(token)
                    fifo = try audio.start(side: side, onInputStatus: status, onLevel: { _ in }, onRouteFailure: failed)
                } else {
                    let source: CaptureSource = devicePreference == nil ? .automatic : listener.captureSource
                    fifo = try await audio.startListening(source: source, side: listener.outputSide, farField: !enrollment,
                                                          onInputStatus: status, onDeviceChange: changed,
                                                          onLevel: { _ in }, onFailure: failed)
                    device = audio.snapshot.output.isHeadphones ? .headphones : .phone
                }
                try validate(token)
                let useHeadsetGain = !enrollment && listener.enhanceHeadset && audio.snapshot.microphone == .headset
                if useHeadsetGain { fifo.enableHeadsetEnhancement() }
                if order == .captureThenPrepare {
                    openingFIFO = fifo
                    if !changedDuringStart {
                        bufferingOpening = true
                        message = "已收音 · " + audio.snapshot.inputModeLabel + "。模型加载中，开头暂存在内存。"
                    }
                    try await analyzer.prepare(enrollment: false, wide: wide, library: listener.modelLibrary)
                    try validate(token)
                    guard listener.modelPreferences.catalog.profile(for: .dialogue) == sessionProfile else {
                        throw PipelineError.message("翻译设置已变化，已停止收音。")
                    }
                }
                if !changedDuringStart, audio.needsDeviceSwitch { changed(); try validate(token) }
                if !changedDuringStart { try audio.validateOpeningCapture(fifo) }
                try fifo.validateOpening(allowFinishedInput: changedDuringStart)
                openingFIFO = nil
                bufferingOpening = false
                if newConversation {
                    focusedGuest = nil
                    if let record, !archive.available(record) { throw PipelineError.message("对话记录已变化，请重新打开。") }
                    let fresh = record.map { MeetingMinutes(resuming: $0) } ?? MeetingMinutes()
                    if record != nil { notebook.resume(fresh) }
                    else { notebook.observe(fresh, retainingQuestions: minutes.lines.isEmpty) }
                    archive.begin(fresh.id, resuming: record)
                    forgotten = nil
                    resumingID = nil
                    lockedGuest = nil
                    clearUndo()
                    speechCache.clear()
                    history = record.map { DialogueTranscript(resuming: $0) } ?? DialogueTranscript(existing: [])
                    minutes = fresh
                    entries = history.entries
                    if automaticLanguage, let prior = record?.turns.last(where: { $0.meetingLine.isIncoming }),
                       let code = prior.source, let lastGuest = AppLanguage(rawValue: code), lastGuest != homeLanguage {
                        language = lastGuest
                    }
                    beganConversation = true
                }
                phase = enrollment ? .enrolling : .capturing
                if enrollment { message = "声纹模型已就绪，请一个人自然说约五秒，然后停顿。" }
                else if let notice { message = notice }
                else if device == .headphones { message = audio.snapshot.inputModeLabel + " · 耳机播报" }
                else if devicePreference == .headphones { message = "正在连续听译 · 等待耳机输出" }
                else { message = "正在连续听译 · 点喇叭可外放" }
                if changedDuringStart {
                    phase = .finishing
                    switchingDevice = true
                    afterDrain = { [weak self] in self?.launch() }
                    message = "正在处理开头并切换音频设备…"
                }
                try await analyzer.consume(fifo, enrollment: enrollment, recognition: recognition,
                                           farField: useHeadsetGain, automaticLanguage: automaticLanguage, receive: { [weak self] line in
                    guard let self else { throw CancellationError() }
                    try self.receive(line, token: token)
                }, register: { [weak self] vector in
                    guard let self else { throw CancellationError() }
                    try self.validate(token)
                    try WearerVoiceprint.save(vector, additional: additional)
                    self.enrolled = true
                })
                try validate(token)
                audio.stop(keepingSessionActive: switchingDevice)
                task = nil
                if let next = afterDrain { afterDrain = nil; next() }
                else { reset(enrollment ? "我的声纹已保存在本机。" : "本次连续对话已结束。", finishTranslations: true) }
            } catch {
                guard epoch == token, !Task.isCancelled else { return }
                if phase == .capturing && audio.needsDeviceSwitch {
                    // The reader already exited. There is no consumer left to drain.
                    earRun = UUID()
                    earWorker?.cancel(); earWorker = nil; activeEar = nil; earQueue.removeAll()
                    audio.stop(keepingSessionActive: true)
                    launch()
                } else { fail(error.localizedDescription, token: token) }
            }
        }
    }

    func prepare(using session: TranslationSession) async {
        guard phase == .preparing, let (from, to) = preparePair, !attempted.contains(LiveLanguagePair(source: from, target: to)),
              session.sourceLanguage?.languageCode == Locale.Language(identifier: from.rawValue).languageCode,
              session.targetLanguage?.languageCode == Locale.Language(identifier: to.rawValue).languageCode else { return }
        attempted.insert(LiveLanguagePair(source: from, target: to))
        let token = epoch
        do {
            try await listener.modelLibrary.prepareTranslation(session, from: from, to: to)
            try validate(token)
            guard await LanguageAvailability().status(from: Locale.Language(identifier: from.rawValue),
                                                      to: Locale.Language(identifier: to.rawValue)) == .installed
            else { throw PipelineError.message("翻译资源尚未安装完成。") }
            try validate(token)
            preparePair = nil
            configuration = nil
            prepareWaiter?.resume()
            prepareWaiter = nil
        } catch { fail(error.localizedDescription, token: token) }
    }

    private func receive(_ input: GroupUtterance, token: UUID) throws {
        try validate(token)
        let heardAt = ProcessInfo.processInfo.systemUptime
        let line = GroupUtterance(text: TranslationPreferences.load().corrected(input.text, source: input.source),
                                  source: input.source, embedding: input.embedding, mixed: input.mixed)
        let party: VoiceParty = line.mixed || line.source == nil ? .unidentified : gallery.identify(
            line.embedding, owner: owner, language: line.source, pendingLabels: Array(pendingSpeakers.values), home: homeLanguage,
            allowNewGuest: lockedGuest == nil
        )
        guard DialogueFocus.allows(party, mixed: line.mixed, locked: lockedGuest) else { return }
        guard let source = line.source, automaticLanguage || source == homeLanguage || source == language else {
            history.addSpoken(line, translation: "", party: party, direction: nil, partner: language, heardAt: heardAt, home: homeLanguage)
            publishLine()
            message = automaticLanguage ? "这句语种未确定，已保留原文。" : "这句语言未确认或不在当前语言组合，已保留原文。"
            return
        }
        let direction = GroupDirection(source: source, partner: language, party: party, enrolled: !owner.isEmpty,
                                       mixed: line.mixed, device: device, automatic: automaticLanguage, home: homeLanguage)
        let partner = direction.partnerLanguage
        if language != direction.nextReplyLanguage { language = direction.nextReplyLanguage }
        if source == direction.target {
            history.addSpoken(line, translation: line.text, party: party, direction: direction, partner: partner, heardAt: heardAt)
            publishLine()
            return
        }
        let id = history.addSpoken(line, translation: "", party: party, direction: direction, partner: partner,
                                   pending: true, heardAt: heardAt)
        if cacheSpeech, let samples = input.reviewSamples { speechCache.insert(samples, id: id); scheduleExpiry() }
        let job = DialogueTranslationJob(id: id, original: line.text, pair: .init(source: source, target: direction.target),
                                         capture: token, automaticHeadphones: direction.automaticHeadphones,
                                         queuedAt: heardAt)
        guard let pool = translationPool else {
            history.finishTranslation(job, notice: "翻译暂不可用，已保留原文。")
            publishLine()
            return
        }
        if let skipped = translationQueue.append(job) {
            history.finishTranslation(skipped, notice: "翻译积压，已保留原文。")
        }
        publishLine()
        translateQueuedLines(using: pool)
    }

    /// A microphone handoff changes the audio epoch but does not start new minutes.
    /// Older text may still arrive; only the current capture can enqueue sound.
    private func translateQueuedLines(using pool: TextTranslationPool) {
        guard translationWorker == nil else { return }
        let conversation = minutes.id
        let approved = sessionProfile
        let work = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled, minutes.id == conversation, translationWorker?.pool === pool { translationWorker = nil }
                if translationPool !== pool { pool.cancel() }
            }
            while !Task.isCancelled, minutes.id == conversation, let job = translationQueue.next() {
                defer { if preview?.id == job.id { preview = nil } }
                guard permitsText(approved) else { cancelQueuedLines(); return }
                do {
                    let text = try await pool.translate(job.original, from: job.pair.source, to: job.pair.target,
                                                        onPartial: { [weak self] partial in
                        guard let self, !Task.isCancelled, self.minutes.id == conversation, self.permitsText(approved),
                              let draft = DialogueTranslationPreview(
                                partial, job: job, current: self.entries.last(where: { $0.id == job.id }),
                                activeCapture: self.phase == .capturing ? self.epoch : nil,
                                reassigning: self.pendingSpeakers[job.id] != nil
                              ), self.preview != draft else { return }
                        self.preview = draft
                    }).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !Task.isCancelled, minutes.id == conversation else { return }
                    guard permitsText(approved) else { cancelQueuedLines(); return }
                    guard !text.isEmpty else { throw PipelineError.message("没有返回译文。") }
                    let origin = job.memoryNotice(pool.memoryMatch, translation: text)
                    let updated = history.finishTranslation(job, text: text, notice: origin)
                    // A trimmed row can still belong to the minutes. Never
                    // overwrite the source or attribution of a repaired row.
                    if updated || !history.entries.contains(where: { $0.id == job.id }),
                       let index = minutes.index(of: job.id), minutes.lines[index].original == job.original {
                        minutes.completeDialogueTranslation(job, text: text)
                        if phase == .capturing { listeningAlerts.receive(minutes.lines[index]) }
                    }
                    guard updated else { pool.resetContext(); continue }
                    entries = history.entries
                    if phase == .capturing, pendingSpeakers[job.id] == nil,
                       job.canAutoPlay(during: epoch, device: device, now: ProcessInfo.processInfo.systemUptime),
                       AVSpeechSynthesisVoice(language: job.pair.target.speechLocale) != nil {
                        enqueueEarpiece(text, id: job.id, language: job.pair.target, token: epoch)
                    }
                } catch {
                    guard !Task.isCancelled, minutes.id == conversation else { return }
                    guard permitsText(approved) else { cancelQueuedLines(); return }
                    let missing = (error as? MissingTranslationPack).flatMap { $0.supported ? $0.pair : nil }
                    if history.finishTranslation(job, missingPack: missing, notice: missing == nil ? error.localizedDescription : nil) {
                        entries = history.entries
                    }
                }
            }
        }
        translationWorker = (pool, approved, work)
    }

    private func permitsText(_ profile: TranslationProfile) -> Bool {
        let settings = listener.modelPreferences
        return DialogueStartup.permitsText(profile, current: settings.catalog.profile(for: .dialogue),
                                           localOnly: settings.travelLocalOnly)
    }

    /// The microphone can already be released, with the speech session
    /// reset to local, while its original provider is still translating.
    func stopOnlineWorkForTravel() {
        guard phase == .idle else { return }
        if pendingSend?.profile.connection != nil { pendingSend = nil }
        for (id, request) in assignments.filter({ $0.value.online }) {
            request.task.cancel()
            assignments[id] = nil
            pendingSpeakers[id] = nil
        }
        if translationWorker?.profile.connection != nil { cancelQueuedLines() }
    }

    private func cancelTranslations() {
        for edit in assignments.values { edit.task.cancel() }
        assignments.removeAll()
        pendingSpeakers.removeAll()
        cancelQueuedLines()
    }

    private func cancelQueuedLines() {
        preview = nil
        translationWorker?.task.cancel()
        if let pool = translationWorker?.pool, pool !== translationPool { pool.cancel() }
        translationWorker = nil
        translationQueue.removeAll()
        translationPool?.cancel()
        translationPool = nil
        if history.entries.contains(where: \.translationPending) {
            history.cancelPendingTranslations()
            entries = history.entries
        }
    }

    var lockOptions: [Int] { gallery.recognizedGuests.sorted() }

    func lockSpeaker(_ index: Int?) {
        guard phase == .capturing else { return }
        if let index, !lockOptions.contains(index) { return }
        lockedGuest = index
        selectGuest(index)
        translationPool?.resetContext()
        updateActivity()
    }

    func setSpeechCache(_ enabled: Bool) {
        guard canAct || !enabled else { return }
        cacheSpeech = enabled
        if !enabled {
            cacheExpiry?.cancel()
            cacheExpiry = nil
            speechCache.clear()
        }
    }

    private func scheduleExpiry() {
        guard cacheExpiry == nil, let expiry = speechCache.nextExpiry else { return }
        cacheExpiry = Task { [weak self] in
            let delay = max(0, expiry - ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.cacheExpiry = nil
            self.speechCache.purge(now: ProcessInfo.processInfo.systemUptime)
            self.scheduleExpiry()
        }
    }

    func cachedSpeech(_ id: UUID) -> [Float]? {
        guard cacheSpeech, beganConversation, entries.contains(where: { $0.id == id }) else { return nil }
        return speechCache.clip(id)
    }

    private func clearUndo() {
        undoTask?.cancel()
        undoTask = nil
        undoItem = nil
        undoID = nil
    }

    func deleteTurn(_ id: UUID) {
        guard canAct, let position = minutes.index(of: id) else { return }
        let before = entries.firstIndex { $0.id == id }.flatMap { i in i + 1 < entries.count ? entries[i + 1].id : nil }
        assignments[id]?.task.cancel()
        assignments[id] = nil
        pendingSpeakers[id] = nil
        translationQueue.remove(id)
        if preview?.id == id { preview = nil }
        withdrawAudio(for: id)
        translationPool?.resetContext()
        speechCache.discard(id)
        guard let line = minutes.removeTurn(id) else { return }
        clearUndo()
        undoItem = (line, position, history.removeTurn(id), before)
        undoID = id
        entries = history.entries
        undoTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.clearUndo()
        }
    }

    func undoDeletion() {
        guard canAct, let item = undoItem, minutes.index(of: item.line.id) == nil else { return }
        minutes.restoreTurn(item.line, at: item.position)
        if let entry = item.entry {
            let next = item.before.flatMap { key in entries.firstIndex { $0.id == key } }
            let index = next ?? max(0, entries.count - (minutes.lines.count - item.position - 1))
            history.restoreTurn(entry, at: index)
            entries = history.entries
        }
        clearUndo()
    }

    func selectGuest(_ guest: Int?) {
        guard phase == .capturing, focusedGuest != guest, lockedGuest == nil || lockedGuest == guest else { return }
        if let guest, lockedGuest != guest, !guestOptions.contains(guest) { return }
        focusedGuest = guest
        earQueue = earQueue.filter { mayPlay($0) }
        if let activeEar, !activeEar.manual,
           !activeEar.matches(row: entries.last(where: { $0.id == activeEar.id }), focusedGuest: guest) {
            interruptCurrentEarpiece()
        }
    }

    private func mayPlay(_ item: DialogueEarItem) -> Bool {
        item.allowed(for: entries.last(where: { $0.id == item.id }), focusedGuest: focusedGuest)
    }

    private func enqueueEarpiece(_ text: String, id: UUID, language: AppLanguage, token: UUID, manual: Bool = false) {
        let item = DialogueEarItem(id: id, text: text, language: language, manual: manual)
        guard device == .headphones, phase == .capturing, epoch == token, mayPlay(item) else { return }
        earQueue = earQueue.filter { mayPlay($0) }
        if earQueue.count >= 8 { earQueue.removeFirst(); message = "耳机播报积压，较早的译文可看字幕。" }
        earQueue.append(item)
        drainEarQueue(token: token)
    }

    private func drainEarQueue(token: UUID) {
        guard earWorker == nil, phase == .capturing, !earQueue.isEmpty else { return }
        let run = UUID()
        earRun = run
        earWorker = Task {
            do {
                while phase == .capturing && !earQueue.isEmpty {
                    try validate(token)
                    guard earRun == run else { return }
                    let item = earQueue.removeFirst()
                    // TTS can lag well behind the translation worker. Recheck
                    // age and focus here, while explicit replays stay available.
                    guard mayPlay(item) else { continue }
                    activeEar = item
                    do {
                        for part in ReplayPolicy.chunks(for: item.text) {
                            try validate(token)
                            try await audio.speak(part, language: item.language, rate: Float(listener.speakingRate)) { [weak self] in
                                guard let self, self.earRun == run else { return }
                                self.markPlayed(item.id)
                            }
                        }
                    } catch PipelineError.synthesisBacklog {
                        try validate(token)
                        message = "这句未完整播出，字幕已保留。正在继续听译。"
                    }
                }
                if epoch == token && earRun == run { activeEar = nil; earWorker = nil }
            } catch {
                guard !Task.isCancelled, earRun == run, epoch == token else { return }
                if phase == .capturing, audio.needsDeviceSwitch {
                    drain(switchingDevice: true) { [weak self] in self?.launch() }
                } else { fail(error.localizedDescription, token: token) }
            }
        }
    }

    private func markPlayed(_ id: UUID) {
        if history.markAudioStarted(id) { entries = history.entries }
    }

    func reviewSelection(_ id: UUID) -> RepairSelection? {
        guard canAct, pendingSpeakers[id] == nil else { return nil }
        return RepairSelection.select(entries, id: id, tool: .dialogue, extract: { $0.repairLine })
    }

    func adoptRepair(_ candidate: CaptionRepairCandidate, for selected: RepairSelection) -> Bool {
        guard selected.tool == .dialogue, reviewSelection(selected.id)?.line == selected.line,
              candidate.isChange(from: selected.line) else { return false }
        var amended = history
        guard amended.adopt(candidate, for: selected.line) else { return false }
        if minutes.index(of: selected.id) != nil, !minutes.adopt(candidate, for: selected.line) { return false }
        withdrawAudio(for: selected.id)
        translationQueue.remove(selected.id)
        translationPool?.resetContext()
        history = amended
        entries = amended.entries
        return true
    }

    private func withdrawAudio(for id: UUID) {
        earQueue.removeAll { $0.id == id }
        if activeEar?.id == id { interruptCurrentEarpiece() }
    }

    private func interruptCurrentEarpiece() {
        earRun = UUID()
        earWorker?.cancel(); earWorker = nil; activeEar = nil
        audio.stopSpeech()
        drainEarQueue(token: epoch)
    }

    func end() {
        if phase == .capturing { drain(then: nil) }
        else { reset("已停止。") }
    }

    private func drain(switchingDevice: Bool = false, then next: (() -> Void)?) {
        self.switchingDevice = switchingDevice
        afterDrain = next
        phase = .finishing
        preview = nil
        message = switchingDevice ? "正在切换音频设备…" : "正在处理最后一段发言…"
        earRun = UUID(); activeEar = nil
        earWorker?.cancel(); earWorker = nil; earQueue.removeAll()
        audio.finishTurnCapture(keepingSessionActive: switchingDevice)
    }

    private func quietForAction(_ action: @escaping () -> Void) {
        guard canAct, listener.reserveDialogueAudio() else { return }
        resumeAfterAction = phase == .capturing
        if !resumeAfterAction { sessionProfile = textProfile }
        if resumeAfterAction { drain(then: action) } else { action() }
    }

    private func askToSend(_ text: String, title: String, button: String, send: @escaping @MainActor () -> Void) {
        pendingSend = SendApproval(title: title, button: button, text: text, profile: textProfile,
                                   epoch: epoch, phase: phase, send: send)
    }

    func confirm(_ request: SendApproval) {
        pendingSend = nil
        guard request.epoch == epoch, request.phase == phase, request.profile == textProfile else {
            message = "对话或翻译模型已变化，请重新确认。"
            return
        }
        request.send()
    }

    func play(_ entry: DialogueEntry) {
        guard canAct, pendingSpeakers[entry.id] == nil, let row = entries.first(where: { $0.id == entry.id }),
              let destination = row.playback(in: playbackDevice) else { return }
        switch destination {
        case .phoneSpeaker(let target):
            quietForAction { [weak self] in
                self?.publicSpeech(original: row.original, text: row.translated, language: target, question: nil, entryID: row.id)
            }
        case .earpiece(let target):
            hearPrivately(row.translated, id: row.id, language: target)
        }
    }

    private func hearPrivately(_ text: String, id: UUID, language: AppLanguage) {
        guard playbackDevice == .headphones else { return }
        if phase == .capturing && device != .headphones {
            message = "正在等待耳机输出，字幕会继续更新。"
            return
        }
        let token = epoch
        if phase == .capturing {
            enqueueEarpiece(text, id: id, language: language, token: token, manual: true)
            return
        }
        guard listener.reserveDialogueAudio() else { return }
        phase = .privatePlayback
        message = "正在耳机中播放译文。"
        task = Task {
            do {
                _ = try await audio.configurePlayback(side: listener.outputSide) { [weak self] reason in
                    self?.fail(reason, token: token)
                }
                for chunk in ReplayPolicy.chunks(for: text) {
                    try validate(token)
                    try await audio.speak(chunk, language: language, rate: Float(listener.speakingRate)) { [weak self] in
                        self?.markPlayed(id)
                    }
                }
                try validate(token)
                reset("耳机播放完成。", finishTranslations: true)
            } catch { fail(error.localizedDescription, token: token) }
        }
    }

    var replyCandidate: DialogueEntry? {
        guard let last = entries.last, minutes.lines.last?.id == last.id, last.savedSpeaker == nil, last.speaker == .partner, last.kind == .heard,
              !last.overlapping, !last.isProvisional, last.supersededBy == nil, !last.translationPending,
              pendingSpeakers[last.id] == nil, last.sourceLanguage != nil, last.sourceLanguage != last.homeLanguage else { return nil }
        return last
    }

    func saySuggestion(_ value: String, replyingTo row: DialogueEntry, approved: MeetingConnection?) {
        guard phase == .capturing, row == replyCandidate, textConnection == approved,
              let destination = row.sourceLanguage, !value.isEmpty, value.count <= 100 else { return }
        quietForAction { [weak self] in
            guard let self else { return }
            guard self.replyCandidate?.id == row.id, self.replyCandidate?.sourceLanguage == destination,
                  self.sessionConnection == approved else {
                self.completeAction(notice: "对话已更新，请核对最新一句后再回复。")
                return
            }
            let token = self.epoch
            self.phase = .preparing
            self.message = "正在翻译回复…"
            self.task = Task {
                do {
                    let text = try await DialogueTextTranslation.translate(value, from: row.homeLanguage, to: destination,
                                                                          profile: self.sessionProfile)
                    try self.validate(token)
                    self.history.addReply(original: value, translated: text, kind: .reply(destination), language: destination,
                                          home: row.homeLanguage)
                    self.publishLine()
                    guard AVSpeechSynthesisVoice(language: destination.speechLocale) != nil else {
                        self.completeAction(notice: "本机没有对应朗读声音，回复已显示为文字。")
                        return
                    }
                    self.publicSpeech(original: value, text: text, language: destination, question: nil,
                                      entryID: self.history.entries.last?.id)
                } catch {
                    guard self.epoch == token, !Task.isCancelled else { return }
                    self.completeAction(notice: "回复失败。\(error.localizedDescription)")
                }
            }
        }
    }

    func ask(_ question: DialogueQuestion, approved: Bool = false) {
        if case .confirm = question, amountQuestion != question { return }
        let local = question.phrase(in: homeLanguage)
        let source = local == nil ? AppLanguage.chinese : homeLanguage
        let prompt = local ?? question.prompt
        if !approved, phase == .idle, textConnection != nil, question.phrase(in: language) == nil {
            askToSend(prompt, title: "在线翻译并外放？", button: "播放") { [weak self] in
                self?.ask(question, approved: true)
            }
            return
        }
        let selectedLanguage = language
        quietForAction { [weak self] in
            guard let self else { return }
            // The last buffered words may identify a new guest language while capture drains.
            // A quoted amount belongs to the entry on which the user tapped.
            let destination: AppLanguage
            if case .confirm = question { destination = selectedLanguage }
            else { destination = self.language }
            if let canned = question.phrase(in: destination) {
                self.publicSpeech(original: prompt, text: canned, language: destination, question: question)
                return
            }
            let token = self.epoch
            self.phase = .preparing
            self.preparationResources = []
            self.message = "正在翻译追问…"
            self.task = Task {
                do {
                    let text = try await DialogueTextTranslation.translate(prompt, from: source, to: destination,
                                                                          profile: self.sessionProfile)
                    try self.validate(token)
                    self.publicSpeech(original: prompt, text: text, language: destination, question: question)
                } catch {
                    guard self.epoch == token, !Task.isCancelled else { return }
                    self.completeAction(notice: "追问翻译失败。\(error.localizedDescription)")
                }
            }
        }
    }

    private func publicSpeech(original: String, text: String, language: AppLanguage, question: DialogueQuestion?, entryID: UUID? = nil) {
        var playbackID = entryID
        let input = question == .writeNumber ? DialogueEditor(purpose: .partnerInput, language: language, partnerPrompt: text, homeLanguage: homeLanguage) : nil
        if question != nil {
            let local = question?.phrase(in: homeLanguage)
            history.addReply(original: local ?? original, translated: text, kind: .prompt, language: language,
                             home: homeLanguage, source: local == nil ? .chinese : homeLanguage)
            publishLine()
            playbackID = history.entries.last?.id
            if AVSpeechSynthesisVoice(language: language.speechLocale) == nil {
                finishQuestion(input, notice: "设备上没有\(language.localizedName)朗读声音，追问已显示为文字。")
                return
            }
        }
        phase = .externalPlayback
        message = "正在用手机扬声器播放，收音已暂停。"
        let token = epoch
        reply.speakPrompt(original: original, translated: text, language: language, rate: Float(listener.speakingRate),
                          onStopped: { [weak self] in
            guard let self, self.epoch == token else { return }
            self.reset(self.reply.message)
            self.typingFallback = input
        }, onFirstAudio: { [weak self] in
            if let playbackID { self?.markPlayed(playbackID) }
        }, onPlayed: { [weak self] in
            guard let self, self.epoch == token else { return }
            self.finishQuestion(input)
        })
    }

    func beginCorrection(of id: UUID) {
        guard pendingSpeakers[id] == nil, let draft = history.editorForCorrection(of: id) else { return }
        quietForAction { [weak self] in self?.editor = draft; self?.phase = .editing }
    }

    func submitEditor(_ id: UUID, text: String, approved: Bool = false) {
        guard phase == .editing, !isEditingPlayback, let draft = editor, draft.id == id, draft.accepts(text) else { return }
        switch draft.purpose {
        case .partnerInput:
            guard history.addPartnerInput(text, editor: draft) else { return }
            publishLine()
            completeAction()
        case .correction(let oldID):
            if !approved, textConnection != nil {
                askToSend(text, title: "重译更正并外放？", button: "播放") { [weak self] in
                    self?.submitEditor(id, text: text, approved: true)
                }
                return
            }
            isEditingPlayback = true
            let token = epoch
            reply.speakCorrection(text, from: draft.homeLanguage, language: draft.language, rate: Float(listener.speakingRate), profile: sessionProfile, onStopped: { [weak self] in
                guard let self, self.epoch == token else { return }
                self.isEditingPlayback = false
            }, onPlayed: { [weak self] in
                guard let self, self.epoch == token, self.editor?.id == id else { return }
                guard self.history.recordCorrection(of: oldID, original: text, translated: self.reply.translated) else {
                    self.completeAction(notice: "原记录已变化，请核对对话内容。")
                    return
                }
                self.translationQueue.remove(oldID)
                self.publishLine()
                self.completeAction()
            })
        }
    }

    func cancelEditor(_ id: UUID) { if editor?.id == id { reset("已取消，收音保持关闭。") } }
    func showTypingFallback() {
        guard let input = typingFallback else { return }
        quietForAction { [weak self] in
            guard let self else { return }
            self.typingFallback = nil
            self.finishQuestion(input)
        }
    }

    private func finishQuestion(_ input: DialogueEditor?, notice: String? = nil) {
        if let input {
            editor = input
            phase = .editing
        } else { completeAction(notice: notice) }
    }

    private func completeAction(notice: String? = nil) {
        editor = nil
        isEditingPlayback = false
        if resumeAfterAction { resumeAfterAction = false; launch(notice: notice) }
        else { reset(notice ?? "已完成。", finishTranslations: true) }
    }

    func removeVoiceprint() {
        guard phase == .idle else { return }
        do { try WearerVoiceprint.delete(); owner = []; enrolled = false; message = "已删除我的声纹。" }
        catch { message = error.localizedDescription }
    }

    func assignSpeaker(_ entryID: UUID, to party: VoiceParty, source: AppLanguage, approved: Bool = false) {
        guard canAct, VoiceParty.assignable.contains(party),
              let row = history.entries.first(where: { $0.id == entryID }), row.canAssignSpeaker,
              let partner = row.partnerLanguage,
              row.sourceLanguage.map({ $0 == source }) ?? (source == row.homeLanguage || source == partner) else { return }
        if pendingSpeakers[entryID] == party && assignments[entryID]?.source == source { return }
        if row.party == party && row.sourceLanguage == source && !row.overlapping && pendingSpeakers[entryID] == nil { return }
        let target: AppLanguage = party == .wearer ? partner : row.homeLanguage
        if !approved, phase == .idle, textConnection != nil, source != target {
            askToSend(row.original, title: "改为\(party.label)并重译？", button: "重译") { [weak self] in
                self?.assignSpeaker(entryID, to: party, source: source, approved: true)
            }
            return
        }
        assignments[entryID]?.task.cancel()
        if preview?.id == entryID { preview = nil }
        withdrawAudio(for: entryID)
        let request = UUID()
        let capture = epoch
        let wasCapturing = phase == .capturing
        let profile = textProfile
        let online = source != target && profile.connection != nil
        pendingSpeakers[entryID] = party
        let job = Task {
            defer {
                if assignments[entryID]?.request == request {
                    assignments[entryID] = nil
                    pendingSpeakers[entryID] = nil
                }
            }
            do {
                try Task.checkCancellation()
                guard !online || permitsText(profile) else { return }
                let text = try await DialogueTextTranslation.translate(row.original, from: source, to: target, profile: profile)
                try Task.checkCancellation()
                guard !online || permitsText(profile), assignments[entryID]?.request == request,
                      let revised = history.reassign(entryID, to: party, source: source, translation: text) else { return }
                if wasCapturing && phase != .idle { gallery.reserveManualLabel(party, for: entryID) }
                translationQueue.remove(entryID)
                translationPool?.resetContext()
                minutes.updateAttribution(revised)
                entries = history.entries
                if wasCapturing, phase == .capturing, epoch == capture, revised.mayAutoPlayAfterAssignment(on: device) {
                    enqueueEarpiece(text, id: entryID, language: target, token: capture)
                }
            } catch {
                guard !Task.isCancelled, assignments[entryID]?.request == request else { return }
                message = "说话人修改未完成，原记录已保留。\(error.localizedDescription)"
            }
        }
        assignments[entryID] = (request, source, online, job)
    }

    private func validate(_ token: UUID) throws {
        try Task.checkCancellation()
        guard epoch == token else { throw CancellationError() }
    }

    func completeLocalEntry(_ id: UUID, pair: LiveLanguagePair, text: String) {
        guard history.completeLocalEntry(id, pair: pair, text: text) else { return }
        minutes.setTranslation(text, for: id)
        entries = history.entries
    }

    private func beginActivity() {
        visibleTurn = nil
        activityNotice = ""
        guard listener.lockScreenCaptions != .off, activity.sessionID == nil else { return }
        do {
            _ = try activity.begin(fromControl: false) { [weak self] id in
                guard let self, activity.sessionID == id else { return }
                activity.finish(failed: false)
                visibleTurn = nil
            }
        } catch { activityNotice = "实时活动不可用，对话仍可继续。" }
    }

    func displayChanged() {
        visibleTurn = nil
        activityNotice = ""
        if listener.lockScreenCaptions == .off { activity.finish(failed: false); return }
        if beganConversation { beginActivity() }
        updateActivity()
    }

    func endFromActivity(_ id: String) -> Bool {
        guard activity.sessionID == id else { return false }
        if phase != .finishing && phase != .idle { end() }
        return true
    }

    private func updateActivity() {
        guard activity.sessionID != nil, phase != .idle, phase != .enrolling else { return }
        let status: String
        switch phase {
        case .capturing: status = "面对面"
        case .preparing: status = "准备对话"
        case .finishing: status = "整理对话"
        case .privatePlayback, .externalPlayback: status = "播放中"
        case .editing: status = "等待输入"
        default: return
        }
        let row = entries.last
        let expiry = row?.id == visibleTurn?.id ? visibleTurn?.expires : nil
        let preview = phase == .capturing ? listener.lockScreenCaptions.dialoguePreview(row, expires: expiry) : nil
        let direction = homeLanguage.localizedName + " ⇄ " + language.localizedName
        let waiting = entries.lazy.filter(\.translationPending).count
        activity.show(phase == .preparing ? .connecting : .listening, direction: direction, pending: waiting,
                      preview: preview, dialogueState: status, recognitionMode: recognitionSpeed.title,
                      speakerLocked: lockedGuest != nil)
    }

    func checkpointConversation() {
        if beganConversation { archive.observe(minutes, force: true) }
    }

    @discardableResult
    func removeConversations(_ ids: Set<UUID>) async -> Bool {
        guard resumingID.map({ !ids.contains($0) }) ?? true else { return false }
        let removed = await archive.remove(ids)
        if removed.contains(minutes.id) {
            forgotten = minutes.id
            clearDeletedConversationIfIdle()
        }
        return !ids.isEmpty && removed == ids
    }

    private func clearDeletedConversationIfIdle() {
        guard phase == .idle, forgotten == minutes.id, !beganConversation else { return }
        cancelTranslations()
        clearUndo()
        pendingSend = nil
        typingFallback = nil
        history = DialogueTranscript(existing: [])
        entries = []
        minutes = MeetingMinutes()
        forgotten = nil
        message = ""
    }

    private func publishLine() {
        if let last = history.entries.last {
            minutes.recordDialogue(last)
            if phase == .capturing, let index = minutes.index(of: last.id) {
                listeningAlerts.receive(minutes.lines[index])
            }
        }
        entries = history.entries
    }
    private func fail(_ reason: String, token: UUID) { if epoch == token { reset(reason) } }
    private func reset(_ note: String, finishTranslations: Bool = false) {
        activity.finish(failed: false)
        activityNotice = ""
        visibleTurn = nil
        switchingDevice = false
        epoch = UUID()
        afterDrain = nil
        task?.cancel(); task = nil
        openingFIFO?.discard()
        openingFIFO = nil
        bufferingOpening = false
        preview = nil; focusedGuest = nil
        earRun = UUID(); activeEar = nil
        earWorker?.cancel(); earWorker = nil; earQueue.removeAll()
        reply.cancel()
        audio.stop()
        if finishTranslations {
            // Release the mic immediately. The worker retains its original pool
            // and can only fill this conversation's text until a new one starts.
            if translationWorker == nil { translationPool?.cancel() }
            translationPool = nil
        } else { cancelTranslations() }
        sessionProfile = Self.localProfile
        pendingSend = nil
        preparePair = nil; configuration = nil; editor = nil
        prepareWaiter?.resume(throwing: CancellationError())
        prepareWaiter = nil
        gallery = VoiceGallery(); owner = []
        lockedGuest = nil
        resumingID = nil
        setSpeechCache(false)
        resumeAfterAction = false; isEditingPlayback = false; typingFallback = nil
        models = nil
        if beganConversation {
            let canAnalyze = archive.saves(minutes.id)
            archive.finish(minutes)
            if canAnalyze, finishTranslations, let service = automaticExtraction, !minutes.lines.isEmpty {
                let id = minutes.id
                let settings = listener.modelPreferences
                let store = archive
                Task {
                    await store.flush()
                    guard let record = store.conversations.first(where: { $0.id == id }),
                          settings.dialogueAssistant == service else { return }
                    store.extract(record, service: service, preferences: settings)
                }
            }
            if entries.isEmpty && minutes.lines.isEmpty { minutes = MeetingMinutes() }
        }
        automaticExtraction = nil
        beganConversation = false
        phase = .idle
        listener.releaseDialogueAudio()
        message = note
        clearDeletedConversationIfIdle()
    }
}

enum DialogueTextTranslation {
    /// A text-only request may run while the microphone and its recognition translator are busy.
    @MainActor
    static func translate(_ text: String, from: AppLanguage, to: AppLanguage, profile: TranslationProfile? = nil) async throws -> String {
        try Task.checkCancellation()
        if from == to { return text }
        let source = Locale.Language(identifier: from.rawValue)
        let target = Locale.Language(identifier: to.rawValue)
        if profile?.connection == nil {
            guard await LanguageAvailability().status(from: source, to: target) == .installed else {
                throw PipelineError.message("本机尚未备好 \(from.name) → \(to.name) 的语言资源。")
            }
        }
        try Task.checkCancellation()
        let session = try TextTranslationRoute(from: from, to: to, connection: profile?.connection, use: .dialogue,
                                               instructions: profile?.instructions ?? "",
                                               automaticFallback: profile?.automaticFallback ?? false)
        defer { session.cancel() }
        let result = try await session.translate(text).trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()
        guard !result.isEmpty else { throw PipelineError.message("没有返回译文。") }
        return result
    }
}
