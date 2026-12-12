import SwiftUI

struct ModelServiceEditor: View {
    let service: SavedModelService?
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var live: TranslationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SavedModelService
    @State private var key = ""
    @State private var status = ""
    @State private var fetching: UUID?
    @State private var deleteService = false
    @State private var deleteKey = false
    @State private var confirmEdit = false
    @State private var useForAll = false

    init(service: SavedModelService?) {
        self.service = service
        _draft = State(initialValue: service ?? SavedModelService(id: UUID(), name: "", config: MeetingConnection(), models: []))
    }

    private var uses: [String] {
        let catalog = preferences.catalog
        let summary = catalog.choices[.summary]?.serviceID == draft.id ? [ModelUse.summary.title] : []
        return summary + TranslationTool.allCases.filter { catalog.selectedModel(for: $0)?.serviceID == draft.id }.map(\.title)
    }
    private var locked: Bool {
        let tool: TranslationTool = live.interpretationMode == .simultaneous ? .simultaneous : .live
        return (uses.contains(tool.title) && (live.isBusy || live.isRunning)) ||
            (uses.contains(TranslationTool.dialogue.title) && live.dialogueOwnsAudio)
    }
    private var sameAddress: Bool {
        guard let old = service, let endpoint = try? draft.config.endpoint() else { return false }
        return (try? old.config.endpoint()) == endpoint
    }

    var body: some View {
        List {
            Section {
                TextField("提供商名称（可选）", text: $draft.name)
                TextField("https://example.com/v1", text: $draft.config.baseURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("Base URL")
                SecureField(sameAddress ? "API Key（留空沿用已存的 Key）" : "API Key（如服务需要）", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if sameAddress { Button("移除已存的 Key", role: .destructive) { deleteKey = true }.disabled(locked) }
            } header: { AudioSectionTitle("提供商") } footer: {
                Text("Key 存在本机钥匙串。编辑地址时，需要为新地址重新填写凭据。")
            }.surfaceRow()
            Section {
                Picker("接口", selection: $draft.config.api) {
                    ForEach(MeetingAPI.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                TextField("默认模型 ID", text: $draft.config.model)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(fetching == nil ? "获取模型列表" : "正在获取…") { fetching = UUID() }
                    .disabled(preferences.travelLocalOnly || fetching != nil || (try? draft.config.endpoint()) == nil)
                if preferences.travelLocalOnly { Text("旅行离线模式下不向提供商请求模型列表。").font(.footnote) }
                if !draft.models.isEmpty {
                    Menu("选择默认模型（\(draft.models.count) 个）") {
                        ForEach(draft.models, id: \.self) { id in Button(id) { draft.config.model = id } }
                    }
                }
                Picker("推理强度", selection: $draft.config.effort) {
                    ForEach(ReasoningEffort.allCases, id: \.self) { value in
                        Text(value == .automatic ? "服务默认" : value.rawValue).tag(value)
                    }
                }
            } header: { AudioSectionTitle("模型") }.surfaceRow()
            if service == nil {
                Section {
                    Toggle("将默认模型用于全部用途", isOn: $useForAll)
                        .disabled(!live.canChangeSharedModel && !useForAll)
                } footer: {
                    Text(useForAll
                         ? "保存后，会议总结及所有翻译入口跟随此服务。工具页只用本机的开关仍然有效。"
                         : "只保存提供商，也可以稍后在模型中心统一选择。")
                }.surfaceRow()
            }
            if locked { Text("正在使用此服务，结束当前会话后可以修改。").font(.footnote).surfaceRow() }
            if !status.isEmpty { Text(status).font(.footnote).surfaceRow() }
            Button {
                if uses.isEmpty { save() } else { confirmEdit = true }
            } label: { AudioActionLabel(title: useForAll ? "保存并用于全部用途" : "保存提供商", symbol: .confirm) }
            .buttonStyle(.plain).disabled(locked || (useForAll && !live.canChangeSharedModel)).surfaceRow()
            if service != nil {
                Button("删除提供商", role: .destructive) { deleteService = true }.disabled(locked).surfaceRow()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .audioList().navigationTitle(service == nil ? "添加提供商" : "编辑提供商").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onChange(of: draft.config.baseURL) { _, _ in
            key = ""; fetching = nil; draft.models = []; draft.manualModels = nil; status = ""
        }
        .onChange(of: key) { _, _ in fetching = nil }
        .confirmationDialog("更新正在使用的共享配置？", isPresented: $confirmEdit, titleVisibility: .visible) {
            Button("保存更改") { save() }
        } message: {
            Text("关联用途包括\(uses.joined(separator: "、"))。默认模型为 \(draft.config.model)。修改服务地址后，这些用途会先切回本机，需重新选择。")
        }
        .confirmationDialog("删除此服务及其 Key？", isPresented: $deleteService, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard !locked, let service else { return }
                do { try preferences.deleteService(service); dismiss() } catch { status = error.localizedDescription }
            }
        } message: { Text("使用此服务的用途会切回本机。") }
        .confirmationDialog("移除此服务所有用途共用的 Key？", isPresented: $deleteKey, titleVisibility: .visible) {
            Button("移除 Key", role: .destructive) {
                guard !locked, sameAddress, let service else { return }
                do { try preferences.removeKeys(of: service); key = ""; status = "已移除凭据。" }
                catch { status = error.localizedDescription }
            }
        }
        .onChange(of: preferences.travelLocalOnly) { _, restricted in if restricted { fetching = nil } }
        .task(id: fetching) {
            guard let token = fetching, !preferences.travelLocalOnly else { return }
            let config = draft.config
            do {
                let endpoint = try config.endpoint()
                var secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
                if secret.isEmpty, sameAddress, let slot = service?.config.credentialSlot {
                    secret = try MeetingKeychain.read(endpoint, slot: slot)
                }
                let session = CustomMeetingModel.makeSession()
                defer { session.invalidateAndCancel() }
                let ids = try await CustomMeetingModel(connection: config, key: secret, session: session).listModels()
                guard fetching == token, !Task.isCancelled, !preferences.travelLocalOnly else { return }
                guard draft.config == config else {
                    fetching = nil
                    status = "服务已更改，请重新获取模型列表。"
                    return
                }
                draft.models = sameAddress ? preferences.catalog.refreshedModels(for: draft.id, listed: ids) : ids
                if draft.config.model.isEmpty, let first = ids.first { draft.config.model = first }
                status = ids.isEmpty ? "服务未列出模型，可手填 ID。" : "已获取 \(ids.count) 个模型。"
            } catch {
                guard fetching == token, !Task.isCancelled else { return }
                status = error.localizedDescription
            }
            fetching = nil
        }
    }

    private func save() {
        guard !locked, !useForAll || live.canChangeSharedModel else { return }
        do {
            try preferences.saveService(draft, key: key.trimmingCharacters(in: .whitespacesAndNewlines), useForAll: useForAll)
            key = ""
            dismiss()
        } catch { status = error.localizedDescription }
    }
}
