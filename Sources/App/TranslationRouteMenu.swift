import SwiftUI

/// All destinations use the same saved providers. A selection changes only
/// the current task and never copies credentials into the UI or defaults.
struct TranslationRouteMenu: View {
    @ObservedObject var services: MeetingModelPreferences
    let tool: TranslationTool
    var enabled = true
    var showTitle = false
    var localOnly = false
    var changed: (() -> Void)? = nil
    @State private var editWording = false
    @State private var searching: SavedModelService?
    @State private var problem: String?
    private var catalog: ModelCatalog { services.catalog }
    private var route: TranslationModelRoute { catalog.route(for: tool) }
    private var wording: TranslationWording { catalog.wording?[tool] ?? TranslationWording() }
    private var connection: MeetingConnection? { services.translationConnection(tool) }
    private var preset: String {
        let saved = catalog.selectedModel(for: tool).flatMap { catalog.resolve($0) }
        let name = saved?.model ?? "本机翻译"
        let style = saved != nil && wording.style != .standard ? " · " + wording.style.title : ""
        return name + style
    }
    private var restricted: Bool { localOnly || services.travelLocalOnly }
    private var value: String { restricted ? "仅限本机" : preset }

    var body: some View {
        Menu {
            if services.travelLocalOnly {
                Text("旅行离线模式已开启。可在旅行包或模型服务中关闭。")
                Text("退出后预设 · " + preset)
            } else if localOnly {
                Section("当前仅限本机") {
                    Text("预设 · " + preset)
                    Text(tool == .simultaneous ? "可在听译设置中更改同传翻译模式。" : "可在翻译偏好中关闭「工具页只用本机翻译」。")
                }
            }
            Section(restricted ? "更改预设" : tool.title) {
                if tool.rootUse == nil { option("沿用实时听译", .inherited) }
                option("Apple 本机翻译", .local)
                ForEach(catalog.services) { provider in
                    Menu(provider.title) {
                        option("默认 · " + provider.config.model,
                               .provider(ModelChoice(serviceID: provider.id, model: nil)))
                        ForEach(Array(provider.options.prefix(10)), id: \.self) { id in
                            option(id, .provider(ModelChoice(serviceID: provider.id, model: id)))
                        }
                        Button("搜索或输入模型 ID") { searching = provider }
                    }
                }
            }
            if connection != nil {
                Menu {
                    ForEach(TranslationStyle.allCases) { style in
                        Button {
                            if style == .custom { editWording = true }
                            else {
                                var next = wording
                                next.style = style
                                save(next)
                            }
                        } label: {
                            if wording.style == style { Label(style.title, systemImage: "checkmark") }
                            else { Text(style.title) }
                        }
                    }
                } label: { Label("风格 · " + wording.style.title, systemImage: "textformat") }
            }
            if !showTitle {
                NavigationLink { ModelCenterDestination(showServices: true) } label: {
                    Label("管理提供商", systemImage: "slider.horizontal.3")
                }
            }
        } label: {
            if showTitle {
                HStack {
                    Text(tool.title).foregroundStyle(AudioTheme.text).fixedSize(horizontal: true, vertical: false)
                    Spacer()
                    if restricted {
                        Label(value, systemImage: "lock").font(.footnote.weight(.medium))
                    } else {
                        Text((route == .inherited ? "跟随 · " : "") + value).lineLimit(1).truncationMode(.middle)
                    }
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }.frame(minHeight: 44)
            } else {
                HStack(spacing: 5) {
                    Image(systemName: restricted ? "lock" : (connection == nil ? "iphone" : "cloud"))
                    Text(value).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 11).frame(minHeight: 34)
                .glassSurface(in: Capsule(), role: .tool)
                .frame(minHeight: 44)
            }
        }
        .accessibilityLabel(tool.title + "模型")
        .accessibilityValue(localOnly ? value + "，预设为" + preset : value)
        .disabled(!enabled)
        .sheet(isPresented: $editWording) {
            TranslationPromptEditor(tool: tool, initial: wording.prompt) { next in save(next) }
        }
        .sheet(item: $searching) { provider in
            TranslationModelSearch(provider: provider) { value in
                guard enabled else { return }
                do {
                    try services.chooseModel(value, from: provider, for: tool)
                    changed?()
                } catch { problem = error.localizedDescription }
            }
        }
        .alert("无法修改模型", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("关闭", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    private func option(_ title: String, _ selection: TranslationModelRoute) -> some View {
        Button {
            guard enabled, selection != route else { return }
            do {
                try services.configure(tool, route: selection)
                changed?()
            } catch { problem = error.localizedDescription }
        } label: {
            if route == selection { Label(title, systemImage: "checkmark") }
            else { Text(verbatim: title) }
        }
    }

    private func save(_ next: TranslationWording) {
        guard enabled, next != wording else { return }
        do {
            try services.configure(tool, wording: next)
            changed?()
        } catch { problem = error.localizedDescription }
    }
}

private struct TranslationModelSearch: View {
    let provider: SavedModelService
    let choose: (String) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    private var entered: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                if !entered.isEmpty && !provider.options.contains(entered) {
                    Button {
                        dismiss()
                        choose(entered)
                    } label: { Label("使用输入的 ID · " + entered, systemImage: "plus") }
                        .disabled(entered.count > 256)
                }
                ForEach(provider.options.filter { entered.isEmpty || $0.localizedCaseInsensitiveContains(entered) },
                        id: \.self) { option in
                    Button { dismiss(); choose(option) } label: { Text(verbatim: option) }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索或输入模型 ID")
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(provider.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

private struct TranslationPromptEditor: View {
    let tool: TranslationTool
    let save: (TranslationWording) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss
    init(tool: TranslationTool, initial: String, save: @escaping (TranslationWording) -> Void) {
        self.tool = tool
        self.save = save
        _text = State(initialValue: initial)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例如，使用酒店前台的礼貌用语，保留英文地名。", text: $text, axis: .vertical)
                        .lineLimit(5...12).accessibilityLabel("翻译风格指令")
                } header: { Text(tool.title) } footer: {
                    Text("\(text.count) / \(TranslationWording.limit) 字。指令保存在本机，翻译时随原文发给所选模型。不要填写密码或密钥。")
                }
            }
            .navigationTitle("自定义翻译风格").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save(TranslationWording(style: .custom, prompt: text).normalized)
                        dismiss()
                    }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                               text.count > TranslationWording.limit)
                }
            }
        }.presentationDetents([.medium, .large])
    }
}

struct TranslationToolMenu: View {
    @ObservedObject var workspace: TranslationWorkspace
    let tool: TranslationTool
    var body: some View {
        if workspace.preferLocal {
            NavigationLink { TranslationPreferencesView(workspace: workspace) } label: {
                Label("仅限本机", systemImage: "lock").font(.footnote.weight(.medium))
            }.accessibilityHint("前往翻译偏好更改只用本机的设置")
        } else {
            TranslationRouteMenu(services: workspace.listener.modelPreferences, tool: tool,
                                 changed: { workspace.routeChanged(tool) })
        }
    }
}
