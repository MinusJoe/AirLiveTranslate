import SwiftUI

/// A one-off review. Picking a different provider here does not change the
/// listening session, access its audio, or modify future translation defaults.
@MainActor
struct CaptionRepairView: View {
    let selection: RepairSelection
    @ObservedObject var workspace: TranslationWorkspace
    @ObservedObject private var services: MeetingModelPreferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var mode: CaptionRepairMode
    @State private var edited: String
    @State private var recognitionNote = ""
    @State private var connection: MeetingConnection?
    @State private var includeContext: Bool
    @State private var review: CaptionRepairCandidate?
    @ObservedObject private var library = PersonalTranslationLibrary.shared
    @State private var remember = false
    @State private var memoryError: String?
    @State private var operation: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var sending: Submission?
    @State private var notice = ""

    private struct Submission: Equatable {
        let profile: TranslationProfile
        let request: CaptionRepairRequest
        let preferences: TranslationPreferences
    }

    init(selection: RepairSelection, workspace: TranslationWorkspace) {
        self.selection = selection
        self.workspace = workspace
        let settings = workspace.listener.modelPreferences
        services = settings
        let localOnly = Self.restrictsRemote(selection.tool, workspace)
        let initial = settings.catalog.profile(for: selection.tool, localOnly: localOnly)
        let chosen = initial.connection ?? (localOnly ? nil : settings.assistant)
        _connection = State(initialValue: chosen)
        _edited = State(initialValue: selection.line.original)
        _includeContext = State(initialValue: workspace.preferences.usesContext)
        let canCorrect = chosen != nil
        _mode = State(initialValue: canCorrect && selection.tool != .text ? .correct : .retranslate)
    }

    private static func restrictsRemote(_ tool: TranslationTool, _ workspace: TranslationWorkspace) -> Bool {
        workspace.listener.modelPreferences.travelLocalOnly || (tool.isDesk && workspace.preferLocal) ||
            (tool == workspace.listener.translationTool && workspace.listener.translationMode == .local)
    }

    private var localOnly: Bool { Self.restrictsRemote(selection.tool, workspace) }
    private var running: Bool { operation != nil }
    private var supportsCorrection: Bool {
        connection != nil
    }
    private var hasContext: Bool { selection.previous != nil || selection.next != nil }
    private var providerName: String {
        guard let connection else { return mode == .correct ? "选择 AI 模型" : "Apple 本机翻译" }
        return ComparisonTarget.candidates(in: services.catalog).first(where: { $0.connection == connection })?.name ?? "请重新选择"
    }

    private var submission: Submission {
        let prefs = workspace.preferences
        let request = selection.request(mode: mode, edited: edited.trimmingCharacters(in: .whitespacesAndNewlines),
                                        useContext: includeContext && prefs.usesContext)
        let style = connection == nil ? "" : services.instructions(for: selection.tool)
        return Submission(profile: TranslationProfile(connection: connection, instructions: style, automaticFallback: false),
                          request: request, preferences: prefs)
    }

    private var current: Bool {
        switch selection.tool {
        case .live, .simultaneous:
            return workspace.listener.reviewSelection(selection.id)?.line == selection.line
        case .dialogue:
            return workspace.listener.dialogue.reviewSelection(selection.id)?.line == selection.line
        case .text:
            return workspace.textReviewSelection(id: selection.id)?.line == selection.line
        default: return false
        }
    }

    private func accepts(_ job: Submission) -> Bool {
        guard current, job == submission, TranslationPreferences.load() == job.preferences else { return false }
        guard let remote = job.profile.connection else { return true }
        return !localOnly && ComparisonTarget.candidates(in: services.catalog).contains { $0.connection == remote }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("操作", selection: $mode) {
                        ForEach(CaptionRepairMode.allCases) { item in Text(item.title).tag(item) }
                    }.pickerStyle(.segmented)
                    providerMenu
                } footer: {
                    if mode == .correct && !supportsCorrection {
                        Text("AI 纠错需选择提供商。也可手动改字后本机重译。")
                    } else if localOnly {
                        Text("当前设置仅限本机。")
                    } else {
                        Text("只用于这一句。采用后才替换内容，不自动播报。")
                    }
                }.disabled(running).surfaceRow()
                inputSection
                if let review { preview(review) }
                if !notice.isEmpty {
                    Text(notice).font(.footnote).foregroundStyle(AudioTheme.secondary).surfaceRow()
                }
                Section {
                    if running {
                        HStack {
                            ProgressView("正在处理本句").font(.subheadline)
                            Spacer()
                            Button("取消") { cancel() }.buttonStyle(.borderless)
                        }
                    } else {
                        if let review, review.isChange(from: selection.line) {
                            Toggle(library.existing(selection.line) == nil ? "采用时记住这句" : "采用时更新这条记忆",
                                   isOn: $remember)
                                .disabled(library.storageError != nil)
                            if let error = library.storageError {
                                Text(error).font(.footnote).foregroundStyle(.secondary)
                            } else if remember {
                                Text(library.enabled
                                     ? "原文、修订和译文仅存本机。相同语向再次遇到完全相同的原文或修订时会直接使用。"
                                     : "只在本机保存。翻译记忆已关闭，重新开启后才会复用。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Button { apply(review) } label: {
                                AudioActionLabel(title: "采用新译文", symbol: .confirm)
                            }.buttonStyle(.plain)
                        }
                        Button(review == nil ? actionTitle : "重新生成") {
                            let job = submission
                            if job.profile.connection == nil { propose(job) }
                            else { sending = job }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .disabled(!validInput || (mode == .correct && !supportsCorrection))
                    }
                }.surfaceRow()
            }
            .audioList()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("纠错与重译").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { AudioCloseButton { cancel(); dismiss() } }
            }
        }
        .actionPrompt(item: $sending) { job in
            let context = job.request.previous != nil || job.request.next != nil ? "、相邻原文" : ""
            let detail = job.profile.connection.map {
                "发送原文\(context)、术语和风格指令。\n\($0.model) · \($0.baseURL)"
            } ?? ""
            return ActionPrompt("在线重译？", message: detail, primary: PromptAction("发送", .cloud) { propose(job) })
        }
        .onChange(of: submission) { _, _ in cancel() }
        .alert("已采用译文，但未写入记忆", isPresented: Binding(
            get: { memoryError != nil }, set: { if !$0 { memoryError = nil } }
        )) {
            Button("知道了") { dismiss() }
        } message: { Text(memoryError ?? "") }
        .onChange(of: services.catalog) { _, _ in cancel(); connection = nil }
        .onChange(of: localOnly) { _, restricted in if restricted { cancel(); connection = nil } }
        .onChange(of: scene) { _, phase in if phase == .background { cancel() } }
        .onDisappear { cancel() }
    }

    private var validInput: Bool {
        let text = submission.request.text
        return !text.isEmpty && text.count <= CaptionRepairRequest.maximumCharacters &&
            (mode != .manual || text != selection.line.original)
    }

    private var actionTitle: String {
        switch mode {
        case .correct: "检查原文并重译"
        case .retranslate: "重新翻译"
        case .manual: "翻译修改后的原文"
        }
    }

    private var providerMenu: some View {
        Menu {
            Button("使用本机") { connection = nil }
            if !localOnly {
                ForEach(services.catalog.services) { service in
                    Menu(service.title) {
                        ForEach(service.options, id: \.self) { model in
                            Button(model) {
                                var remote = service.config
                                remote.model = model
                                connection = remote
                            }
                        }
                    }
                }
            }
        } label: {
            LabeledContent("本次模型") {
                HStack {
                    Text(verbatim: providerName).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
            }.frame(minHeight: 44)
        }
    }

    private var reviewAudio: [Float]? {
        switch selection.tool {
        case .live, .simultaneous: return workspace.listener.cachedSpeech(selection.id)
        case .dialogue: return workspace.listener.dialogue.cachedSpeech(selection.id)
        default: return nil
        }
    }

    private func recognizeAgain() {
        guard current, !running, let audio = reviewAudio else { recognitionNote = "本句原声已过期。"; return }
        cancel()
        let token = generation
        let library = workspace.listener.modelLibrary
        recognitionNote = "正在本机重新识别…"
        operation = Task { @MainActor in
            defer { if generation == token { operation = nil } }
            do {
                let result: String
                let source = selection.line.source
                if let preset = WhisperPreset.allCases.reversed().first(where: { WhisperSpeech.hasLocalAssets($0) }) {
                    if case .failed = library.states[.whisper(preset)] {
                        throw PipelineError.message("请先在模型中心修复识别模型。")
                    }
                    let engine = try await library.loadWorldSpeech(preset)
                    try Task.checkCancellation()
                    result = try await engine.recognize(audio, reviewLanguage: source)?.text ?? ""
                } else if AppLanguage.eastAsianModelLanguages.contains(source),
                          library.states[.multilingual] == .installed {
                    let manager = try await library.loadMultilingual()
                    let decoder = MultilingualSpeech(manager: manager)
                    let line = try await decoder.recognize(audio)
                    result = line?.source == source ? line?.text ?? "" : ""
                } else {
                    throw PipelineError.message("请先在模型中心下载 Whisper 识别模型。")
                }
                try Task.checkCancellation()
                guard token == generation, current, reviewAudio != nil else { recognitionNote = "本句已变化或原声已过期。"; return }
                let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { recognitionNote = "没有识别出清晰的发言。"; return }
                guard text != selection.line.original else { recognitionNote = "重新识别结果与原文一致。"; return }
                edited = text
                mode = .manual
                recognitionNote = "已填入候选原文，核对后再翻译。"
            } catch {
                if !Task.isCancelled && generation == token { recognitionNote = error.localizedDescription }
            }
        }
    }

    private var inputSection: some View {
        Section {
            if reviewAudio != nil {
                Button("用原声重新识别", systemImage: "waveform") { recognizeAgain() }
                    .disabled(running || !current)
            } else if selection.tool == .dialogue && !workspace.listener.dialogue.cacheSpeech {
                Text("若要重新识别，请在发言前从面对面「…」开启本次缓存原声。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !recognitionNote.isEmpty { Text(recognitionNote).font(.footnote).foregroundStyle(.secondary) }
            if mode == .manual {
                TextField("更正原文", text: $edited, axis: .vertical).lineLimit(2...8)
                    .accessibilityLabel("更正原文").disabled(running)
                Text("\(edited.count) / \(CaptionRepairRequest.maximumCharacters)").font(AudioTheme.meta)
            } else {
                HighlightedCaptionText(text: selection.line.original, enabled: true).captionLine().textSelection(.enabled)
            }
            if !selection.line.translated.isEmpty {
                Text(selection.line.translated).captionLine().foregroundStyle(.secondary).textSelection(.enabled)
            }
            if hasContext && workspace.preferences.usesContext {
                Toggle("参考相邻原文", isOn: $includeContext).disabled(running)
                if let before = submission.request.previous { context("上一句", before) }
                if let after = submission.request.next { context("下一句", after) }
            }
        } header: {
            Text(selection.line.source.localizedName + " → " + selection.line.target.localizedName)
        } footer: {
            if submission.request.text.count > CaptionRepairRequest.maximumCharacters {
                Text("原文过长，可用手动改字缩短至 \(CaptionRepairRequest.maximumCharacters) 字以内。")
            }
        }.surfaceRow()
    }

    private func context(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(AudioTheme.meta)
            Text(text).font(.footnote).textSelection(.enabled)
        }.foregroundStyle(.secondary)
    }

    private func preview(_ result: CaptionRepairCandidate) -> some View {
        Section {
            if result.original != selection.line.original {
                HighlightedCaptionText(text: result.original, enabled: true).captionLine().textSelection(.enabled)
            }
            HighlightedCaptionText(text: result.translated, enabled: true).captionLine().textSelection(.enabled)
            ForEach(Array(result.warnings.enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.footnote)
            }
            if !result.isChange(from: selection.line) { Text("与当前内容一致").font(.footnote) }
        } header: { Text("建议结果") } footer: {
            if selection.tool != .text {
                Text("采用后同步更新本次会议记录。已导出或已收藏的副本不会改动。")
            }
        }.surfaceRow()
    }

    private func cancel() {
        generation = UUID()
        if recognitionNote == "正在本机重新识别…" { recognitionNote = "" }
        operation?.cancel()
        operation = nil
        review = nil
        remember = false
        sending = nil
        notice = ""
    }

    private func propose(_ job: Submission) {
        guard !running, accepts(job) else { notice = "原文或设置已变化，请重新打开。"; return }
        cancel()
        let token = generation
        let use: ModelUse = selection.tool == .dialogue ? .dialogue : .live
        operation = Task { @MainActor in
            defer { if generation == token { operation = nil } }
            do {
                try Task.checkCancellation()
                guard generation == token, accepts(job) else { return }
                let result = try await CaptionRepairService.propose(job.request, profile: job.profile, use: use)
                try Task.checkCancellation()
                guard generation == token else { return }
                guard accepts(job) else { notice = "原文或设置已变化，结果已丢弃。"; return }
                review = result
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                notice = error.localizedDescription
            }
        }
    }

    private func apply(_ result: CaptionRepairCandidate) {
        guard current, result == review else { notice = "这句已有更新，无法覆盖。"; return }
        let changed: Bool
        switch selection.tool {
        case .live, .simultaneous: changed = workspace.listener.adoptRepair(result, for: selection)
        case .dialogue: changed = workspace.listener.dialogue.adoptRepair(result, for: selection)
        case .text: changed = workspace.adoptRepair(result, for: selection)
        default: changed = false
        }
        guard changed else { notice = "这句已变化或不再可用。"; return }
        if remember {
            do { try library.remember(result, for: selection.line) }
            catch { memoryError = error.localizedDescription; return }
        }
        dismiss()
    }
}
