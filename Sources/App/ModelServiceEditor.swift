import SwiftUI

struct ModelServiceEditor: View {
    @EnvironmentObject private var saveFeedback: SaveFeedback
    let service: SavedModelService?
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var live: TranslationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SavedModelService
    @State private var preset: ModelServicePreset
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
        let start = service.map { ModelServicePreset.matching($0.config) } ?? .deepSeek
        _preset = State(initialValue: start)
        _draft = State(initialValue: service ?? SavedModelService(id: UUID(), name: start.rawValue,
                                                                  config: start.configuration, models: start.suggestedModels))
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
    private var keyReady: Bool { preset == .custom || sameAddress || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var canRequest: Bool { keyReady && addressOK && sourceUnchanged && !preferences.travelLocalOnly && !requesting && !locked }

    var body: some View {
        List {
            connectionSection
            modelSection
            optionsSection
            if service != nil {
                Section {
                    if sameAddress {
                        Button("移除密钥", systemImage: AirLiveSymbol.key.rawValue, role: .destructive) { deleteKey = true }
                    }
                    Button("删除提供商", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) { deleteService = true }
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
        .onChange(of: draft.config.model) { _, _ in
            if !draft.config.supportedEfforts.contains(draft.config.effort) {
                draft.config.effort = .automatic
            }
        }
        .onChange(of: draft.config) { _, _ in invalidate() }
        .onChange(of: sourceUnchanged) { _, valid in if !valid { invalidate() } }
        .onChange(of: key) { _, _ in invalidate() }
        .onChange(of: preferences.travelLocalOnly) { _, _ in invalidate() }
        .onChange(of: locked) { _, value in if value { invalidate() } }
        .actionPrompt(makeDefault ? "设为默认？" : "保存修改？", isPresented: $confirmEdit,
                      message: confirmation, action: "保存", icon: .save) {
            save(asDefault: makeDefault)
        }
        .actionPrompt("删除提供商？", isPresented: $deleteService,
                      message: "同时删除密钥，停止使用此服务。", action: "删除", icon: .trash, destructive: true) {
            guard !locked, sourceUnchanged, let service else { return }
            do { try preferences.deleteService(service); dismiss() } catch { status = error.localizedDescription }
        }
        .actionPrompt("移除密钥？", isPresented: $deleteKey, message: "共用此密钥的服务可能无法连接。",
                      action: "移除", icon: .trash, destructive: true) {
            guard !locked, sourceUnchanged, sameAddress, let service else { return }
            do {
                try preferences.removeKeys(of: service)
                invalidate()
                key = ""
            } catch { status = error.localizedDescription }
        }
        .task(id: requestID) {
            if let token = requestID { await runRequest(token) }
        }
        .onDisappear { requestID = nil }
    }

    private func switchPreset(_ next: ModelServicePreset) {
        guard next != preset, service == nil else { return }
        invalidate()
        key = ""
        preset = next
        draft = SavedModelService(id: draft.id, name: next == .custom ? "" : next.rawValue,
                                  config: next.configuration, models: next.suggestedModels)
    }

    private var endpointText: Binding<String> {
        Binding(get: { draft.config.baseURL }, set: { value in
            guard value != draft.config.baseURL else { return }
            invalidate()
            key = ""
            draft.models = []
            draft.manualModels = nil
            draft.config.model = ""
            draft.config.baseURL = value
        })
    }

    private var connectionSection: some View {
        Section {
            if service == nil {
                Picker("提供商", selection: Binding(get: { preset }, set: switchPreset)) {
                    ForEach(ModelServicePreset.allCases) { Text($0.rawValue).tag($0) }
                }.disabled(requesting)
            }
            if preset == .custom {
                TextField("https://example.com/v1", text: endpointText)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("服务地址")
            } else {
                LabeledContent("服务地址", value: draft.config.baseURL).font(.footnote)
            }
            SecureField(sameAddress ? "API Key（留空沿用）" : preset == .custom ? "API Key（按需填写）" : preset.rawValue + " API Key", text: $key)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        } header: {
            AudioSectionTitle("连接")
        } footer: {
            if !draft.config.baseURL.isEmpty && !addressOK { Text("请填写 HTTPS 服务地址，不含账号、查询或片段。") }
            else if service != nil && !sameAddress { Text("换地址后请重选模型、重填密钥。") }
            else if preset == .kimi || preset == .international { Text("请使用对应站点的 API Key，密钥仅存本机钥匙串。") }
            else { Text("密钥仅存本机钥匙串。") }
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
            if preferences.travelLocalOnly { Text("离线时可手填 ID，无法获取列表或试译。") }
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
                if preset == .custom {
                    Picker("接口协议", selection: $draft.config.api) {
                        ForEach(MeetingAPI.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Picker("推理强度", selection: $draft.config.effort) {
                    ForEach(draft.config.supportedEfforts, id: \.self) { value in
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
                Text("可先保存，暂停后再设为默认。").font(.footnote)
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: AudioTheme.itemGap))
                : AnyLayout(HStackLayout(spacing: AudioTheme.sectionGap))
            layout {
                Button {
                    requestSave(asDefault: false)
                } label: {
                    Label(service == nil ? "仅保存" : "保存修改", systemImage: AirLiveSymbol.save.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: AudioTheme.actionHeight)
                        .glassSurface(in: Capsule(), role: .tool)
                }
                if canDefault {
                    Button { requestSave(asDefault: true) } label: {
                        AudioActionLabel(title: "设为默认", symbol: .confirm)
                    }
                }
            }.buttonStyle(.plain).disabled(locked || requesting || !sourceUnchanged || !addressOK || !hasModel || !keyReady)
        }.audioDock()
    }

    private var confirmation: String {
        if makeDefault {
            let effect = uses.isEmpty ? "单独设置不变。" : "共用此服务的配置也会更新。"
            return "\(draft.config.model) · \(draft.config.baseURL)\n" + effect
        }
        if !sameAddress { return "地址变化，原有用途将断开。" }
        return uses.count == 1 ? "将更新\(uses[0])的配置。" : "将更新 \(uses.count) 个用途的配置。"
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
        guard keyReady, !locked, !requesting, sourceUnchanged, !asDefault || canDefault else { return }
        do {
            try preferences.saveService(draft, key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                        makeDefault: asDefault, tested: !trial.isEmpty)
            key = ""
            saveFeedback.show(asDefault ? "已保存并设为默认" : "提供商已保存")
            dismiss()
        } catch { status = error.localizedDescription }
    }
}
