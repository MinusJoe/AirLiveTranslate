import AVFAudio
import Combine
import Translation

@MainActor
final class DialogueCoordinator: ObservableObject {
    enum Phase { case idle, preparing, capturing, finishing, enrolling, externalPlayback, privatePlayback, editing }
    unowned let listener: TranslationViewModel
    let reply = ConversationReplyModel()
    @Published private(set) var language: AppLanguage
    @Published private(set) var automaticLanguage: Bool
    private let defaults: UserDefaults
    private var initialReplyLanguage: AppLanguage
    @Published private(set) var device: DialogueDevice = .phone
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var preparationResources: [ModelResource] = []
    @Published private(set) var entries: [DialogueEntry] = [] {
        didSet { cachedParagraphs = nil }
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
    @Published var configuration: TranslationSession.Configuration?
    private var models: GroupSpeechAnalyzer?
    private let audio = AudioController()
    private var gallery = VoiceGallery()
    private var owner: [[Float]] = []
    private var history = DialogueTranscript(existing: [])
    private(set) var minutes = MeetingMinutes()
    private var epoch = UUID()
    private var task: Task<Void, Never>?
    private var earWorker: Task<Void, Never>?
    private var earQueue: [(id: UUID, text: String, language: AppLanguage)] = []
    private var earRun = UUID()
    private var activeEarID: UUID?
    private var assignments: [UUID: (request: UUID, source: AppLanguage, task: Task<Void, Never>)] = [:]
    @Published private(set) var devicePreference: DialogueDevice?
    private var translationPool: TextTranslationPool?
    private var translationWorker: Task<Void, Never>?
    private var translationQueue = DialogueTranslationQueue()
    private var sessionConnection: MeetingConnection?
    var textConnection: MeetingConnection? {
        phase == .idle ? listener.modelPreferences.remote(for: .dialogue) : sessionConnection
    }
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
        let saved: AppLanguage? = defaults.string(forKey: "dialogue.replyLanguage")
            .flatMap(AppLanguage.init(rawValue:)).flatMap { $0 == .chinese ? nil : $0 }
        automaticLanguage = defaults.object(forKey: "dialogue.automaticLanguage") as? Bool ?? (saved == nil)
        let initial = saved ?? ConversationTurn.partnerLanguage(source: listener.source, target: listener.target)
        initialReplyLanguage = initial
        language = initial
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

    func selectLanguage(_ choice: AppLanguage?) {
        guard canConfigureDialogue, choice != .chinese else { return }
        automaticLanguage = choice == nil
        defaults.set(automaticLanguage, forKey: "dialogue.automaticLanguage")
        if let choice {
            initialReplyLanguage = choice
            language = choice
            defaults.set(choice.rawValue, forKey: "dialogue.replyLanguage")
        }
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

    func start(enrollment: Bool = false, additional: Bool = false) {
        guard phase == .idle, listener.reserveDialogueAudio() else { return }
        if !enrollment { cancelTranslations() }
        gallery = VoiceGallery()
        if automaticLanguage && !enrollment { language = initialReplyLanguage }
        launch(enrollment: enrollment, newConversation: !enrollment, additional: additional)
    }

    private func launch(enrollment: Bool = false, newConversation: Bool = false, additional: Bool = false, notice: String? = nil) {
        switchingDevice = false
        let token = UUID()
        epoch = token
        let analyzer = models ?? GroupSpeechAnalyzer()
        models = analyzer
        let restoring = !enrollment && !newConversation && translationPool != nil
        if !restoring { sessionConnection = enrollment ? nil : listener.modelPreferences.remote(for: .dialogue) }
        let remote = sessionConnection
        typingFallback = nil
        let required = ModelResource.dialogue(partner: language, enrollment: enrollment, localTranslation: remote == nil, automatic: automaticLanguage)
        preparationResources = restoring ? [] : required
        attempted.removeAll()
        phase = .preparing
        message = restoring ? "正在恢复收音…" : "正在检查本次所需模型"
        task = Task {
            do {
                if !restoring {
                    try await listener.modelLibrary.checkForStartup(required, allowUnavailablePairs: automaticLanguage)
                    try validate(token)
                }
                if !restoring && (!enrollment || additional) {
                    owner = try WearerVoiceprint.read()
                    enrolled = !owner.isEmpty
                }
                if !enrollment && !restoring {
                    for pair in (automaticLanguage || remote != nil ? [] : LiveLanguagePair.dialoguePairs(partner: language)) {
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
                    translationPool = try TextTranslationPool(connection: remote, use: .dialogue)
                }
                try await analyzer.prepare(enrollment: enrollment, wide: automaticLanguage || !AppLanguage.eastAsianModelLanguages.contains(language), library: listener.modelLibrary)
                try validate(token)
                guard await AudioController.requestPermission() else { throw PipelineError.message("请允许麦克风访问后重试。") }
                try validate(token)
                var changedDuringStart = false
                let changed: @MainActor () -> Void = { [weak self] in
                    guard let self, self.epoch == token else { return }
                    if self.phase == .preparing { changedDuringStart = true }
                    else if self.phase == .capturing { self.drain(switchingDevice: true) { [weak self] in self?.launch() } }
                    else if self.phase == .enrolling { self.fail("设备已变化，请重新开始采样。", token: token) }
                }
                let failed: @MainActor (String) -> Void = { [weak self] reason in self?.fail(reason, token: token) }
                let fifo: BufferedMicrophoneAudio
                if devicePreference == .phone {
                    device = .phone
                    try await audio.configurePhoneMicrophone()
                    fifo = try audio.start(side: .both, onLevel: { _ in }, onRouteFailure: failed)
                } else if devicePreference == .headphones && listener.captureSource == .headset {
                    device = .headphones
                    let side = listener.outputSide
                    _ = try await audio.configure(source: listener.captureSource, side: side, farField: !enrollment)
                    fifo = try audio.start(side: side, onLevel: { _ in }, onRouteFailure: failed)
                } else {
                    let source: CaptureSource = devicePreference == nil ? .automatic : listener.captureSource
                    fifo = try await audio.startListening(source: source, side: listener.outputSide, onDeviceChange: changed,
                                                          onLevel: { _ in }, onFailure: failed)
                    device = audio.snapshot.output.isHeadphones ? .headphones : .phone
                }
                try validate(token)
                if newConversation {
                    history = DialogueTranscript(existing: []); minutes = MeetingMinutes(); entries = []
                }
                phase = enrollment ? .enrolling : .capturing
                if enrollment { message = "声纹模型已就绪，请一个人自然说约五秒，然后停顿。" }
                else if let notice { message = notice }
                else if device == .headphones { message = "正在连续听译 · 对方译音送到耳机" }
                else if devicePreference == .headphones { message = "正在连续听译 · 等待耳机输出" }
                else { message = "正在连续听译 · 点喇叭可外放" }
                if changedDuringStart { changed(); try validate(token) }
                try await analyzer.consume(fifo, enrollment: enrollment, fast: automaticLanguage && listener.lowLatencyEnabled, receive: { [weak self] line in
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
                    earWorker?.cancel(); earWorker = nil; activeEarID = nil; earQueue.removeAll()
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
        let line = GroupUtterance(text: TranslationPreferences.load().corrected(input.text, source: input.source),
                                  source: input.source, embedding: input.embedding, mixed: input.mixed)
        let party: VoiceParty = line.mixed ? .unidentified : gallery.identify(line.embedding, owner: owner, language: line.source)
        guard let source = line.source, automaticLanguage || source == .chinese || source == language else {
            history.addSpoken(line, translation: "", party: party, direction: nil, partner: language)
            publishLine()
            message = automaticLanguage ? "这句语种未确定，已保留原文。" : "这句语言未确认或不在当前语言组合，已保留原文。"
            return
        }
        let direction = GroupDirection(source: source, partner: language, party: party, enrolled: !owner.isEmpty,
                                       mixed: line.mixed, device: device, automatic: automaticLanguage)
        let partner = direction.partnerLanguage
        if language != direction.nextReplyLanguage { language = direction.nextReplyLanguage }
        if source == direction.target {
            history.addSpoken(line, translation: line.text, party: party, direction: direction, partner: partner)
            publishLine()
            return
        }
        let id = history.addSpoken(line, translation: "", party: party, direction: direction, partner: partner, pending: true)
        let job = DialogueTranslationJob(id: id, original: line.text, pair: .init(source: source, target: direction.target),
                                         capture: token, automaticHeadphones: direction.automaticHeadphones,
                                         queuedAt: ProcessInfo.processInfo.systemUptime)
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
        translationWorker = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled, minutes.id == conversation { translationWorker = nil }
                if translationPool !== pool { pool.cancel() }
            }
            while !Task.isCancelled, minutes.id == conversation, let job = translationQueue.next() {
                do {
                    let text = try await pool.translate(job.original, from: job.pair.source, to: job.pair.target)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !Task.isCancelled, minutes.id == conversation else { return }
                    guard !text.isEmpty else { throw PipelineError.message("没有返回译文。") }
                    minutes.completeDialogueTranslation(job, text: text)
                    guard history.finishTranslation(job, text: text) else { pool.resetContext(); continue }
                    entries = history.entries
                    if phase == .capturing, pendingSpeakers[job.id] == nil,
                       job.canAutoPlay(during: epoch, device: device, now: ProcessInfo.processInfo.systemUptime),
                       AVSpeechSynthesisVoice(language: job.pair.target.speechLocale) != nil {
                        enqueueEarpiece(text, id: job.id, language: job.pair.target, token: epoch)
                    }
                } catch {
                    guard !Task.isCancelled, minutes.id == conversation else { return }
                    let missing = (error as? MissingTranslationPack).flatMap { $0.supported ? $0.pair : nil }
                    if history.finishTranslation(job, missingPack: missing, notice: missing == nil ? error.localizedDescription : nil) {
                        entries = history.entries
                    }
                }
            }
        }
    }

    private func cancelTranslations() {
        for edit in assignments.values { edit.task.cancel() }
        assignments.removeAll()
        pendingSpeakers.removeAll()
        translationWorker?.cancel()
        translationWorker = nil
        translationQueue.removeAll()
        translationPool?.cancel()
        translationPool = nil
        if history.entries.contains(where: \.translationPending) {
            history.cancelPendingTranslations()
            entries = history.entries
        }
    }

    private func enqueueEarpiece(_ text: String, id: UUID, language: AppLanguage, token: UUID) {
        guard device == .headphones, phase == .capturing else { return }
        if earQueue.count >= 8 { earQueue.removeFirst(); message = "耳机播报积压，较早的译文可看字幕。" }
        earQueue.append((id, text, language))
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
                    activeEarID = item.id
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
                if epoch == token && earRun == run { activeEarID = nil; earWorker = nil }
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

    private func withdrawAudio(for id: UUID) {
        earQueue.removeAll { $0.id == id }
        if activeEarID == id {
            earRun = UUID()
            earWorker?.cancel(); earWorker = nil; activeEarID = nil
            audio.stopSpeech()
            drainEarQueue(token: epoch)
        }
    }

    func end() {
        if phase == .capturing { drain(then: nil) }
        else { reset("已停止。") }
    }

    private func drain(switchingDevice: Bool = false, then next: (() -> Void)?) {
        self.switchingDevice = switchingDevice
        afterDrain = next
        phase = .finishing
        message = switchingDevice ? "正在切换音频设备…" : "正在处理最后一段发言…"
        earRun = UUID(); activeEarID = nil
        earWorker?.cancel(); earWorker = nil; earQueue.removeAll()
        audio.finishTurnCapture(keepingSessionActive: switchingDevice)
    }

    private func quietForAction(_ action: @escaping () -> Void) {
        guard canAct, listener.reserveDialogueAudio() else { return }
        resumeAfterAction = phase == .capturing
        if !resumeAfterAction { sessionConnection = listener.modelPreferences.remote(for: .dialogue) }
        if resumeAfterAction { drain(then: action) } else { action() }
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
            enqueueEarpiece(text, id: id, language: language, token: token)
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
        guard let last = entries.last, last.speaker == .partner, last.kind == .heard,
              !last.overlapping, !last.isProvisional, last.supersededBy == nil, !last.translationPending,
              pendingSpeakers[last.id] == nil, last.sourceLanguage != nil, last.sourceLanguage != .chinese else { return nil }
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
                    let text = try await DialogueTextTranslation.translate(value, from: .chinese, to: destination,
                                                                          connection: approved)
                    try self.validate(token)
                    self.history.addReply(original: value, translated: text, kind: .reply(destination), language: destination)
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

    func ask(_ question: DialogueQuestion) {
        if case .confirm = question, amountQuestion != question { return }
        let selectedLanguage = language
        quietForAction { [weak self] in
            guard let self else { return }
            // The last buffered words may identify a new guest language while capture drains.
            // A quoted amount belongs to the entry on which the user tapped.
            let destination: AppLanguage
            if case .confirm = question { destination = selectedLanguage }
            else { destination = self.language }
            if let canned = question.phrase(in: destination) {
                self.publicSpeech(original: question.label, text: canned, language: destination, question: question)
                return
            }
            let token = self.epoch
            self.phase = .preparing
            self.preparationResources = []
            self.message = "正在翻译追问…"
            self.task = Task {
                do {
                    let text = try await DialogueTextTranslation.translate(question.prompt, from: .chinese, to: destination,
                                                                          connection: self.sessionConnection)
                    try self.validate(token)
                    self.publicSpeech(original: question.label, text: text, language: destination, question: question)
                } catch {
                    guard self.epoch == token, !Task.isCancelled else { return }
                    self.completeAction(notice: "追问翻译失败。\(error.localizedDescription)")
                }
            }
        }
    }

    private func publicSpeech(original: String, text: String, language: AppLanguage, question: DialogueQuestion?, entryID: UUID? = nil) {
        var playbackID = entryID
        let input = question == .writeNumber ? DialogueEditor(purpose: .partnerInput, language: language, partnerPrompt: text) : nil
        if question != nil {
            history.addReply(original: original, translated: text, kind: .prompt, language: language)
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

    func submitEditor(_ id: UUID, text: String) {
        guard phase == .editing, !isEditingPlayback, let draft = editor, draft.id == id, draft.accepts(text) else { return }
        switch draft.purpose {
        case .partnerInput:
            guard history.addPartnerInput(text, editor: draft) else { return }
            publishLine()
            completeAction()
        case .correction(let oldID):
            isEditingPlayback = true
            let token = epoch
            reply.speakCorrection(text, language: draft.language, rate: Float(listener.speakingRate), connection: textConnection, onStopped: { [weak self] in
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

    func assignSpeaker(_ entryID: UUID, to party: VoiceParty, source: AppLanguage) {
        guard canAct, VoiceParty.assignable.contains(party),
              let row = history.entries.first(where: { $0.id == entryID }), row.canAssignSpeaker,
              let partner = row.partnerLanguage,
              row.sourceLanguage.map({ $0 == source }) ?? (source == .chinese || source == partner) else { return }
        if pendingSpeakers[entryID] == party && assignments[entryID]?.source == source { return }
        if row.party == party && row.sourceLanguage == source && !row.overlapping && pendingSpeakers[entryID] == nil { return }
        assignments[entryID]?.task.cancel()
        withdrawAudio(for: entryID)
        let request = UUID()
        let capture = epoch
        let wasCapturing = phase == .capturing
        let remote = textConnection
        pendingSpeakers[entryID] = party
        let job = Task {
            defer {
                if assignments[entryID]?.request == request {
                    assignments[entryID] = nil
                    pendingSpeakers[entryID] = nil
                }
            }
            do {
                let target: AppLanguage = party == .wearer ? partner : .chinese
                let text = try await DialogueTextTranslation.translate(row.original, from: source, to: target, connection: remote)
                try Task.checkCancellation()
                guard assignments[entryID]?.request == request,
                      let revised = history.reassign(entryID, to: party, source: source, translation: text) else { return }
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
        assignments[entryID] = (request, source, job)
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

    private func publishLine() {
        if let last = history.entries.last { minutes.recordDialogue(last) }
        entries = history.entries
    }
    private func fail(_ reason: String, token: UUID) { if epoch == token { reset(reason) } }
    private func reset(_ note: String, finishTranslations: Bool = false) {
        switchingDevice = false
        epoch = UUID()
        afterDrain = nil
        task?.cancel(); task = nil
        earRun = UUID(); activeEarID = nil
        earWorker?.cancel(); earWorker = nil; earQueue.removeAll()
        reply.cancel()
        audio.stop()
        if finishTranslations {
            // Release the mic immediately. The worker retains its original pool
            // and can only fill this conversation's text until a new one starts.
            if translationWorker == nil { translationPool?.cancel() }
            translationPool = nil
        } else { cancelTranslations() }
        sessionConnection = nil
        preparePair = nil; configuration = nil; editor = nil
        prepareWaiter?.resume(throwing: CancellationError())
        prepareWaiter = nil
        gallery = VoiceGallery(); owner = []
        resumeAfterAction = false; isEditingPlayback = false; typingFallback = nil
        models = nil
        phase = .idle
        listener.releaseDialogueAudio()
        message = note
    }
}

enum DialogueTextTranslation {
    /// A text-only request may run while the microphone and its recognition translator are busy.
    @MainActor
    static func translate(_ text: String, from: AppLanguage, to: AppLanguage, connection: MeetingConnection? = nil) async throws -> String {
        try Task.checkCancellation()
        if from == to { return text }
        let source = Locale.Language(identifier: from.rawValue)
        let target = Locale.Language(identifier: to.rawValue)
        if connection == nil {
            guard await LanguageAvailability().status(from: source, to: target) == .installed else {
                throw PipelineError.message("本机尚未备好 \(from.name) → \(to.name) 的语言资源。")
            }
        }
        try Task.checkCancellation()
        let session = try TextTranslationRoute(from: from, to: to, connection: connection, use: .dialogue)
        defer { session.cancel() }
        let result = try await session.translate(text).trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()
        guard !result.isEmpty else { throw PipelineError.message("没有返回译文。") }
        return result
    }
}
