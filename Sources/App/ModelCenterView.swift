import AVFAudio
import SwiftUI

struct ModelCenterDestination: View {
    let showServices: Bool
    @EnvironmentObject private var live: TranslationViewModel
    init(showServices: Bool = false) { self.showServices = showServices }
    var body: some View { ModelCenterView(live: live, group: live.dialogue, library: live.modelLibrary, showServices: showServices) }
}

struct ModelCenterView: View {
    @ObservedObject var live: TranslationViewModel
    @ObservedObject var group: DialogueCoordinator
    @ObservedObject var library: ModelLibrary
    @EnvironmentObject private var preferences: MeetingModelPreferences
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
            ]).padding(.horizontal, 20).padding(.vertical, 5)
            Group {
                if servicesTab {
                    List { serviceSections }
                } else {
                    let query = LanguageSearch(search)
                    List {
                        if query.isEmpty { localSections }
                        else {
                            if revision == 0 { ProgressView("检查可用语种") }
                            ResourceMatches(library: library, query: query, revision: revision,
                                            target: target, sources: supported, variants: variants, includeAutomatic: true)
                        }
                    }.languageSearchField($search, prompt: Text("搜索语种或地区"))
                }
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden).listSectionSpacing(12)
            .refreshable { await refresh() }
        }
        .audioPage().navigationTitle("模型中心").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .sheet(item: $minutes) { snapshot in
            MeetingMinutesView(minutes: snapshot, listening: live.isRunning || live.isBusy || live.dialogueOwnsAudio,
                               savedSummary: $summary, linksToModelCenter: false)
        }
        .confirmationDialog("将这个模型用于全部三个用途？", isPresented: $confirmModel, titleVisibility: .visible) {
            Button("应用到全部用途") { if let choice = pendingChoice { applyToAll(choice) } }
            Button("取消", role: .cancel) {}
        } message: {
            if let choice = pendingChoice, let service = preferences.catalog.services.first(where: { $0.id == choice.serviceID }) {
                Text("会议总结、实时听译和面对面对话的文字将使用 \(service.config.baseURL) 的 \(choice.model ?? service.config.model)。")
            }
        }
        .task(id: scene) { if scene == .active { await refresh() } }
        .onChange(of: servicesTab) { _, services in if services { search = "" } }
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

    @ViewBuilder private var localSections: some View {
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
            ModelAssetRow(library: library, kind: .worldSpeech, name: "Whisper Base", revision: revision)
            ModelAssetRow(library: library, kind: .multilingual, name: "SenseVoice Small", revision: revision)
            ModelAssetRow(library: library, kind: .speakers, name: "说话人识别", revision: revision)
            NavigationLink("按语种识别") {
                LocalResourceList(library: library, variants: variants)
            }
        } header: { AudioSectionTitle("本机识别") }.surfaceRow()
        Section { NavigationLink("系统模型与声音") { SystemModelStatus() } }.surfaceRow()
    }

    private var suggestedSources: [AppLanguage] {
        var result: [AppLanguage] = []
        for language in [live.source, group.language] + AppLanguage.common where language != target && supported.contains(language) {
            if !result.contains(language) { result.append(language) }
            if result.count == 5 { break }
        }
        return result
    }

    @ViewBuilder private var serviceSections: some View {
        modelAssignments
        Section {
            ForEach(preferences.catalog.services) { service in
                NavigationLink { ModelServiceEditor(service: service) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(service.title)
                        Text(verbatim: service.config.model).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                    }
                }
            }
            if preferences.catalog.services.isEmpty {
                NavigationLink { ModelServiceEditor(service: nil) } label: {
                    Label("添加提供商", systemImage: AirLiveSymbol.addService.rawValue)
                }
            }
            if !preferences.catalog.retiredKeys.isEmpty {
                Button("重试清理旧凭据") { preferences.retryKeyRemoval() }
            }
        } header: {
            HStack {
                AudioSectionTitle("提供商")
                Spacer()
                if !preferences.catalog.services.isEmpty {
                    NavigationLink { ModelServiceEditor(service: nil) } label: {
                        Image(airLive: .addService).frame(width: 44, height: 44)
                    }.accessibilityLabel("添加提供商")
                }
            }
        }.surfaceRow()
        if !live.readableMinutes.lines.isEmpty || !group.minutes.lines.isEmpty {
            Section {
                if !live.readableMinutes.lines.isEmpty { Button("实时听译纪要") { minutes = live.readableMinutes } }
                if !group.minutes.lines.isEmpty { Button("面对面对话纪要") { minutes = group.minutes } }
            } header: { AudioSectionTitle("当前记录") }.surfaceRow()
        }
    }

    private var selectionLabel: String {
        switch preferences.catalog.assignment {
        case .local: return "本机模型"
        case .shared(let choice): return preferences.catalog.label(for: choice)
        case .separate: return "已按用途分别选择"
        }
    }

    private var modelAssignments: some View {
        Section {
            Menu {
                Button("全部使用本机模型") { applyToAll(nil) }
                ForEach(preferences.catalog.services) { service in
                    Menu(service.title) {
                        Button("跟随默认 · " + service.config.model) { propose(service, model: nil) }
                        ForEach(service.options.filter { $0 != service.config.model }, id: \.self) { id in
                            Button(id) { propose(service, model: id) }
                        }
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("统一使用模型")
                    Text(verbatim: selectionLabel).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.disabled(!live.canChangeSharedModel || preferences.catalog.services.isEmpty)
            DisclosureGroup("按用途分别选择") {
                ForEach(ModelUse.allCases) { use in
                    NavigationLink { ModelUseSelection(use: use) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(use.title)
                            Text(verbatim: preferences.catalog.choices[use].map { preferences.catalog.label(for: $0) } ?? use.localLabel)
                                .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                        }
                    }
                }
            }
            if !modelError.isEmpty { Text(modelError).font(.footnote) }
        } header: { AudioSectionTitle("使用的模型") } footer: {
            if !live.canChangeSharedModel { Text("暂停听译后可更换模型。") }
        }.surfaceRow()
    }

    private func propose(_ service: SavedModelService, model: String?) {
        pendingChoice = ModelChoice(serviceID: service.id, model: model)
        confirmModel = true
    }

    private func applyToAll(_ choice: ModelChoice?) {
        guard live.canChangeSharedModel else { return }
        do { try preferences.selectForAll(choice); modelError = "" }
        catch { modelError = error.localizedDescription }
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
            ResourceMatches(library: library, query: LanguageSearch(search), revision: revision,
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
    let query: LanguageSearch
    let revision: Int
    let target: AppLanguage?
    let sources: [AppLanguage]
    let variants: [SpeechVariant]
    var includeAutomatic = false

    var body: some View {
        let languages = query.languages(in: sources.filter { $0 != target })
        let regions = query.regions(in: variants)
        let automatic = includeAutomatic && !query.isEmpty ? query.languages(in: AppLanguage.allCases) : []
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
        if let first = automatic.first {
            let label = automatic.count == 1 ? first.localizedName : "\(first.localizedName)等 \(automatic.count) 种"
            Section {
                ModelAssetRow(library: library, kind: .worldSpeech, name: "Whisper Base", revision: revision)
            } header: { AudioSectionTitle("自动识别 · " + label) }.surfaceRow()
        }
        if !query.isEmpty && languages.isEmpty && regions.isEmpty && automatic.isEmpty && !(includeAutomatic && revision == 0) {
            NoLanguageMatches()
        }
    }
}

private struct SystemModelStatus: View {
    @State private var voices: [AppLanguage] = []
    @State private var search = ""
    @Environment(\.scenePhase) private var scene
    @State private var intelligence = ""
    var body: some View {
        let query = LanguageSearch(search)
        let matches = query.languages(in: voices)
        List {
            if query.isEmpty { Section { LabeledContent("Apple 智能", value: intelligence) }.surfaceRow() }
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
            intelligence = MeetingSummary.unavailableReason ?? "可用"
            let codes = AVSpeechSynthesisVoice.speechVoices().compactMap { Locale(identifier: $0.language).language.languageCode?.identifier }
            let installed = Set(codes.compactMap(AppLanguage.init(rawValue:)))
            voices = AppLanguage.allCases.filter { installed.contains($0) }
        }
    }
}
