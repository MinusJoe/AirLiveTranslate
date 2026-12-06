import AVFAudio
import SwiftUI

struct ModelCenterDestination: View {
    @EnvironmentObject private var live: TranslationViewModel
    var body: some View { ModelCenterView(live: live, group: live.dialogue, library: live.modelLibrary) }
}

struct ModelCenterView: View {
    @ObservedObject var live: TranslationViewModel
    @ObservedObject var group: DialogueCoordinator
    @ObservedObject var library: ModelLibrary
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @Environment(\.scenePhase) private var scene
    @State private var minutes: MeetingMinutes?
    @State private var summary: MeetingSummaryResult?
    @State private var intelligenceStatus = "正在检查…"
    @State private var voices: [AppLanguage: String] = [:]
    @State private var pendingChoice: ModelChoice?
    @State private var confirmModel = false
    @State private var modelError = ""

    private var featured: [ModelResource] {
        var resources: [ModelResource] = [.multilingual, .speakers, .speech(live.sourceVariant)]
        if preferences.remote(for: .live) == nil && live.source != live.target {
            resources.append(.translation(live.source, live.target))
        }
        if preferences.remote(for: .dialogue) == nil {
            for kind in [ModelResource.translation(.chinese, group.language), .translation(group.language, .chinese)] {
                if !resources.contains(kind) { resources.append(kind) }
            }
        }
        return resources
    }
    private var others: [ModelResource] {
        let allPairs = AppLanguage.allCases.flatMap { from in
            AppLanguage.allCases.filter { $0 != from }.map { ModelResource.translation(from, $0) }
        }
        return (SpeechVariant.allCases.map(ModelResource.speech) + allPairs).filter { !featured.contains($0) }
    }

    var body: some View {
        List {
            Section {
                ForEach(preferences.catalog.services) { service in
                    NavigationLink { ModelServiceEditor(service: service) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(service.title)
                            Text(verbatim: service.config.model).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                NavigationLink { ModelServiceEditor(service: nil) } label: {
                    Label("添加提供商", systemImage: AirLiveSymbol.addService.rawValue)
                }
                if !preferences.catalog.retiredKeys.isEmpty {
                    Button("旧凭据待清理，解锁后重试") { preferences.retryKeyRemoval() }
                }
            } header: { AudioSectionTitle("模型提供商") } footer: {
                Text("每家提供商只需填写一次地址和 Key，可保存多家。")
            }.surfaceRow()
            modelAssignments
            if !live.readableMinutes.lines.isEmpty || !group.minutes.lines.isEmpty {
                Section {
                    if !live.readableMinutes.lines.isEmpty {
                        Button("查看实时听译纪要") { minutes = live.readableMinutes }
                    }
                    if !group.minutes.lines.isEmpty {
                        Button("查看面对面对话纪要") { minutes = group.minutes }
                    }
                } header: { AudioSectionTitle("当前记录") }.surfaceRow()
            }
            Section {
                ForEach(featured, id: \.self) { kind in resourceRow(kind) }
                DisclosureGroup("其他语言资源") { ForEach(others, id: \.self) { kind in resourceRow(kind) } }
            } header: { AudioSectionTitle("本机资源") } footer: {
                Text("可在使用前准备。多人模型的进度包含下载与编译；Apple 翻译包由系统安装，只显示状态。离开此页仍可继续准备。")
            }.surfaceRow()
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Apple 智能 · 会议总结")
                    Text(intelligenceStatus).font(.footnote).foregroundStyle(AudioTheme.secondary)
                }
                ForEach(AppLanguage.allCases) { lang in
                    LabeledContent("系统朗读 · \(lang.name)", value: voices[lang] ?? "正在检查…")
                }
            } header: { AudioSectionTitle("系统管理") }.surfaceRow()
        }
        .audioList().navigationTitle("模型中心").navigationBarTitleDisplayMode(.inline)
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
        .task(id: featured) { await refresh() }
        .refreshable { await refresh() }
        .onChange(of: scene) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
    }

    private func refresh() async {
        preferences.retryKeyRemoval()
        intelligenceStatus = MeetingSummary.unavailableReason ?? "系统模型可用"
        voices = Dictionary(uniqueKeysWithValues: AppLanguage.allCases.map {
            ($0, AVSpeechSynthesisVoice(language: $0.speechLocale)?.name ?? "需在系统设置中准备")
        })
        await library.refresh(featured + others)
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
            Text(live.canChangeSharedModel ? "统一选择会同时更新会议总结、实时听译和面对面对话。" : "结束对话或暂停听译后，可统一更换模型。")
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

    @ViewBuilder private func resourceRow(_ kind: ModelResource) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(kind.title).font(.headline)
            switch kind {
            case .multilingual: Text("面对面对话 · 多语种语音转文字").font(.caption)
            case .speakers: Text("面对面对话 · 区分说话人与声纹登记").font(.caption)
            case .speech: Text("实时听译 · 本机语音转文字").font(.caption)
            case .translation: Text("本机文字翻译").font(.caption)
            }
            let state = library.states[kind] ?? .checking
            switch state {
            case .checking, .installed, .unavailable, .preparing: ResourceProgressLine(state: state)
            case .missing: resourceAction("待下载或补齐", kind: kind, label: "准备")
            case .cached: resourceAction("已有本地文件", kind: kind, label: "加载验证")
            case .failed(let reason): resourceAction(reason, kind: kind, label: "重试")
            }
        }.padding(.vertical, 5)
    }
    private func resourceAction(_ detail: String, kind: ModelResource, label: String) -> some View {
        AdaptiveRow {
            Text(detail).font(.footnote).foregroundStyle(AudioTheme.secondary)
            Button { library.request(kind) } label: {
                Label(label, systemImage: AirLiveSymbol.download.rawValue).frame(minHeight: 44)
            }.buttonStyle(.borderless)
                .disabled(library.waitingForOtherPair(kind))
        }
    }
}
