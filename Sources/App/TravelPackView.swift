import SwiftUI
import AVFAudio
import Translation

/// One install at a time, using the same stores as the live and dialogue
/// screens. The common translationTask presents Apple's download prompt.
@MainActor
final class TravelPreparation: ObservableObject {
    @Published private(set) var resources: [ModelResource] = []
    @Published private(set) var variant: SpeechVariant?
    @Published private(set) var busy = false
    @Published private(set) var checking = false
    @Published private(set) var step = ""
    @Published private(set) var note = ""
    @Published private(set) var phrases: [TravelPhrase] = []
    private var work: Task<Void, Never>?
    private weak var pendingLibrary: ModelLibrary?
    private var requestedPair: UUID?
    private var token = UUID()
    private var current: AppLanguage?
    private var home: AppLanguage = .chinese
    private var currentPlace: String?
    private var needsDialogue = false
    private var selectedPreset: WhisperPreset = .base
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func matches(place: TravelDestination, language: AppLanguage, dialogue: Bool, preset: WhisperPreset, home: AppLanguage) -> Bool {
        !checking && self.home == home && current == language && currentPlace == place.id && dialogue == needsDialogue &&
            selectedPreset == preset && !resources.isEmpty
    }

    static func requirements(language: AppLanguage, variant: SpeechVariant?, preset: WhisperPreset,
                             dialogue: Bool, home: AppLanguage = .chinese) -> [ModelResource] {
        var kinds: [ModelResource] = LiveLanguagePair.dialoguePairs(partner: language, home: home).map {
            .translation($0.source, $0.target)
        }
        if let variant, variant.language == language { kinds.append(.speech(variant)) }
        else { kinds.append(.whisper(preset)) }
        if dialogue {
            for next in ModelResource.dialogue(partner: language, enrollment: false, localTranslation: true, home: home)
                where !kinds.contains(next) { kinds.append(next) }
        }
        return kinds
    }

    private func phraseKey(_ language: AppLanguage) -> String { "travel.phrases.1." + language.rawValue }

    func check(place: TravelDestination, language: AppLanguage, dialogue: Bool, model: TranslationViewModel) async {
        guard !busy else { return }
        token = UUID()
        let id = token
        checking = true
        current = language
        home = model.homeLanguage
        currentPlace = place.id
        needsDialogue = dialogue
        selectedPreset = model.speechPreset
        resources = []
        variant = nil
        note = ""
        phrases = TravelPhrase.bundled(for: language)
        if phrases.isEmpty, let data = defaults.data(forKey: phraseKey(language)),
           let saved = try? JSONDecoder().decode([TravelPhrase].self, from: data),
           saved.map(\.chinese) == TravelPhrase.sources { phrases = saved }
        defer { if token == id { checking = false } }
        let variants = await SpeechRecognizer.availableVariants(for: language)
        guard !Task.isCancelled, token == id else { return }
        variant = place.variant(for: language, available: variants)
        resources = Self.requirements(language: language, variant: variant, preset: selectedPreset, dialogue: dialogue, home: home)
        await model.modelLibrary.refresh(resources)
    }

    func stop() {
        token = UUID()
        work?.cancel()
        work = nil
        if let requestedPair { pendingLibrary?.cancelPendingPair(requestedPair) }
        requestedPair = nil
        pendingLibrary = nil
        if busy { note = "已停止后续准备。系统已经接收的安装可能继续。" }
        busy = false
        checking = false
        step = ""
    }

    func prepare(model: TranslationViewModel, rates: ConversionStore, currency: String, cacheRates: Bool) {
        guard !busy, !checking, !resources.isEmpty, model.canConfigure,
              let language = current, home == model.homeLanguage, selectedPreset == model.speechPreset else { return }
        let id = UUID()
        token = id
        busy = true
        note = ""
        let list = resources
        let library = model.modelLibrary
        work = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.token == id { self.busy = false; self.step = ""; self.work = nil }
            }
            var failures: [String] = []
            do {
                for (index, kind) in list.enumerated() {
                    try Task.checkCancellation()
                    guard self.token == id, model.canConfigure else { throw CancellationError() }
                    self.step = "准备 \(index+1)/\(list.count) · " + kind.title
                    await library.refresh([kind])
                    try Task.checkCancellation()
                    guard self.token == id, model.canConfigure else { throw CancellationError() }
                    if library.states[kind] == .installed { continue }
                    if case .unavailable = library.states[kind] {
                        failures.append(kind.title)
                        continue
                    }
                    do {
                        switch kind {
                        case .translation:
                            guard !library.waitingForOtherPair(kind) else {
                                throw PipelineError.message("另一语向正在准备")
                            }
                            let existing = library.manualRequestID
                            library.request(kind)
                            self.pendingLibrary = library
                            self.requestedPair = existing == nil ? library.manualRequestID : nil
                            defer {
                                if self.token == id { self.pendingLibrary = nil; self.requestedPair = nil }
                            }
                            let deadline = ContinuousClock.now.advanced(by: .seconds(180))
                            while case .preparing = library.states[kind] {
                                try Task.checkCancellation()
                                guard ContinuousClock.now < deadline else {
                                    throw PipelineError.message("安装仍未结束，请稍后复查。")
                                }
                                try await Task.sleep(for: .milliseconds(350))
                            }
                            try Task.checkCancellation()
                            guard library.states[kind] == .installed else {
                                throw PipelineError.message("翻译包尚未就绪")
                            }
                        case .whisper(let preset): _ = try await library.loadWorldSpeech(preset)
                        case .multilingual: _ = try await library.loadMultilingual()
                        case .speakers: _ = try await library.loadSpeakers()
                        case .silero: _ = try await library.loadVoiceDetector()
                        case .speech(let variant): try await library.installSpeech(variant)
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { failures.append(kind.title) }
                }
                try Task.checkCancellation()
                guard self.token == id, model.canConfigure else { throw CancellationError() }
                if self.phrases.isEmpty && library.states[.translation(.chinese, language)] == .installed {
                    self.step = "在本机准备随身短语"
                    do {
                        let pool = try TextTranslationPool(connection: nil, use: .live, contextual: false,
                                                           usePersonalMemory: false)
                        defer { pool.cancel() }
                        var prepared: [TravelPhrase] = []
                        for phrase in TravelPhrase.sources {
                            try Task.checkCancellation()
                            let translated = try await pool.translate(phrase, from: .chinese, to: language)
                            guard !translated.isEmpty else { throw PipelineError.message("短语翻译为空") }
                            prepared.append(TravelPhrase(chinese: phrase, foreign: translated))
                        }
                        try Task.checkCancellation()
                        guard self.token == id else { throw CancellationError() }
                        self.defaults.set(try JSONEncoder().encode(prepared), forKey: self.phraseKey(language))
                        self.phrases = prepared
                    } catch is CancellationError { throw CancellationError() }
                    catch { failures.append("随身短语") }
                }
                try Task.checkCancellation()
                if cacheRates && !rates.hasRate(for: currency) {
                    self.step = "更新公开参考汇率"
                    await rates.refresh()
                    if !rates.hasRate(for: currency) { failures.append("参考汇率") }
                }
                guard self.token == id, !Task.isCancelled else { return }
                self.note = failures.isEmpty ? "准备完成。出发前建议用飞行模式试译一句。" :
                    "以下项目尚未完成：" + failures.joined(separator: "、")
            } catch {
                if self.token == id { self.note = "准备中断，已安装的内容会保留。" }
            }
        }
    }
}

@MainActor
struct TravelPackView: View {
    @ObservedObject var workspace: TranslationWorkspace
    @ObservedObject private var listener: TranslationViewModel
    @ObservedObject private var library: ModelLibrary
    @ObservedObject private var services: MeetingModelPreferences
    @ObservedObject private var rates = ConversionStore.shared
    @StateObject private var prep = TravelPreparation()
    @AppStorage("travel.destination") private var destination = "JP"
    @AppStorage("travel.language") private var languageCode = ""
    @AppStorage("travel.currency") private var currencyOverride = ""
    @AppStorage("travel.includeDialogue") private var withDialogue = true
    @State private var cacheRates = true
    @State private var notice = ""
    @State private var confirm = false
    @Environment(\.scenePhase) private var scene
    @State private var revision = 0

    init(workspace: TranslationWorkspace) {
        self.workspace = workspace
        listener = workspace.listener
        library = workspace.listener.modelLibrary
        services = workspace.listener.modelPreferences
    }

    private var place: TravelDestination {
        TravelDestination.places.first { $0.id == destination } ?? TravelDestination.places[0]
    }
    private var language: AppLanguage {
        if let selected = AppLanguage(rawValue: languageCode), selected != listener.homeLanguage { return selected }
        return place.language == listener.homeLanguage ? (listener.homeLanguage == .english ? .chinese : .english) : place.language
    }
    private var currency: String { ReferenceCurrency.codes.contains(currencyOverride) ? currencyOverride : place.currency }
    private var ready: Int { prep.resources.filter { library.states[$0] == .installed }.count }
    private var requestID: String {
        [place.id, language.rawValue, listener.homeLanguage.rawValue, String(withDialogue), listener.speechPreset.rawValue, String(revision)].joined(separator: "|")
    }
    private var canPrepare: Bool {
        !prep.busy && listener.canConfigure && !workspace.working &&
            prep.matches(place: place, language: language, dialogue: withDialogue, preset: listener.speechPreset, home: listener.homeLanguage)
    }
    private var canApply: Bool { canPrepare && ready == prep.resources.count }

    private var missingVoices: [AppLanguage] {
        [language, listener.homeLanguage].filter { AVSpeechSynthesisVoice(language: $0.speechLocale) == nil }
    }

    var body: some View {
        List {
            Section {
                Picker("目的地", selection: Binding(get: { place.id }, set: { value in
                    destination = value
                    languageCode = ""
                    currencyOverride = ""
                    notice = ""
                })) {
                    ForEach(TravelDestination.places) { value in Text(value.title).tag(value.id) }
                }
                NavigationLink {
                    LanguageChooser(title: "当地语种", languages: AppLanguage.allCases.filter { $0 != listener.homeLanguage },
                                    selected: language) { choice in languageCode = choice?.rawValue ?? "" }
                } label: { LabeledContent("当地语种", value: language.localizedName) }
                Picker("当地货币", selection: Binding(get: { currency }, set: { currencyOverride = $0 })) {
                    ForEach(ReferenceCurrency.choices, id: \.self) { Text(ReferenceCurrency.label($0)).tag($0) }
                }
                Toggle("准备面对面对话", isOn: $withDialogue)
                Toggle("同时缓存参考汇率", isOn: $cacheRates)
            } header: { Text("出行设置") }.disabled(prep.busy).surfaceRow()
            Section {
                if prep.resources.isEmpty { ProgressView("检查语种资源") }
                ForEach(prep.resources, id: \.self) { resource in
                    ModelAssetRow(library: library, kind: resource, name: resource.title)
                        .disabled(prep.busy || !listener.canConfigure)
                }
                if prep.busy {
                    ProgressView(prep.step)
                    Button("停止后续准备") { prep.stop() }
                } else {
                    Button("一键准备旅行包") { confirm = true }
                        .disabled(!canPrepare)
                }
                if !prep.note.isEmpty { Text(prep.note).font(.footnote).foregroundStyle(.secondary) }
                if missingVoices.isEmpty {
                    Label("双语朗读声音可用", systemImage: AirLiveSymbol.speaker.rawValue).font(.footnote)
                } else {
                    Label("未找到\(missingVoices.map(\.localizedName).joined(separator: "、"))朗读声音。文字翻译仍可用，请在系统设置中安装语音。",
                          systemImage: "speaker.slash").font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("离线资源 · \(ready)/\(prep.resources.count)")
            } footer: {
                Text("双向翻译包由 iOS 管理。\(prep.variant == nil ? "该语种将用多语种识别。" : "")下载前请连接无线网络。")
            }.surfaceRow()
            Section {
                Button("应用语种并启用离线模式") { apply() }.disabled(!canApply)
                if services.travelLocalOnly {
                    Button("关闭旅行离线模式") {
                        do { try services.setTravelLocalOnly(false); notice = "已恢复原有模型分配。" }
                        catch { notice = error.localizedDescription }
                    }.disabled(!listener.canConfigure || workspace.working || prep.busy)
                }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text(services.travelLocalOnly ? "仅限本机 · 已启用" : "旅行离线模式")
            } footer: {
                Text("听译和文字翻译将译成\(listener.homeLanguage.localizedName)。关闭离线模式后恢复模型分配。")
            }.surfaceRow()
            Section {
                NavigationLink("行程卡 · 机票与住宿") { TravelCardView(destination: place.title, code: place.id) }
                NavigationLink {
                    TravelPhraseList(workspace: workspace, phrases: prep.phrases, language: language)
                } label: { LabeledContent("随身短语", value: "\(prep.phrases.count) 句") }
                NavigationLink { ConversionSettingsView() } label: {
                    LabeledContent("汇率与单位", value: rates.hasRate(for: currency) ? "\(currency) → \(rates.targetCode)" : "待准备")
                }
                NavigationLink("检查耳机与远场收音") { ListeningDeviceStatus(model: listener) }
            } footer: {
                Text(rates.offlineStatus)
                if !rates.notice.isEmpty { Text(rates.notice) }
            }.disabled(prep.busy).surfaceRow()
        }
        .audioList().navigationTitle("离线旅行包").navigationBarTitleDisplayMode(.inline)
        .task(id: requestID) {
            await prep.check(place: place, language: language, dialogue: withDialogue, model: listener)
        }
        .onChange(of: listener.canConfigure) { _, free in if !free && prep.busy { prep.stop() } }
        .onChange(of: scene) { _, phase in if phase == .active && !prep.busy { revision += 1 } }
        .onDisappear { if prep.busy { prep.stop() } }
        .actionPrompt("准备旅行包？", isPresented: $confirm,
                      message: cacheRates ? "将下载模型、语言包和欧洲央行汇率表。行程与金额不会上传。" : "模型和语言包较大，建议使用无线局域网。",
                      action: "准备", icon: .download) {
            guard canPrepare else { return }
            prep.prepare(model: listener, rates: rates, currency: currency, cacheRates: cacheRates)
        }
    }

    private func apply() {
        guard canApply else { return }
        do {
            try services.setTravelLocalOnly(true)
            listener.dialogue.stopOnlineWorkForTravel()
            workspace.resetContext()
            listener.liveInput = .microphone
            if let variant = prep.variant {
                listener.selectDirection(.fixed(.init(source: language, target: listener.homeLanguage)))
                listener.sourceVariant = variant
            } else { listener.selectDirection(.automatic(listener.homeLanguage, home: listener.homeLanguage)) }
            if withDialogue { listener.dialogue.selectLanguage(language) }
            workspace.source = language
            workspace.target = listener.homeLanguage
            notice = "已启用旅行离线模式。使用本机资源，不会自动打开麦克风。"
        } catch { notice = error.localizedDescription }
    }
}

private struct TravelPhraseList: View {
    @ObservedObject var workspace: TranslationWorkspace
    let phrases: [TravelPhrase]
    let language: AppLanguage
    var body: some View {
        List {
            if phrases.isEmpty { Text("此语种的短语需要中文到当地语种的翻译包。").surfaceRow() }
            ForEach(phrases) { phrase in
                VStack(alignment: .leading, spacing: 6) {
                    if phrase.chinese != phrase.foreign {
                        Text(phrase.chinese).font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(phrase.foreign).captionLine().textSelection(.enabled)
                    PronunciationButton(workspace: workspace, text: phrase.foreign, language: language,
                                        label: "朗读", showTitle: true)
                }.padding(.vertical, 4).surfaceRow()
            }
            if !workspace.notice.isEmpty { Text(workspace.notice).font(.footnote) }
        }.audioList().navigationTitle("随身短语").navigationBarTitleDisplayMode(.inline)
            .onDisappear { workspace.stopVoice() }
    }
}
