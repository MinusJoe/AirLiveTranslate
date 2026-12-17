import SwiftUI

@MainActor
final class AssistantSession: ObservableObject {
    @Published private(set) var chat = AssistantConversation()
    @Published var question = ""
    @Published var reference = ""
    @Published var notice = ""
    @Published private(set) var writing = false
    @Published private(set) var editingOriginal: AssistantConversation?
    private var operation: Task<Void, Never>?
    private var beforeEdit: (question: String, reference: String)?
    let archive: AssistantArchive

    init(archive: AssistantArchive = AssistantArchive()) { self.archive = archive }

    var busy: Bool { chat.pending != nil }
    var locked: Bool { busy || writing }
    var hasContent: Bool { !chat.turns.isEmpty || !question.isEmpty || !reference.isEmpty || !notice.isEmpty }

    func send(using service: MeetingConnection, preferences: MeetingModelPreferences,
              workspace: TranslationWorkspace) {
        guard !locked, preferences.assistant == service, !preferences.travelLocalOnly else { return }
        guard !AssistantTravelQuery.expectsLocalInput(question),
              !reference.isEmpty || AssistantTravelQuery.local(question) == nil else { return }
        notice = ""
        let save = workspace.saveHistory
        do {
            let (id, request) = try chat.begin(question: question, reference: reference, service: service)
            let payload = try request.encoded()
            operation = Task { [weak self] in
                guard let self, self.chat.pending == id else { return }
                defer { if self.chat.pending == id { self.chat.cancel() } }
                do {
                    try Task.checkCancellation()
                    guard preferences.assistant == service else { return }
                    let answer = try await ConfiguredAssistant.complete(connection: service,
                        instructions: AssistantConversation.instructions, input: payload)
                    try Task.checkCancellation()
                    guard self.chat.pending == id, preferences.assistant == service else { return }
                    self.chat.finish(id, request: request, answer: answer, service: service)
                    self.completed(save: save && workspace.saveHistory)
                } catch {
                    guard !Task.isCancelled, self.chat.pending == id, preferences.assistant == service else { return }
                    self.notice = (error as? PipelineError)?.localizedDescription ?? "未能回答，请检查服务配置或重试。"
                }
            }
        } catch {
            chat.cancel()
            notice = error.localizedDescription
        }
    }

    func calculate(_ query: AssistantTravelQuery, save: Bool) {
        guard !locked, reference.isEmpty, AssistantTravelQuery.local(question) == query else { return }
        let answer = query.response()
        chat.appendLocal(question: question, tool: query.title, answer: answer)
        completed(save: save)
    }

    private func completed(save: Bool) {
        question = ""
        reference = ""
        notice = ""
        editingOriginal = nil
        beforeEdit = nil
        if save { persist(chat) }
    }

    func resume(_ record: AssistantConversation.Record, service: MeetingConnection?) throws {
        guard !locked else { return }
        let restored = try AssistantConversation(record: record, service: service, scope: AssistantScope.identifier(service))
        clear()
        chat = restored
    }

    func edit(_ turn: AssistantConversation.Turn) {
        guard !locked, editingOriginal == nil, let branch = chat.branch(before: turn.id) else { return }
        editingOriginal = chat
        beforeEdit = (question, reference)
        chat = branch
        question = turn.question
        reference = turn.reference
        notice = ""
    }

    func cancelEdit() {
        guard !locked, let original = editingOriginal else { return }
        chat = original
        question = beforeEdit?.question ?? ""
        reference = beforeEdit?.reference ?? ""
        editingOriginal = nil
        beforeEdit = nil
        notice = ""
    }

    func removeTurn(_ id: UUID, save: Bool) {
        guard !locked, editingOriginal == nil, chat.turns.contains(where: { $0.id == id }) else { return }
        var next = chat
        next.removeTurn(id)
        guard save else { chat = next; return }
        if next.turns.isEmpty {
            deleteRecords([chat.id], keepDraft: true) { _ in }
        } else {
            persist(next, replacing: true)
        }
    }

    private func persist(_ value: AssistantConversation, replacing: Bool = false) {
        let record = AssistantConversation.Record(id: value.id, updated: Date(), model: value.destination?.model,
            scope: AssistantScope.identifier(value.destination), turns: value.turns)
        writing = true
        Task {
            defer { writing = false }
            do {
                try await archive.save(record)
                if replacing && chat.id == record.id { chat = value; notice = "" }
            } catch {
                guard chat.id == record.id else { return }
                notice = replacing ? "删除失败，原记录已保留。" : "本轮未保存，请检查设备空间或清理历史。"
            }
        }
    }

    func deleteRecords(_ ids: Set<UUID>, keepDraft: Bool = false,
                       then: @escaping @MainActor (Result<[AssistantConversation.Record], Error>) -> Void) {
        guard !locked else { return }
        writing = true
        Task {
            defer { writing = false }
            do {
                let remaining = try await archive.delete(ids)
                if ids.contains(chat.id) || editingOriginal.map({ ids.contains($0.id) }) == true {
                    if keepDraft { chat = AssistantConversation(); notice = "" }
                    else { clear() }
                }
                then(.success(remaining))
            } catch {
                notice = "删除失败，原记录已保留。"
                then(.failure(error))
            }
        }
    }

    func cancel() {
        operation?.cancel()
        operation = nil
        if busy { chat.cancel() }
    }

    func clear() {
        cancel()
        chat = AssistantConversation()
        question = ""
        reference = ""
        notice = ""
        editingOriginal = nil
        beforeEdit = nil
    }
}

struct AssistantPanel: View {
    @ObservedObject var session: AssistantSession
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var workspace: TranslationWorkspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @FocusState private var editing: Bool
    @State private var deletion: UUID?
    @State private var confirmClear = false
    @State private var history = false
    @State private var tools = false
    private static let initialHeight = PresentationDetent.fraction(0.8)
    @State private var height = AssistantPanel.initialHeight

    private var needsText: Bool {
        session.chat.context.isEmpty && AssistantConversation.Suggestion.needsText(session.question, reference: session.reference)
    }

    private var valid: Bool {
        !needsText && !session.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            session.question.count <= AssistantConversation.questionLimit &&
            session.reference.count <= AssistantConversation.referenceLimit
    }

    var body: some View {
        NavigationStack {
            conversation(preferences.assistant)
                .audioPage()
                .navigationTitle("AI 助手")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        AudioCloseButton { session.cancel(); dismiss() }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("助手历史", systemImage: "clock.arrow.circlepath") {
                            editing = false
                            height = .large
                            history = true
                        }.disabled(session.locked || session.editingOriginal != nil)
                        Menu {
                            Button("新建对话", systemImage: "square.and.pencil") {
                                session.clear()
                                editing = true
                            }
                            Button("旅行工具", systemImage: "suitcase") { openTools() }
                            if session.hasContent && session.editingOriginal == nil {
                                Button("删除当前对话", systemImage: "trash", role: .destructive) { confirmClear = true }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .accessibilityLabel("更多操作").disabled(session.locked)
                    }
                }
                .navigationDestination(isPresented: $history) { AssistantHistoryView(session: session) }
                .navigationDestination(isPresented: $tools) { TravelToolsView(workspace: workspace) }
                .actionPrompt("删除当前对话？", isPresented: $confirmClear, message: "当前问答和草稿将一并清除。",
                              action: "删除", icon: .trash, destructive: true) {
                    if workspace.saveHistory && !session.chat.turns.isEmpty {
                        session.deleteRecords([session.chat.id]) { _ in }
                    } else { session.clear() }
                }
                .actionPrompt(item: $deletion) { id in
                    ActionPrompt("删除这轮问答？", message: "这条问题、引用和回答会一起删除。",
                                 primary: PromptAction("删除", .trash, destructive: true) {
                        session.removeTurn(id, save: workspace.saveHistory)
                    })
                }
        }.presentationDetents([Self.initialHeight, .large], selection: $height)
            .onChange(of: editing) { _, active in if active { height = .large } }
    }

    private func openTools() {
        editing = false
        height = .large
        tools = true
    }

    private func conversation(_ service: MeetingConnection?) -> some View {
        VStack(spacing: 0) {
            if let service {
                NavigationLink {
                    ModelUseSelection(use: .summary)
                } label: {
                    HStack(spacing: 6) {
                        AssistantGlyph(size: 17)
                        Text(verbatim: service.model).lineLimit(1)
                        if let host = URL(string: service.baseURL)?.host {
                            Text(verbatim: host).foregroundStyle(AudioTheme.secondary).lineLimit(1)
                        }
                        Image(systemName: "chevron.right").font(.caption2)
                    }.font(.footnote).frame(minHeight: 44).padding(.horizontal, 14)
                }.disabled(session.locked)
            } else {
                NavigationLink {
                    if preferences.catalog.services.isEmpty || preferences.travelLocalOnly {
                        ModelCenterDestination(showServices: true)
                    } else { ModelUseSelection(use: .summary) }
                } label: {
                    Label(preferences.travelLocalOnly ? "旅行离线模式 · 仅本机工具" : "选择助手模型",
                          systemImage: preferences.travelLocalOnly ? "lock" : "slider.horizontal.3")
                        .font(.footnote).frame(minHeight: 44)
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AudioTheme.sectionGap) {
                        if session.chat.turns.isEmpty && !session.busy {
                            if service != nil { suggestions }
                            examples
                        }
                        ForEach(session.chat.turns) { turn in
                            exchange(turn)
                        }
                        if session.busy {
                            Text(verbatim: session.question).font(.subheadline)
                                .foregroundStyle(AudioTheme.accent).frame(maxWidth: .infinity, alignment: .trailing)
                            ProgressView("正在回答").controlSize(.small)
                        }
                        if !session.notice.isEmpty {
                            Text(session.notice).font(.footnote).foregroundStyle(AudioTheme.secondary)
                        }
                        Color.clear.frame(height: 1).id("assistant-bottom")
                    }.padding(.horizontal, AudioTheme.pageInset).padding(.vertical, 8)
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear { if !session.chat.turns.isEmpty { proxy.scrollTo("assistant-bottom") } }
                .onChange(of: session.notice) { _, note in
                    if !note.isEmpty { proxy.scrollTo("assistant-bottom", anchor: .bottom) }
                }
                .onChange(of: session.chat.turns.last?.id) { _, _ in proxy.scrollTo("assistant-bottom", anchor: .bottom) }
                .onChange(of: session.busy) { _, _ in proxy.scrollTo("assistant-bottom", anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer(service) }
    }

    private var examples: some View {
        DisclosureGroup {
            ForEach(AssistantTravelQuery.examples, id: \.self) { example in
                Button {
                    session.question = example
                    session.notice = ""
                    editing = true
                } label: {
                    Text(verbatim: example).font(.footnote)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.disabled(!session.reference.isEmpty)
            }
            Button("打开旅行工具", systemImage: "suitcase") { openTools() }.frame(minHeight: 44)
        } label: {
            Label("本机工具示例", systemImage: "function").font(.subheadline)
        }.captionCard().disabled(session.locked)
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(AssistantConversation.Suggestion.allCases) { action in
                if action != .reply { Divider() }
                suggestion(action)
            }
        }.captionCard().disabled(session.busy)
    }

    private func suggestion(_ action: AssistantConversation.Suggestion) -> some View {
        Button {
            session.question = action.applying(to: session.question)
            session.notice = ""
            editing = true
        } label: {
            Label(action.rawValue, systemImage: action.icon).font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: AudioTheme.touchTarget, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func exchange(_ turn: AssistantConversation.Turn) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: turn.question)
                .foregroundStyle(AudioTheme.accent)
                .frame(maxWidth: .infinity, alignment: .trailing)
            if !turn.reference.isEmpty {
                DisclosureGroup("已引用的文字") {
                    Text(verbatim: turn.reference).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.footnote).foregroundStyle(AudioTheme.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                if let tool = turn.tool {
                    Label(tool + " · 本机", systemImage: "function").font(.caption).foregroundStyle(.secondary)
                }
                Text(verbatim: turn.answer).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                if turn.tool != nil, let query = AssistantTravelQuery.local(turn.question), query.isDraft {
                    NavigationLink {
                        AssistantDraftDestination(query: query)
                    } label: {
                        Label("打开" + query.title, systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                }
                HStack(spacing: 12) {
                    Button("编辑重问", systemImage: "pencil") {
                        session.edit(turn)
                        editing = true
                    }.font(.footnote)
                    Spacer()
                    Button("删除这轮问答", systemImage: "trash", role: .destructive) {
                        deletion = turn.id
                    }.labelStyle(.iconOnly).font(.footnote)
                }.buttonStyle(.borderless).frame(minHeight: 36)
                    .disabled(session.locked || session.editingOriginal != nil)
            }.captionCard()
        }.font(.subheadline).textSelection(.enabled)
    }

    private func composer(_ service: MeetingConnection?) -> some View {
        let query = session.reference.isEmpty ? AssistantTravelQuery.local(session.question) : nil
        let incomplete = query == nil && AssistantTravelQuery.expectsLocalInput(session.question)
        return VStack(spacing: 6) {
            if session.editingOriginal != nil {
                HStack {
                    Text(workspace.saveHistory ? "编辑后另开对话，原记录保留" : "编辑后另开临时对话")
                    Spacer()
                    Button("取消编辑") { session.cancelEdit() }.disabled(session.locked)
                }.font(.footnote)
            }
            if !session.reference.isEmpty {
                HStack(alignment: .top) {
                    TextField("引用文字", text: $session.reference, axis: .vertical)
                        .font(.footnote).lineLimit(1...4).disabled(session.busy)
                    Button("移除引用", systemImage: "xmark.circle.fill") { session.reference = "" }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44).disabled(session.busy)
                }.padding(.leading, 12).background(AudioTheme.blueWash, in: AudioTheme.cardShape)
            }
            if session.question.count > AssistantConversation.questionLimit ||
                session.reference.count > AssistantConversation.referenceLimit {
                Text("问题最多 2,000 字，引用最多 4,000 字。").font(.caption).foregroundStyle(AudioTheme.destructive)
            } else if needsText {
                Text("补充内容，或点回形针引用文字。").font(.caption).foregroundStyle(AudioTheme.secondary)
            }
            HStack(alignment: .bottom, spacing: 6) {
                references.disabled(session.locked || !session.reference.isEmpty || service == nil)
                TextField("问点什么…", text: $session.question, axis: .vertical)
                    .focused($editing).lineLimit(1...4).disabled(session.busy)
                    .font(.subheadline).padding(.vertical, 12)
                if session.busy {
                    Button { session.cancel() } label: {
                        Image(systemName: "stop.circle.fill").font(.title2).frame(width: 44, height: 44)
                    }.accessibilityLabel("停止回答")
                } else {
                    Button {
                        editing = false
                        if let query {
                            session.calculate(query, save: workspace.saveHistory)
                        } else if let service {
                            session.send(using: service, preferences: preferences, workspace: workspace)
                        }
                    } label: {
                        Image(systemName: query == nil ? "arrow.up.circle.fill" :
                              (query?.isDraft == true ? "doc.badge.plus" : "equal.circle.fill"))
                            .font(.title2).frame(width: 44, height: 44)
                    }.accessibilityLabel(query?.title ?? "发送给 \(service?.model ?? "助手")")
                        .disabled(!valid || incomplete || session.writing || phase != .active || (query == nil && service == nil))
                }
            }
            .padding(.horizontal, 4)
            .glassSurface(in: RoundedRectangle(cornerRadius: 24, style: .continuous), role: .panel)
            if incomplete {
                Button(session.reference.isEmpty ? "请核对指令，或打开旅行工具" : "请先移除引用，或打开旅行工具") {
                    openTools()
                }.font(.caption)
            } else {
                Text(hint(query, service)).font(.caption).foregroundStyle(AudioTheme.secondary)
            }
        }.padding(.horizontal, AudioTheme.pageInset).padding(.vertical, 8)
    }

    private func hint(_ query: AssistantTravelQuery?, _ service: MeetingConnection?) -> String {
        if let query { return query.title + (query.isDraft ? " · 本机草稿，需手动确认" : " · 本机计算，不发给模型") }
        if service == nil { return "支持本机计算，其他问题需配置在线模型" }
        let count = session.chat.context.count
        let summary = count == 0 ? "仅发送问题和手动引用" : "追问附带最近 \(count) 轮模型问答"
        return summary + (workspace.saveHistory ? " · 本机保存" : " · 不保存")
    }

    private var references: some View {
        Menu {
            Button("最近听译", systemImage: "waveform") {
                attach(AssistantConversation.listeningExcerpt(workspace.listener.captions))
            }
            Button("最近面对面", systemImage: "bubble.left.and.bubble.right") {
                attach(AssistantConversation.dialogueExcerpt(workspace.listener.dialogue.entries))
            }
            Button("翻译页文字", systemImage: "translate") {
                guard !workspace.preferLocal else { return }
                attach(AssistantConversation.excerpt([(workspace.input, workspace.result)]))
            }.disabled(workspace.preferLocal)
        } label: {
            Image(systemName: "paperclip").font(.body).frame(width: 44, height: 44)
        }.accessibilityLabel("引用文字")
    }

    private func attach(_ excerpt: String) {
        guard !session.busy else { return }
        session.notice = excerpt.isEmpty ? "暂无可引用的文字。" : ""
        session.reference = excerpt
    }
}
