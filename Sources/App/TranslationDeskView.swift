import SwiftUI
import UIKit

struct TranslationDeskView: View {
    @ObservedObject var workspace: TranslationWorkspace
    @EnvironmentObject private var services: MeetingModelPreferences
    @FocusState private var editing: Bool
    @State private var compare = false
    @State private var repair: RepairSelection?
    @Environment(\.airLiveTypeface) private var face
    @AppStorage(CaptionSize.key) private var points = CaptionSize.standard
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                workspace.languageBar(forText: true)
                inputCard
                HStack(spacing: 10) {
                    TranslationToolMenu(workspace: workspace, tool: .text).disabled(workspace.working)
                    Spacer(minLength: 4)
                    sceneMenu
                    if !workspace.preferLocal && !services.travelLocalOnly && !services.catalog.services.isEmpty {
                        Button {
                            editing = false
                            compare = true
                        } label: {
                            Label("对比", systemImage: "rectangle.split.2x1")
                                .fixedSize(horizontal: true, vertical: false).frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("对比翻译")
                            .disabled(workspace.working || workspace.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }.font(.footnote.weight(.medium))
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
                GlassEffectContainer(spacing: 4) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 126 : 86), spacing: 9)], spacing: 9) {
                        importTile("实时相机", "viewfinder.circle", .liveCamera)
                        importTile("拍照", "camera", .camera)
                        importTile("图片", "photo", .photo)
                        importTile("截图框选", "viewfinder", .screenshot)
                        importTile("文档", "doc.text", .document)
                        NavigationLink { MediaTranslationView(workspace: workspace) } label: { tile("音视频", "play.rectangle") }
                        NavigationLink { TranslationLexiconView(workspace: workspace) } label: { tile("术语库", "character.book.closed") }
                        NavigationLink { PersonalTranslationLibraryView() } label: { tile("翻译记忆", "books.vertical") }
                        NavigationLink { TravelPackView(workspace: workspace) } label: { tile("旅行包", "suitcase") }
                    }
                    .buttonStyle(.plain)
                }
                if !workspace.notice.isEmpty {
                    Text(workspace.notice).font(.footnote).foregroundStyle(AudioTheme.secondary)
                    NavigationLink("查看语种和模型") { ModelCenterDestination() }.font(.footnote)
                }
            }.padding(.horizontal, 16).padding(.vertical, 8)
        }
        .navigationTitle("翻译").navigationBarTitleDisplayMode(.inline)
        .audioPage().scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $compare) { TranslationComparisonView(workspace: workspace) }
        .sheet(item: $repair) { item in CaptionRepairView(selection: item, workspace: workspace) }
        .onChange(of: services.catalog.profile(for: .text, localOnly: workspace.preferLocal)) { _, _ in
            workspace.routeChanged(.text)
        }
        .onDisappear { workspace.cancelText(); workspace.stopVoice() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { TranslationPreferencesView(workspace: workspace) } label: {
                    Image(systemName: "slider.horizontal.3")
                }.accessibilityLabel("翻译偏好")
            }
        }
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
                    toolIcon("xmark.circle")
                }.accessibilityLabel("清空原文")
                Button { workspace.speak(workspace.input, language: workspace.source ?? workspace.detectLanguage(workspace.input)) } label: {
                    toolIcon("speaker.wave.2")
                }.accessibilityLabel("朗读原文")
            }
        }
    }

    @ViewBuilder private var translateButton: some View {
        if workspace.working {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Button("取消") { workspace.cancelText() }.frame(minHeight: 44)
            }
        } else {
            Button("翻译") { editing = false; workspace.runText() }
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
                        Label("纠错与重译", systemImage: "wand.and.stars").font(.footnote.weight(.medium)).frame(minHeight: 44)
                    }.disabled(workspace.working)
                }
            }
            if workspace.detected == workspace.target {
                Button("换个方向翻译") { workspace.swap(); workspace.runText() }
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
            TranslationCheckRow(original: workspace.input, translated: workspace.result, source: workspace.detected, target: workspace.target)
            if !workspace.alternative.isEmpty {
                Divider()
                Text("AI 场景表达 · 请核对金额和条件").font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                Text(workspace.alternative).captionLine().textSelection(.enabled)
                Button("使用这个表达") { workspace.acceptAlternative() }.disabled(workspace.working)
            } else if workspace.preferences.scene != .automatic && workspace.connection == nil {
                Button { workspace.offerSceneWording() } label: {
                    Label("本机 AI · " + workspace.preferences.scene.title + "表达", systemImage: "sparkles")
                        .font(.footnote.weight(.medium))
                }.disabled(workspace.working)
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
        Image(systemName: name).font(.subheadline.weight(.medium)).imageScale(.medium)
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private var resultTools: some View {
        HStack(spacing: 0) {
            Button { UIPasteboard.general.string = workspace.result } label: { toolIcon("doc.on.doc") }
                .accessibilityLabel("复制译文")
            Button { workspace.speak(workspace.result, language: workspace.target) } label: { toolIcon("speaker.wave.2") }
                .accessibilityLabel("朗读译文")
            Button { workspace.stopVoice() } label: { toolIcon("stop.circle") }.accessibilityLabel("停止朗读")
            Button {
                workspace.record(workspace.input.trimmingCharacters(in: .whitespacesAndNewlines), translated: workspace.result, kind: .text, detected: workspace.detected, favorite: true)
            } label: { toolIcon("star") }.accessibilityLabel("收藏译文")
            ShareLink(item: workspace.result) { toolIcon("square.and.arrow.up") }.accessibilityLabel("分享译文")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 3)
        .glassSurface(in: Capsule(), role: .panel)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("译文操作")
    }

    private var reverseButton: some View {
        Button("回译") { workspace.runText(reverse: true) }
            .font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
            .fixedSize(horizontal: true, vertical: false).disabled(workspace.working)
    }

    private func tile(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.headline.weight(.medium)).foregroundStyle(AudioTheme.accent)
            Text(title).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity, minHeight: 60).padding(.vertical, 4)
            .glassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous), role: .tool)
    }

    private func importTile(_ title: String, _ symbol: String, _ mode: VisualImportMode) -> some View {
        NavigationLink { VisualTranslationView(workspace: workspace, mode: mode) } label: { tile(title, symbol) }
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
                Text("同语种的相邻句子可提供上下文。场景会影响本机常用中英短语、智能回复和自定义模型的措辞。")
            }
            Section {
                Toggle("保存翻译历史", isOn: $workspace.saveHistory)
                Toggle("工具页只用本机翻译", isOn: $workspace.preferLocal)
            } footer: {
                Text("关闭历史后只保存主动收藏的内容。工具页可分别指定模型。只用本机时，工具页不向提供商发送文字。")
            }
        }.navigationTitle("翻译偏好").navigationBarTitleDisplayMode(.inline)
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
                    Button("删除", role: .destructive) { workspace.preferences.terms.removeAll { $0.id == item.id } }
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
        .sheet(item: $selected) { term in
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
                TextField("术语，例如 DuoWave", text: $term.term)
                NavigationLink {
                    LanguageChooser(title: "译成", languages: AppLanguage.allCases, selected: AppLanguage(rawValue: term.target)) {
                        if let lang = $0 { term.target = lang.rawValue }
                    }
                } label: { LabeledContent("译成", value: AppLanguage(rawValue: term.target)?.localizedName ?? term.target) }
                TextField("固定译法", text: $term.equivalent)
                Section { TextField("常听成（可选）", text: $term.alias) } footer: {
                    Text("识别定稿后将匹配的误写替换为术语。每项最多 120 字。匹配的术语及译法可随待译内容发给已确认的自定义服务。")
                }
            }.navigationTitle("编辑术语").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(!valid) }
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
        dismiss()
    }
}
