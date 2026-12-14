import AVFAudio
import SwiftUI

struct ModelCenterDestination: View {
    let showServices: Bool
    @EnvironmentObject private var live: TranslationViewModel
    init(showServices: Bool = false) { self.showServices = showServices }
    var body: some View { ModelCenterView(live: live, group: live.dialogue, library: live.modelLibrary, showServices: showServices) }
}

struct ModelCenterView: View {
    @EnvironmentObject private var saveFeedback: SaveFeedback
    @ObservedObject var live: TranslationViewModel
    @ObservedObject var group: DialogueCoordinator
    @ObservedObject var library: ModelLibrary
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @AppStorage("desk.preferLocal") private var deskLocalOnly = false
    @Environment(\.scenePhase) private var scene
    @State private var minutes: MeetingMinutes?
    @State private var summary: MeetingSummaryResult?
    @State private var servicesTab = false
    @State private var search = ""
    @State private var target: AppLanguage
    @State private var supported: [AppLanguage] = []
    @State private var variants: [SpeechVariant] = []
    @State private var revision = 0
    @State private var pendingChoice: ModelChoice?
    @State private var confirmModel = false
    @State private var confirmedDestination: MeetingConnection?
    @State private var confirmReset = false
    @State private var showAssignments = false
    @State private var browse: SavedModelService?
    @State private var searchedChoice: ModelChoice?
    @State private var modelError = ""

    init(live: TranslationViewModel, group: DialogueCoordinator, library: ModelLibrary, showServices: Bool = false) {
        self.live = live
        self.group = group
        self.library = library
        _target = State(initialValue: live.target)
        _servicesTab = State(initialValue: showServices)
    }

    var body: some View {
        VStack(spacing: 0) {
            GlassChoiceBar("模型中心", selection: $servicesTab, choices: [
                GlassChoice(id: false, title: "本机资源", symbol: .languages),
                GlassChoice(id: true, title: "模型服务", symbol: .models)
            ]).padding(.horizontal, AudioTheme.pageInset).padding(.vertical, 5)
            Group {
                if servicesTab {
                    List { serviceSections }
                } else {
                    let query = LanguageSearch(search)
                    List {
                        if query.isEmpty { localSections }
                        else {
                            if revision == 0 { ProgressView("检查可用语种") }
                            ResourceMatches(library: library, search: search, revision: revision,
                                            target: target, sources: supported, variants: variants, includeAutomatic: true)
                        }
                    }.languageSearchField($search, prompt: Text("搜索语种、地区或 Whisper 模型"))
                }
            }
            .audioListStyle()
            .refreshable { await refresh() }
        }
        .audioPage().navigationTitle("模型中心").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .audioSheet(item: $minutes) { snapshot in
            MeetingMinutesView(minutes: snapshot, listening: live.isRunning || live.isBusy || live.dialogueOwnsAudio,
                               savedSummary: $summary, linksToModelCenter: false)
        }
        .audioSheet(item: $browse, onDismiss: finishSearch) { provider in
            TranslationModelSearch(provider: provider) { value in
                guard catalog.services.first(where: { $0.id == provider.id })?.config == provider.config else {
                    modelError = "提供商已变更，请重新选择。"
                    return
                }
                searchedChoice = ModelChoice(serviceID: provider.id, model: value)
            }
        }
        .actionPrompt("切换默认模型？", isPresented: $confirmModel,
                      message: defaultChoiceMessage, action: "切换", icon: .replace) {
            guard mayChange else { return }
            guard pendingChoice.flatMap({ catalog.resolve($0) }) == confirmedDestination else {
                modelError = "服务已变更，请重新选择。"
                return
            }
            update {
                try preferences.changeDefault(pendingChoice)
                saveFeedback.show("默认模型已更新")
            }
        }
        .actionPrompt("重置单独设置？", isPresented: $confirmReset, message: resetMessage,
                      action: "重置", icon: .reset, destructive: true) {
            guard mayChange else { return }
            update {
                try preferences.selectForAll(selectedDefault)
                saveFeedback.show("已恢复跟随默认")
            }
        }
        .task(id: scene) { if scene == .active { await refresh() } }
        .onChange(of: servicesTab) { _, services in if services { search = "" } }
    }

    private var defaultChoiceMessage: String {
        guard let service = confirmedDestination else { return "默认改用本机翻译并停用默认 AI，保留单独设置。" }
        return "\(service.model) · \(service.baseURL)\n单独设置不变。"
    }

    private var resetMessage: String {
        guard let choice = selectedDefault, let service = catalog.resolve(choice) else {
            return "翻译切回本机，AI 功能停用。"
        }
        return "所有用途改用 \(service.model) · \(service.baseURL)\n仅限本机开关仍有效。"
    }

    private func refresh() async {
        preferences.retryKeyRemoval()
        async let available = ModelLibrary.translationLanguages()
        async let recognition = SpeechRecognizer.deviceVariants()
        let result = await (available, recognition)
        guard !Task.isCancelled else { return }
        supported = result.0
        variants = result.1
        if !supported.contains(target), let fallback = supported.first { target = fallback }
        revision += 1
    }

    private var featuredPairs: [LiveLanguagePair] {
        var pairs = live.direction.suggestedPacks
        if !group.automaticLanguage {
            for pair in LiveLanguagePair.dialoguePairs(partner: group.language, home: live.homeLanguage)
                where !pairs.contains(pair) { pairs.append(pair) }
        }
        return pairs
    }

    @ViewBuilder private var localSections: some View {
        let pairs = featuredPairs
        if !pairs.isEmpty {
            Section {
                ForEach(pairs, id: \.self) { pair in
                    ModelAssetRow(library: library, kind: .translation(pair.source, pair.target),
                                  name: pair.label, revision: revision)
                }
            } header: { AudioSectionTitle("双向语言包") }.surfaceRow()
        }
        Section {
            NavigationLink {
                LanguageChooser(title: "译文语言", languages: supported, selected: target) { if let value = $0 { target = value } }
            } label: { LabeledContent("译成", value: target.localizedName) }
            ForEach(suggestedSources) { source in
                ModelAssetRow(library: library, kind: .translation(source, target), name: source.localizedName, revision: revision)
            }
            if supported.isEmpty {
                if revision == 0 { ProgressView().accessibilityLabel("检查可用语言") }
                else { Text("设备未提供离线翻译语种").foregroundStyle(AudioTheme.secondary) }
            }
            NavigationLink("全部语言") {
                LocalResourceList(library: library, target: target, sources: supported)
            }
        } header: { AudioSectionTitle("离线翻译") }.surfaceRow()

        Section {
            ForEach(WhisperPreset.allCases) { preset in
                ModelAssetRow(library: library, kind: .whisper(preset), name: preset.label,
                              purpose: preset.recognitionHint, revision: revision)
            }
            ModelAssetRow(library: library, kind: .multilingual, name: "SenseVoice Small",
                          purpose: "面对面对话，识别指定的中、英、日、韩语。", revision: revision)
            ModelAssetRow(library: library, kind: .speakers, name: "说话人识别",
                          purpose: "区分多人发言，也用于登记和匹配声纹。", revision: revision)
            NavigationLink {
                LocalResourceList(library: library, variants: variants)
            } label: {
                ModelAssetLabel(name: "按语种识别", purpose: "固定语种听译，按地区选择 Apple 语音包。")
            }
        } header: { AudioSectionTitle("本机识别") }.surfaceRow()
        Section { NavigationLink("系统朗读声音") { SystemModelStatus() } }.surfaceRow()
    }

    private var suggestedSources: [AppLanguage] {
        var result: [AppLanguage] = []
        let featured = Set(featuredPairs)
        for language in [live.source, group.language] + AppLanguage.common where language != target && supported.contains(language) {
            guard !featured.contains(.init(source: language, target: target)) else { continue }
            if !result.contains(language) { result.append(language) }
            if result.count == 5 { break }
        }
        return result
    }

    private var catalog: ModelCatalog { preferences.catalog }
    private var selectedDefault: ModelChoice? { catalog.sharedDefaults.choice }
    private var defaultProvider: SavedModelService? {
        catalog.services.first { $0.id == selectedDefault?.serviceID }
    }
    private var mayChange: Bool { live.canChangeSharedModel && !preferences.travelLocalOnly }
    private var currentSimultaneous: String {
        if preferences.travelLocalOnly { return "本机 · 旅行离线" }
        if live.translationMode == .local { return "本机极速" }
        guard let connection = preferences.translationConnection(.simultaneous) else { return "Apple 本机翻译" }
        return live.translationMode == .hybrid ? "混合 · " + connection.model : connection.model
    }

    @ViewBuilder private var serviceSections: some View {
        if catalog.services.isEmpty {
            Section {
                NavigationLink { ModelServiceEditor(service: nil) } label: {
                    Label("添加提供商", systemImage: AirLiveSymbol.addService.rawValue)
                }
            } footer: {
                Text("选择 DeepSeek 或 Kimi，填入 Key 即可。")
            }.surfaceRow()
        } else {
            defaultSection
            providerSection
            assignments
        }

        Section {
            if !catalog.services.isEmpty {
                Toggle(isOn: Binding(get: { preferences.automaticFallback }, set: { enable in
                    update { try preferences.setAutomaticFallback(enable) }
                })) {
                    Label("超时切回本机", systemImage: AirLiveSymbol.fallback.rawValue)
                }.disabled(!mayChange)
            }
            Toggle(isOn: Binding(get: { preferences.travelLocalOnly }, set: { enable in
                guard live.canChangeSharedModel else { return }
                update { try preferences.setTravelLocalOnly(enable) }
            })) {
                Label("旅行离线模式", systemImage: "airplane")
            }.disabled(!live.canChangeSharedModel)
            if !catalog.retiredKeys.isEmpty { Button("重试清理旧凭据") { preferences.retryKeyRemoval() } }
        } header: { AudioSectionTitle("连接") } footer: {
            if preferences.travelLocalOnly { Text("关闭后恢复原模型。") }
            else if !live.canChangeSharedModel { Text("暂停听译后可切换默认模型。") }
            else if preferences.automaticFallback && !catalog.services.isEmpty { Text("需先下载对应语言包。") }
        }.surfaceRow()

        if !modelError.isEmpty { Text(modelError).font(.footnote).foregroundStyle(.red).surfaceRow() }
        if !live.readableMinutes.lines.isEmpty || !group.minutes.lines.isEmpty {
            Section {
                if !live.readableMinutes.lines.isEmpty { Button("实时听译纪要") { minutes = live.minutesForReview } }
                if !group.minutes.lines.isEmpty { Button("面对面对话纪要") { minutes = group.minutesForReview } }
            } header: { AudioSectionTitle("当前记录") }.surfaceRow()
        }
    }

    private var defaultSection: some View {
        Section {
            VStack(alignment: .leading, spacing: AudioTheme.sectionGap) {
                HStack(spacing: AudioTheme.itemGap) {
                    VStack(alignment: .leading, spacing: 4) {
                        AudioSectionTitle("默认模型")
                        Text(verbatim: selectedDefault?.model ?? defaultProvider?.config.model ?? "本机翻译")
                            .font(AudioTheme.headline).lineLimit(2).truncationMode(.middle)
                        Text(verbatim: defaultProvider?.title ?? "未设置默认服务")
                            .font(.footnote).foregroundStyle(AudioTheme.secondary)
                    }
                    Spacer(minLength: 2)
                    defaultMenu
                }
                Divider()
                Menu {
                    Picker("同传翻译", selection: Binding(get: { live.translationMode }, set: live.selectTranslationMode)) {
                        ForEach(LiveTranslationMode.allCases) { mode in Text(mode.label).tag(mode) }
                    }.disabled(!live.canConfigure || preferences.translationConnection(.simultaneous) == nil)
                    Section("同传模型") {
                        Button("沿用实时听译") { setSimultaneous(.inherited) }
                        Button("固定使用本机") { setSimultaneous(.local) }
                        ForEach(catalog.services) { provider in
                            Button(provider.title + " · " + provider.config.model) {
                                setSimultaneous(.provider(ModelChoice(serviceID: provider.id, model: nil)))
                            }
                        }
                        Button("选择其他模型或风格…") { showAssignments = true }
                    }
                } label: {
                    LabeledContent("当前同传") {
                        HStack {
                            Text(verbatim: currentSimultaneous).lineLimit(2).truncationMode(.middle)
                            Image(airLive: .speakerChoice).font(.caption)
                        }.foregroundStyle(AudioTheme.accent)
                    }.font(.subheadline).frame(minHeight: AudioTheme.touchTarget).contentShape(Rectangle())
                }.disabled(!mayChange)
                if live.interpretationMode == .simultaneous, live.isRunning, let notice = live.providerNotice {
                    Text(notice).font(.footnote).foregroundStyle(AudioTheme.secondary)
                } else if !preferences.travelLocalOnly, live.translationMode == .local,
                          let saved = preferences.translationConnection(.simultaneous) {
                    Text("已选 \(saved.model)，点「当前同传」可切换到模型流式。")
                        .font(.footnote).foregroundStyle(AudioTheme.secondary)
                }
            }
            .padding(.vertical, 4).buttonStyle(.borderless)
        }.surfaceRow()
    }

    private var defaultMenu: some View {
        Menu {
            Button("本机翻译 · 默认 AI 关闭") { propose(nil) }
            ForEach(catalog.services) { provider in
                Section(provider.title) {
                    Button("默认 · " + provider.config.model) {
                        propose(ModelChoice(serviceID: provider.id, model: nil))
                    }
                    Button("选择其他模型…") { browse = provider }
                }
            }
        } label: {
            Text("切换").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, AudioTheme.cardInset).frame(minHeight: AudioTheme.toolDiameter)
                .glassSurface(in: Capsule(), role: .primary)
                .frame(minHeight: AudioTheme.touchTarget).fixedSize(horizontal: true, vertical: false)
        }.disabled(!mayChange).accessibilityLabel("切换默认模型")
    }

    private var providerSection: some View {
        Section {
            ForEach(catalog.services) { service in
                NavigationLink { ModelServiceEditor(service: service) } label: {
                    HStack(spacing: AudioTheme.sectionGap) {
                        Image(airLive: .cloud).font(AudioTheme.icon).foregroundStyle(AudioTheme.accent)
                            .frame(width: AudioTheme.toolDiameter, height: AudioTheme.toolDiameter)
                            .background(AudioTheme.blueWash, in: Circle()).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: service.title).font(.subheadline.weight(.medium))
                            Text(verbatim: service.config.model).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                                .lineLimit(2).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        if preferences.verifiedServices.contains(service.id) {
                            Label("已试译", systemImage: AirLiveSymbol.ready.rawValue)
                                .font(.caption).foregroundStyle(AudioTheme.accent)
                        }
                    }
                }
            }
        } header: {
            HStack {
                AudioSectionTitle("提供商")
                Spacer()
                NavigationLink { ModelServiceEditor(service: nil) } label: {
                    Label("添加", systemImage: AirLiveSymbol.addService.rawValue)
                        .font(.footnote.weight(.semibold)).frame(minHeight: AudioTheme.touchTarget)
                }.accessibilityLabel("添加提供商")
            }
        }.surfaceRow()
    }

    private var assignments: some View {
        Section {
            DisclosureGroup(isExpanded: $showAssignments) {
                ForEach(TranslationTool.allCases) { tool in
                    TranslationRouteMenu(services: preferences, tool: tool,
                                         enabled: tool.isDesk || live.canChangeSharedModel, showTitle: true,
                                         localOnly: tool == .simultaneous ? live.translationMode == .local : (tool.isDesk && deskLocalOnly))
                }
                NavigationLink { ModelUseSelection(use: .summary) } label: {
                    let saved = catalog.choices[.summary].map { catalog.label(for: $0) } ?? ModelUse.summary.localLabel
                    let label = (catalog.followsDefault(.summary) ? "默认 · " : "") + saved
                    LabeledContent("AI 助手与会议总结", value: preferences.travelLocalOnly ? "离线停用" : label)
                }.disabled(preferences.travelLocalOnly)
                if catalog.overrideCount > 0 {
                    Button("恢复默认") { confirmReset = true }.disabled(!mayChange)
                }
            } label: {
                LabeledContent("按用途设置", value: catalog.overrideCount == 0 ? "全部跟随" : "\(catalog.overrideCount) 项例外")
            }
        } header: { AudioSectionTitle("使用范围") } footer: {
            if deskLocalOnly { Text("翻译页仅用本机，可在翻译偏好中修改。") }
            else if !showAssignments { Text("切换默认模型不影响单独设置。") }
        }.surfaceRow()
    }

    private func setSimultaneous(_ route: TranslationModelRoute) {
        guard mayChange else { return }
        update { try preferences.configure(.simultaneous, route: route) }
    }

    private func update(_ action: () throws -> Void) {
        do { try action(); modelError = "" }
        catch { modelError = error.localizedDescription }
    }

    private func finishSearch() {
        defer { searchedChoice = nil }
        if let searchedChoice { propose(searchedChoice) }
    }

    private func propose(_ choice: ModelChoice?) {
        guard mayChange, choice != selectedDefault else { return }
        pendingChoice = choice
        confirmedDestination = choice.flatMap { catalog.resolve($0) }
        confirmModel = true
    }
}

private struct LocalResourceList: View {
    @ObservedObject var library: ModelLibrary
    var target: AppLanguage?
    var sources: [AppLanguage] = []
    var variants: [SpeechVariant] = []
    @Environment(\.scenePhase) private var scene
    @State private var search = ""
    @State private var revision = 0

    var body: some View {
        List {
            ResourceMatches(library: library, search: search, revision: revision,
                            target: target, sources: sources, variants: variants)
        }
        .audioList().navigationTitle("语言资源").navigationBarTitleDisplayMode(.inline)
        .languageSearchField($search, prompt: target == nil ? Text("搜索语种或地区") : Text("搜索语种"))
        .refreshable { revision += 1 }
        .onChange(of: scene) { _, value in if value == .active { revision += 1 } }
    }
}

private struct ResourceMatches: View {
    @ObservedObject var library: ModelLibrary
    let search: String
    let revision: Int
    let target: AppLanguage?
    let sources: [AppLanguage]
    let variants: [SpeechVariant]
    var includeAutomatic = false

    var body: some View {
        let query = LanguageSearch(search)
        let languages = query.languages(in: sources.filter { $0 != target })
        let regions = query.regions(in: variants)
        let automatic = includeAutomatic && !query.isEmpty ? query.languages(in: AppLanguage.allCases) : []
        let presets = includeAutomatic ? ModelResource.matchingWhisperPresets(search, matchesLanguage: !automatic.isEmpty) : []
        if let target, !languages.isEmpty {
            Section {
                ForEach(languages) { source in
                    ModelAssetRow(library: library, kind: .translation(source, target), name: source.localizedName, revision: revision)
                }
            } header: { AudioSectionTitle("译成 " + target.localizedName) }.surfaceRow()
        }
        if !regions.isEmpty {
            Section {
                ForEach(regions) { variant in
                    ModelAssetRow(library: library, kind: .speech(variant), name: variant.name, revision: revision)
                }
            } header: { AudioSectionTitle("Apple 语音识别") }.surfaceRow()
        }
        if !presets.isEmpty {
            Section {
                ForEach(presets) { preset in
                    ModelAssetRow(library: library, kind: .whisper(preset), name: preset.label,
                                  purpose: preset.recognitionHint, revision: revision)
                }
            } header: {
                if let first = automatic.first {
                    let label = automatic.count == 1 ? first.localizedName : "\(first.localizedName)等 \(automatic.count) 种"
                    AudioSectionTitle("自动识别 · " + label)
                } else { AudioSectionTitle("自动识别") }
            }.surfaceRow()
        }
        if !query.isEmpty && languages.isEmpty && regions.isEmpty && presets.isEmpty && !(includeAutomatic && revision == 0) {
            NoLanguageMatches()
        }
    }
}

private struct SystemModelStatus: View {
    @State private var voices: [AppLanguage] = []
    @State private var search = ""
    @Environment(\.scenePhase) private var scene
    var body: some View {
        let query = LanguageSearch(search)
        let matches = query.languages(in: voices)
        List {
            if !matches.isEmpty {
                Section {
                    ForEach(matches) { lang in
                        LabeledContent(lang.localizedName, value: AVSpeechSynthesisVoice(language: lang.speechLocale)?.name ?? lang.nativeName)
                    }
                } header: { AudioSectionTitle("系统朗读") }.surfaceRow()
            } else if !query.isEmpty { NoLanguageMatches() }
        }.audioList().navigationTitle("系统模型与声音").navigationBarTitleDisplayMode(.inline)
        .languageSearchField($search)
        .task(id: scene) {
            guard scene == .active else { return }
            let codes = AVSpeechSynthesisVoice.speechVoices().compactMap { Locale(identifier: $0.language).language.languageCode?.identifier }
            let installed = Set(codes.compactMap(AppLanguage.init(rawValue:)))
            voices = AppLanguage.allCases.filter { installed.contains($0) }
        }
    }
}
