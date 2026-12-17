import SwiftUI
import UIKit

/// A stop button is only shown for the exact utterance started by this view.
struct PronunciationButton: View {
    let workspace: TranslationWorkspace
    let text: String
    let language: AppLanguage?
    let label: String
    var showTitle = false
    @EnvironmentObject private var listener: TranslationViewModel
    @State private var token: UUID?

    private var playing: Bool { token != nil && token == listener.pronunciationID }

    var body: some View {
        Button {
            if playing { stopIfCurrent() }
            else {
                workspace.speak(text, language: language ?? workspace.detectLanguage(text))
                token = listener.pronunciationID
            }
        } label: {
            HStack(spacing: 6) {
                ActionGlyph(playing ? AirLiveSymbol.stop.rawValue : AirLiveSymbol.speaker.rawValue, active: playing)
                if showTitle { Text(playing ? "停止" : label).font(.footnote.weight(.medium)) }
            }
            .frame(minWidth: AudioTheme.touchTarget, minHeight: AudioTheme.touchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "停止朗读" : (showTitle ? label : "朗读" + label))
        .onChange(of: text) { _, _ in stopIfCurrent() }
        .onChange(of: language) { _, _ in stopIfCurrent() }
        .onDisappear { stopIfCurrent() }
    }

    private func stopIfCurrent() {
        if playing { workspace.stopVoice() }
        token = nil
    }
}

struct TranslationDeskView: View {
    @ObservedObject var workspace: TranslationWorkspace
    @EnvironmentObject private var services: MeetingModelPreferences
    @FocusState private var editing: Bool
    @State private var compare = false
    @StateObject private var paired = ComparisonRunner()
    @AppStorage("desk.dualTranslation") private var wantsDual = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var repair: RepairSelection?
    @Environment(\.airLiveTypeface) private var face
    @AppStorage(CaptionSize.key) private var points = CaptionSize.standard
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    private enum Destination: Hashable {
        case liveCamera, screenshot, media, terms, memory, travel, models
    }
    @State private var destination: Destination?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                workspace.languageBar(forText: true)
                inputCard
                translationOptions
                if !paired.rows.isEmpty { pairedResults }
                if !workspace.partial.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(workspace.result.isEmpty ? "模型翻译中" : "正在回译")
                            .font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                        Text(workspace.partial).captionLine()
                    }.frame(maxWidth: .infinity, alignment: .leading).captionCard()
                }
                if !workspace.result.isEmpty { resultCard }
                if !workspace.responseStatus.isEmpty {
                    HStack {
                        Text(workspace.responseStatus).lineLimit(2)
                        Spacer()
                        if let seconds = workspace.firstResponseSeconds {
                            Text("首字 \(seconds, specifier: "%.2f") 秒").monospacedDigit()
                        }
                    }.font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                }
                if !workspace.notice.isEmpty {
                    Text(workspace.notice).font(.footnote).foregroundStyle(AudioTheme.secondary)
                    NavigationLink("查看语种和模型") { ModelCenterDestination() }.font(.footnote)
                }
                if !editing { shortcuts }
            }.padding(.horizontal, AudioTheme.pageInset).padding(.vertical, 8)
        }
        .navigationTitle("翻译").navigationBarTitleDisplayMode(.inline)
        .audioPage().scrollDismissesKeyboard(.interactively)
        .navigationDestination(item: $destination) { next in
            switch next {
            case .liveCamera: VisualTranslationView(workspace: workspace, mode: .liveCamera)
            case .screenshot: VisualTranslationView(workspace: workspace, mode: .screenshot)
            case .media: MediaTranslationView(workspace: workspace)
            case .terms: TranslationLexiconView(workspace: workspace)
            case .memory: PersonalTranslationLibraryView()
            case .travel: TravelPackView(workspace: workspace)
            case .models: ModelCenterDestination(showServices: true)
            }
        }
        .audioSheet(isPresented: $compare) { TranslationComparisonView(workspace: workspace) }
        .audioSheet(item: $repair) { item in CaptionRepairView(selection: item, workspace: workspace) }
        .onChange(of: services.catalog.profile(for: .text, localOnly: workspace.preferLocal)) { _, _ in
            clearPair()
            workspace.routeChanged(.text)
        }
        .onChange(of: workspace.input) { _, _ in clearPair() }
        .onChange(of: workspace.source) { _, _ in clearPair() }
        .onChange(of: workspace.target) { _, _ in clearPair() }
        .onChange(of: workspace.preferences) { _, _ in clearPair() }
        .onChange(of: workspace.preferLocal) { _, _ in clearPair() }
        .onChange(of: services.catalog) { _, _ in clearPair() }
        .onChange(of: scenePhase) { _, phase in if phase == .background && paired.running { clearPair() } }
        .onDisappear { paired.clear(); workspace.cancelText(); workspace.stopVoice() }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { editing = false }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { TranslationPreferencesView(workspace: workspace) } label: {
                    Image(airLive: .options)
                }.accessibilityLabel("翻译偏好")
            }
        }
    }

    private func clearPair() {
        guard !paired.rows.isEmpty else { return }
        paired.clear()
        workspace.stopVoice()
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                if workspace.input.isEmpty {
                    Text("输入或粘贴文字").captionLine().foregroundStyle(AudioTheme.secondary).padding(.top, 8).padding(.leading, 4)
                }
                TextEditor(text: $workspace.input).focused($editing).scrollContentBackground(.hidden)
                    .font(.system(size: CGFloat(points) * bodySize / 17, design: face.design))
                    .frame(height: max(78, CGFloat(points) * bodySize / 17 * 4.8))
                    .accessibilityLabel("输入原文")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { inputTools; Spacer(minLength: 0); translateButton }
                VStack(alignment: .leading, spacing: 6) { inputTools; translateButton }
            }.foregroundStyle(AudioTheme.accent)
        }.captionCard()
    }

    private var inputTools: some View {
        HStack(spacing: 0) {
            PasteButton(payloadType: String.self) { values in
                if let first = values.first { workspace.input = first }
            }.labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).accessibilityLabel("粘贴原文")
            if !workspace.input.isEmpty {
                Button { workspace.input = ""; workspace.notice = ""; workspace.stopVoice() } label: {
                    toolIcon(AirLiveSymbol.close.rawValue)
                }.accessibilityLabel("清空原文")
                PronunciationButton(workspace: workspace, text: workspace.input, language: workspace.source, label: "原文")
            }
        }
    }

    @ViewBuilder private var translateButton: some View {
        if busy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Button("取消") { clearPair(); workspace.cancelText() }.frame(minHeight: AudioTheme.touchTarget)
            }
        } else {
            Button("翻译") { translateInput() }
                .accessibilityHint(dualEnabled ? "同时获取本机和模型两份译文" : "翻译原文")
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.glassProminent).controlSize(.large)
                .tint(AudioTheme.button).foregroundStyle(.white)
                .disabled(workspace.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow {
                Text((workspace.detected?.localizedName ?? "原文") + " → " + workspace.target.localizedName)
                    .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                if workspace.detected != workspace.target {
                    Button { repair = workspace.textReviewSelection() } label: {
                        Label("纠错", systemImage: "pencil").font(.footnote.weight(.medium)).frame(minHeight: 44)
                    }.disabled(workspace.working)
                }
            }
            if workspace.detected == workspace.target {
                Button("交换语种") { workspace.swap(); translateInput() }
                    .font(.footnote.weight(.medium))
            }
            Text(workspace.result).captionLine().textSelection(.enabled)
            if let match = workspace.personalMatch {
                if match.isExact {
                    Label(match.label, systemImage: "books.vertical").font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                    if let correction = match.replacement {
                        Text("已按记忆修订为「" + correction + "」").font(.footnote).textSelection(.enabled)
                    }
                } else if !workspace.working {
                    PersonalMemorySuggestionView(match: match) { entry in
                        workspace.adoptPersonalMemory(match, entry: entry)
                    }
                }
            }
            TranslationCheckRow(original: workspace.input, translated: workspace.result, source: workspace.detected, target: workspace.target, home: workspace.listener.homeLanguage)
            if !workspace.alternative.isEmpty {
                Divider()
                Text("AI 场景表达 · 请核对金额和条件").font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                Text(workspace.alternative).captionLine().textSelection(.enabled)
                Button("使用这个表达") { workspace.acceptAlternative() }.disabled(workspace.working)
            } else if workspace.preferences.scene != .automatic, let service = workspace.writingModel {
                Button { workspace.offerSceneWording(using: service) } label: {
                    Label { Text("在线改写 · " + service.model) } icon: { AssistantGlyph(size: 18) }
                        .font(.footnote.weight(.medium))
                }.disabled(workspace.working)
                Text("发送原文和译文到 " + service.baseURL).font(.caption).foregroundStyle(.secondary)
            }
            if !workspace.back.isEmpty {
                Divider()
                Text("回译核对").font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                Text(workspace.back).captionLine().textSelection(.enabled)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { resultTools; Spacer(minLength: 0); reverseButton }
                VStack(alignment: .leading, spacing: 8) { resultTools; reverseButton }
            }
            .foregroundStyle(AudioTheme.accent)
        }.captionCard(emphasized: true)
    }

    private func toolIcon(_ name: String) -> some View {
        ActionGlyph(name)
            .frame(minWidth: AudioTheme.touchTarget, minHeight: AudioTheme.touchTarget)
            .contentShape(Rectangle())
    }

    private var resultTools: some View {
        HStack(spacing: 0) {
            Button { UIPasteboard.general.string = workspace.result } label: { toolIcon("doc.on.doc") }
                .accessibilityLabel("复制译文")
            PronunciationButton(workspace: workspace, text: workspace.result, language: workspace.target, label: "译文")
            Button {
                workspace.record(workspace.input.trimmingCharacters(in: .whitespacesAndNewlines), translated: workspace.result, kind: .text, detected: workspace.detected, favorite: true)
            } label: { toolIcon("star") }.accessibilityLabel("收藏译文")
            ShareLink(item: workspace.result) { toolIcon("square.and.arrow.up") }.accessibilityLabel("分享译文")
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("译文操作")
    }

    private var reverseButton: some View {
        Button("回译") { workspace.runText(reverse: true) }
            .font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
            .fixedSize(horizontal: true, vertical: false).disabled(workspace.working)
    }

    private var availablePair: TranslationComparison? {
        TranslationComparison.textPair(in: services.catalog, localOnly: workspace.preferLocal)
    }

    private var dualEnabled: Bool { wantsDual && workspace.connection != nil }
    private var busy: Bool { workspace.working || paired.running }
    private var hasInput: Bool { !workspace.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var translationOptions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AudioTheme.itemGap) {
                TranslationToolMenu(workspace: workspace, tool: .text)
                    .frame(maxWidth: 156, alignment: .leading).layoutPriority(1)
                Spacer(minLength: 0)
                dualControl
                sceneMenu.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 4) {
                TranslationToolMenu(workspace: workspace, tool: .text)
                AdaptiveRow { dualControl; sceneMenu }
            }
        }
        .font(.footnote.weight(.medium)).disabled(busy)
    }

    @ViewBuilder private var dualControl: some View {
        if !workspace.preferLocal && !services.travelLocalOnly {
            if workspace.connection != nil {
                Button {
                    workspace.stopVoice()
                    paired.clear()
                    wantsDual.toggle()
                } label: { dualLabel }
                .accessibilityValue(dualEnabled ? "已开启" : "已关闭")
                .accessibilityHint("同时显示 Apple 本机译文和当前模型译文")
            } else {
                Menu {
                    ForEach(services.catalog.services) { service in
                        Button("本机 + " + service.title + " · " + service.config.model) {
                            do {
                                let choice = ModelChoice(serviceID: service.id, model: nil)
                                try services.configure(.text, route: .provider(choice))
                                wantsDual = true
                            } catch { workspace.notice = error.localizedDescription }
                        }
                    }
                    moreItem("添加或管理提供商", AirLiveSymbol.addService.rawValue, .models)
                } label: { dualLabel }
            }
        }
    }

    private var dualLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: dualEnabled ? "checkmark" : "rectangle.split.2x1")
            Text("双译")
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 10).frame(minHeight: 34)
        .foregroundStyle(dualEnabled ? Color.white : AudioTheme.accent)
        .glassSurface(in: Capsule(), role: dualEnabled ? .selection : .tool)
        .frame(minHeight: AudioTheme.touchTarget).contentShape(Capsule())
    }

    private func translateInput() {
        editing = false
        workspace.stopVoice()
        paired.clear()
        guard wantsDual, let selection = availablePair else {
            workspace.runText()
            return
        }
        guard let input = workspace.prepareDualText() else { return }
        paired.start(selection, workspace: workspace, text: input.text, from: input.from, to: input.to)
    }

    @ViewBuilder private var pairedResults: some View {
        if let request = paired.input {
            VStack(alignment: .leading, spacing: AudioTheme.rowInset) {
                ForEach(paired.rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(airLive: row.target.connection == nil ? .phoneInput : .cloud)
                                .accessibilityHidden(true)
                            Text(verbatim: row.target.name).lineLimit(2).truncationMode(.middle)
                            Spacer(minLength: 0)
                            if let seconds = row.seconds {
                                Text("\(seconds, specifier: "%.2f") 秒").monospacedDigit()
                            }
                        }
                        .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                        switch row.value {
                        case .waiting:
                            ProgressView("正在翻译").controlSize(.small).font(.footnote)
                        case .draft(let text):
                            Text(verbatim: text).captionLine()
                            Text("翻译中").font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                        case .failure(let reason):
                            Text(verbatim: reason).font(.footnote).foregroundStyle(AudioTheme.secondary)
                            if row.target.connection == nil {
                                NavigationLink("查看本机语言包") { ModelCenterDestination() }.font(.footnote)
                            }
                        case .complete(let text):
                            Text(verbatim: text).captionLine().textSelection(.enabled)
                            HStack(spacing: 0) {
                                Button { UIPasteboard.general.string = text } label: { toolIcon("doc.on.doc") }
                                    .accessibilityLabel("复制" + row.target.name + "译文")
                                PronunciationButton(workspace: workspace, text: text, language: request.to, label: row.target.name + "译文")
                                Spacer()
                                Button("采用") {
                                    guard let selected = row.value.exportable else { return }
                                    workspace.stopVoice()
                                    workspace.useComparison(selected, original: request.text, from: request.from,
                                                            to: request.to, label: row.target.name)
                                    paired.clear()
                                }
                                .font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                                .accessibilityHint("采用后可回译、纠错和收藏")
                            }.buttonStyle(.plain).foregroundStyle(AudioTheme.accent)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if row.id != paired.rows.last?.id { Divider() }
                }
            }.captionCard(emphasized: true)
        }
    }

    /// A single glass strip keeps the three one-tap shortcuts aligned. The
    /// other six destinations stay in the same navigation stack.
    private var shortcuts: some View {
        HStack(spacing: 0) {
            quickImport("拍照", "camera", .camera)
            quickImport("图片", "photo", .photo)
            quickImport("文档", "doc.text", .document)
            Menu {
                Section("翻译") {
                    moreItem("实时相机", "text.viewfinder", .liveCamera)
                    moreItem("截图框选", "viewfinder", .screenshot)
                    moreItem("音视频", "play.rectangle", .media)
                    if !workspace.preferLocal && !services.travelLocalOnly && !services.catalog.services.isEmpty {
                        Button {
                            editing = false
                            workspace.stopVoice()
                            paired.clear()
                            compare = true
                        } label: { Label("多模型对比", systemImage: "rectangle.split.3x1") }
                            .disabled(busy || !hasInput)
                    }
                }
                Section("常用资料") {
                    moreItem("术语库", "character.book.closed", .terms)
                    moreItem("翻译记忆", "books.vertical", .memory)
                    moreItem("旅行包", "suitcase", .travel)
                }
            } label: { shortcut("更多", "ellipsis") }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4).padding(.vertical, 4)
        .glassSurface(in: AudioTheme.cardShape, role: .panel)
        .accessibilityElement(children: .contain).accessibilityLabel("翻译工具")
    }

    private func shortcut(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            ActionGlyph(icon)
            Text(title).font(.caption.weight(.medium)).foregroundStyle(AudioTheme.text)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func quickImport(_ title: String, _ symbol: String, _ mode: VisualImportMode) -> some View {
        NavigationLink { VisualTranslationView(workspace: workspace, mode: mode) } label: {
            shortcut(title, symbol)
        }
    }

    private func moreItem(_ title: String, _ symbol: String, _ next: Destination) -> some View {
        Button {
            editing = false
            destination = next
        } label: { Label(title, systemImage: symbol) }
    }

    private var sceneMenu: some View {
        Menu {
            Picker("场景", selection: $workspace.preferences.scene) {
                ForEach(TranslationScene.allCases, id: \.self) { value in
                    Label(value.title, systemImage: value.symbol).tag(value)
                }
            }
        } label: {
            Label(workspace.preferences.scene.title, systemImage: workspace.preferences.scene.symbol)
                .lineLimit(1).frame(minHeight: 44)
        }.accessibilityLabel("场景 · " + workspace.preferences.scene.title)
    }
}

struct TranslationPreferencesView: View {
    @ObservedObject var workspace: TranslationWorkspace
    var body: some View {
        Form {
            Section {
                Toggle("参考前两句", isOn: $workspace.preferences.usesContext)
                Picker("场景", selection: $workspace.preferences.scene) {
                    ForEach(TranslationScene.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                NavigationLink("术语库") { TranslationLexiconView(workspace: workspace) }
                NavigationLink("个人翻译记忆") { PersonalTranslationLibraryView() }
                NavigationLink("汇率与单位换算") { ConversionSettingsView() }
                NavigationLink("模型服务") { ModelCenterDestination(showServices: true) }
            } header: { Text("听译、对话与文件") } footer: {
                Text("场景会影响常用语、回复建议和模型措辞。")
            }
            Section {
                Toggle("保存翻译、对话与助手历史", isOn: $workspace.saveHistory)
                Toggle("翻译页只用本机翻译", isOn: $workspace.preferLocal)
            } footer: {
                Text("关闭后不再自动保存，已有记录和收藏保留。仅用本机时不发送文字。")
            }
        }.audioList().navigationTitle("翻译偏好").navigationBarTitleDisplayMode(.inline)
    }
}

struct TranslationLexiconView: View {
    @ObservedObject var workspace: TranslationWorkspace
    @State private var search = ""
    @State private var selected: VocabularyTerm?
    var body: some View {
        List {
            ForEach(workspace.preferences.terms.filter {
                search.isEmpty || [$0.term, $0.equivalent, $0.alias].contains { $0.localizedCaseInsensitiveContains(search) }
            }) { item in
                Button { selected = item } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.term + " → " + item.equivalent).font(.body)
                        Text(item.source + " → " + item.target + (item.alias.isEmpty ? "" : "  ·  常听成 " + item.alias))
                            .font(.caption).foregroundStyle(AudioTheme.secondary)
                    }
                }.swipeActions {
                    Button("删除", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) { workspace.preferences.terms.removeAll { $0.id == item.id } }
                }.surfaceRow()
            }
        }.audioList().navigationTitle("术语库").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜索术语或常见误识别")
        .overlay {
            if workspace.preferences.terms.isEmpty {
                ContentUnavailableView("添加常用术语", systemImage: "text.book.closed", description: Text("为人名、品牌和行业词指定译法，也可填写常被听错的说法。"))
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    let from = workspace.source ?? workspace.detected ?? (workspace.target == .english ? .chinese : .english)
                    selected = VocabularyTerm(from: from, to: workspace.target, term: "", equivalent: "")
                } label: { Label("添加术语", systemImage: "plus") }
            }
        }
        .audioSheet(item: $selected) { term in
            TermEditor(workspace: workspace, term: term)
        }
    }
}

private struct TermEditor: View {
    @ObservedObject var workspace: TranslationWorkspace
    @State var term: VocabularyTerm
    @Environment(\.dismiss) private var dismiss
    private var valid: Bool {
        !term.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !term.equivalent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        term.source != term.target && [term.term, term.equivalent, term.alias].allSatisfy { $0.count <= 120 && !$0.contains("⟦AL") }
    }

    var body: some View {
        NavigationStack {
            Form {
                NavigationLink {
                    LanguageChooser(title: "原文", languages: AppLanguage.allCases, selected: AppLanguage(rawValue: term.source)) {
                        if let lang = $0 { term.source = lang.rawValue }
                    }
                } label: { LabeledContent("原文", value: AppLanguage(rawValue: term.source)?.localizedName ?? term.source) }
                TextField("术语，例如 VoxTranslate", text: $term.term)
                NavigationLink {
                    LanguageChooser(title: "译成", languages: AppLanguage.allCases, selected: AppLanguage(rawValue: term.target)) {
                        if let lang = $0 { term.target = lang.rawValue }
                    }
                } label: { LabeledContent("译成", value: AppLanguage(rawValue: term.target)?.localizedName ?? term.target) }
                TextField("固定译法", text: $term.equivalent)
                Section { TextField("常听成（可选）", text: $term.alias) } footer: {
                    Text("识别定稿后将匹配的误写替换为术语。每项最多 120 字。匹配的术语及译法可随待译内容发给已确认的自定义服务。")
                }
            }.audioList().navigationTitle("编辑术语").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: AirLiveSymbol.close.rawValue) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("保存", systemImage: AirLiveSymbol.save.rawValue) { save() }.disabled(!valid) }
                }
        }
    }

    private func save() {
        guard let from = AppLanguage(rawValue: term.source), let to = AppLanguage(rawValue: term.target) else { return }
        let new = VocabularyTerm(id: term.id, from: from, to: to, term: term.term, equivalent: term.equivalent, alias: term.alias)
        var prefs = workspace.preferences
        prefs.terms.removeAll { $0.id == new.id || ($0.source == new.source && $0.target == new.target && $0.term.caseInsensitiveCompare(new.term) == .orderedSame) }
        prefs.terms.insert(new, at: 0)
        workspace.preferences = prefs
        workspace.saveFeedback.show("术语已保存")
        dismiss()
    }
}
