import SwiftUI

struct ModelServiceEditor: View {
    let service: SavedModelService?
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var live: TranslationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SavedModelService
    @State private var key = ""
    @State private var status = ""
    @State private var requestID: UUID?
    @State private var testing = false
    @State private var trial = ""
    @State private var showModels = false
    @State private var showAdvanced = false
    @State private var deleteService = false
    @State private var deleteKey = false
    @State private var confirmEdit = false
    @State private var makeDefault = false
    @Environment(\.dynamicTypeSize) private var typeSize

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
        let tool = live.translationTool
        return (uses.contains(tool.title) && (live.isBusy || live.isRunning)) ||
            (uses.contains(TranslationTool.dialogue.title) && live.dialogueOwnsAudio)
    }
    private var sameAddress: Bool {
        guard let old = service, let endpoint = try? draft.config.endpoint() else { return false }
        return (try? old.config.endpoint()) == endpoint
    }
    private var canDefault: Bool {
        live.canChangeSharedModel && !preferences.travelLocalOnly && (service == nil || sameAddress)
    }
    private var addressOK: Bool { (try? draft.config.endpoint()) != nil }
    private var sourceUnchanged: Bool {
        guard let service else { return true }
        return preferences.catalog.services.first(where: { $0.id == service.id })?.config == service.config
    }
    private var hasModel: Bool { MeetingConnection.validModelID(draft.config.model) }
    private var requesting: Bool { requestID != nil }
    private var canRequest: Bool { addressOK && sourceUnchanged && !preferences.travelLocalOnly && !requesting && !locked }

    var body: some View {
        List {
            connectionSection
            modelSection
            optionsSection
            if service != nil {
                Section {
                    if sameAddress {
                        Button("移除已存的 Key", role: .destructive) { deleteKey = true }
                    }
                    Button("删除提供商", role: .destructive) { deleteService = true }
                }.disabled(locked || requesting).surfaceRow()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .audioList()
        .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        .navigationTitle(service == nil ? "添加提供商" : "编辑提供商").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .audioSheet(isPresented: $showModels) {
            TranslationModelSearch(provider: draft, selectedID: draft.config.model) { id in
                draft.config.model = id
            }
        }
        .onChange(of: draft.config.baseURL) { _, _ in
            key = ""
            draft.models = []
            draft.manualModels = nil
            draft.config.model = ""
            invalidate()
        }
        .onChange(of: draft.config) { _, _ in invalidate() }
        .onChange(of: sourceUnchanged) { _, valid in if !valid { invalidate() } }
        .onChange(of: key) { _, _ in invalidate() }
        .onChange(of: preferences.travelLocalOnly) { _, _ in invalidate() }
        .onChange(of: locked) { _, value in if value { invalidate() } }
        .confirmationDialog(makeDefault ? "设为默认模型？" : "更新已启用的配置？",
                            isPresented: $confirmEdit, titleVisibility: .visible) {
            Button(makeDefault ? "保存并设为默认" : "保存修改") { save(asDefault: makeDefault) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(confirmation)
        }
        .confirmationDialog("删除此服务及其 Key？", isPresented: $deleteService, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard !locked, sourceUnchanged, let service else { return }
                do { try preferences.deleteService(service); dismiss() } catch { status = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已选择此服务的用途会切回本机。")
        }
        .confirmationDialog("移除此服务共用的 Key？", isPresented: $deleteKey, titleVisibility: .visible) {
            Button("移除 Key", role: .destructive) {
                guard !locked, sourceUnchanged, sameAddress, let service else { return }
                do {
                    try preferences.removeKeys(of: service)
                    invalidate()
                    key = ""
                } catch { status = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        }
        .task(id: requestID) {
            if let token = requestID { await runRequest(token) }
        }
        .onDisappear { requestID = nil }
    }

    private var connectionSection: some View {
        Section {
            TextField("https://example.com/v1", text: $draft.config.baseURL)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityLabel("服务地址")
            SecureField(sameAddress ? "API Key（留空沿用已存凭据）" : "API Key（按需填写）", text: $key)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        } header: {
            AudioSectionTitle("连接")
        } footer: {
            if !draft.config.baseURL.isEmpty && !addressOK { Text("请填写 HTTPS 服务地址，不含账号、查询或片段。") }
            else if service != nil && !sameAddress { Text("更换地址后需重新选择模型和填写凭据。") }
            else { Text("密钥仅保存在这台 iPhone 的钥匙串中。") }
        }.surfaceRow()
    }

    private var modelSection: some View {
        Section {
            Button {
                if draft.options.isEmpty && canRequest { start(test: false) }
                else { showModels = true }
            } label: {
                LabeledContent("默认模型") {
                    HStack(spacing: 6) {
                        if requesting && !testing { ProgressView().controlSize(.small) }
                        Text(verbatim: modelLabel).lineLimit(2).truncationMode(.middle)
                        Image(systemName: "chevron.forward").font(.caption)
                    }.foregroundStyle(AudioTheme.accent)
                }
            }.disabled(requesting || locked)
            if hasModel || !draft.options.isEmpty {
                Button("刷新模型列表") { start(test: false) }.disabled(!canRequest)
            } else {
                Button("手动填写模型 ID") { showModels = true }.disabled(locked || requesting)
            }
            Button {
                start(test: true)
            } label: {
                HStack {
                    Label(trial.isEmpty ? "试译一句" : "重新试译", systemImage: AirLiveSymbol.testTranslation.rawValue)
                    Spacer()
                    if requesting && testing { ProgressView().controlSize(.small) }
                    else if !trial.isEmpty { Label("试译通过", systemImage: AirLiveSymbol.ready.rawValue).font(.caption) }
                }
            }.disabled(!canRequest || !hasModel)
            if !trial.isEmpty {
                VStack(alignment: .leading, spacing: AudioTheme.itemGap) {
                    Text(verbatim: CustomMeetingModel.testSentence).foregroundStyle(AudioTheme.secondary)
                    Text(verbatim: trial).textSelection(.enabled)
                }.font(.subheadline)
            }
        } header: { AudioSectionTitle("模型") } footer: {
            if preferences.travelLocalOnly { Text("旅行离线模式下可手填模型 ID，不会请求列表或试译。") }
            else { Text("试译仅发送固定例句 “\(CustomMeetingModel.testSentence)” 和翻译指令。") }
        }.surfaceRow()
    }

    private var modelLabel: String {
        if requesting && !testing { return "正在获取…" }
        if hasModel { return draft.config.model }
        if !draft.options.isEmpty { return "选择模型" }
        return canRequest ? "获取并选择" : "手动填写"
    }

    private var optionsSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showAdvanced) {
                TextField("提供商名称（可选）", text: $draft.name)
                Picker("接口协议", selection: $draft.config.api) {
                    ForEach(MeetingAPI.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("推理强度", selection: $draft.config.effort) {
                    ForEach(ReasoningEffort.allCases, id: \.self) { value in
                        Text(value == .automatic ? "服务默认" : value.rawValue).tag(value)
                    }
                }
            } label: {
                LabeledContent("高级设置", value: draft.config.api.rawValue)
            }
        }.surfaceRow()
    }

    private var actions: some View {
        VStack(spacing: AudioTheme.itemGap) {
            if !sourceUnchanged {
                Text("此服务已更改，请返回后重新打开。").font(.footnote)
            } else if !status.isEmpty {
                Text(verbatim: status).font(.footnote).foregroundStyle(AudioTheme.secondary).fixedSize(horizontal: false, vertical: true)
            } else if locked {
                Text("暂停当前会话后可修改此服务。").font(.footnote)
            } else if !canDefault && !preferences.travelLocalOnly && !live.canChangeSharedModel {
                Text("可以先保存，暂停听译后再设为默认。").font(.footnote)
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: AudioTheme.itemGap))
                : AnyLayout(HStackLayout(spacing: AudioTheme.sectionGap))
            layout {
                Button {
                    requestSave(asDefault: false)
                } label: {
                    Text(service == nil ? "仅保存" : "保存修改").font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: AudioTheme.actionHeight)
                        .glassSurface(in: Capsule(), role: .tool)
                }
                if canDefault {
                    Button { requestSave(asDefault: true) } label: {
                        AudioActionLabel(title: "设为默认", symbol: .confirm)
                    }
                }
            }.buttonStyle(.plain).disabled(locked || requesting || !sourceUnchanged || !addressOK || !hasModel)
        }.audioDock()
    }

    private var confirmation: String {
        if makeDefault {
            let affected = uses.isEmpty ? "" : "当前使用此提供商的用途也会应用配置修改。"
            return "跟随默认的用途将使用 \(draft.config.model)（\(draft.config.baseURL)）。保留单独选择及仅限本机设置。" + affected
        }
        let effect = sameAddress ? "将使用此服务的新配置。" : "更换地址后会切回本机，需重新选择。"
        return uses.joined(separator: "、") + effect
    }

    private func invalidate() {
        requestID = nil
        trial = ""
        status = ""
    }

    private func start(test: Bool) {
        guard canRequest, !test || hasModel else { return }
        status = ""
        testing = test
        if test { trial = "" }
        requestID = UUID()
    }

    @MainActor private func runRequest(_ token: UUID) async {
        let config = draft.config
        let test = testing
        defer { if requestID == token { requestID = nil } }
        @MainActor func current() -> Bool {
            requestID == token && !Task.isCancelled && draft.config == config && sourceUnchanged && !preferences.travelLocalOnly && !locked
        }
        guard current() else { return }
        do {
            let endpoint = try config.endpoint()
            var secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if secret.isEmpty, sameAddress, let slot = service?.config.credentialSlot {
                secret = try MeetingKeychain.read(endpoint, slot: slot)
            }
            let session = CustomMeetingModel.makeSession(for: .live, simultaneous: true)
            defer { session.invalidateAndCancel() }
            let client = CustomMeetingModel(connection: config, key: secret, session: session)
            if test {
                let text = try await client.testTranslation()
                guard current() else { return }
                trial = text
            } else {
                let ids = try await client.listModels()
                guard current() else { return }
                draft.models = sameAddress ? preferences.catalog.refreshedModels(for: draft.id, listed: ids) : ids
                if ids.isEmpty { status = "未列出模型，可以手动填写 ID。" }
                showModels = true
            }
        } catch {
            guard current() else { return }
            status = error.localizedDescription
        }
    }

    private func requestSave(asDefault: Bool) {
        makeDefault = asDefault
        if asDefault || !uses.isEmpty { confirmEdit = true }
        else { save(asDefault: false) }
    }

    private func save(asDefault: Bool) {
        guard !locked, !requesting, sourceUnchanged, !asDefault || canDefault else { return }
        do {
            try preferences.saveService(draft, key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                        makeDefault: asDefault, tested: !trial.isEmpty)
            key = ""
            dismiss()
        } catch { status = error.localizedDescription }
    }
}
