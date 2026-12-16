import SwiftUI

@MainActor
final class AssistantSession: ObservableObject {
    @Published private(set) var chat = AssistantConversation()
    @Published var question = ""
    @Published var reference = ""
    @Published var notice = ""
    private var operation: Task<Void, Never>?

    var busy: Bool { chat.pending != nil }
    var hasContent: Bool { !chat.turns.isEmpty || !question.isEmpty || !reference.isEmpty || !notice.isEmpty }

    func send(using service: MeetingConnection, preferences: MeetingModelPreferences) {
        guard !busy, preferences.assistant == service, !preferences.travelLocalOnly else { return }
        notice = ""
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
                    self.question = ""
                    self.reference = ""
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
    }
}

struct AssistantPanel: View {
    @ObservedObject var session: AssistantSession
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var workspace: TranslationWorkspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @FocusState private var editing: Bool
    @State private var confirmClear = false

    private var needsText: Bool {
        session.chat.turns.isEmpty && AssistantConversation.Suggestion.needsText(session.question, reference: session.reference)
    }

    private var valid: Bool {
        !needsText && !session.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            session.question.count <= AssistantConversation.questionLimit &&
            session.reference.count <= AssistantConversation.referenceLimit
    }

    var body: some View {
        NavigationStack {
            Group {
                if let service = preferences.assistant {
                    conversation(service)
                } else {
                    unavailable
                }
            }
            .audioPage()
            .navigationTitle("AI 助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    AudioCloseButton { session.cancel(); dismiss() }
                }
                if session.hasContent {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空对话", systemImage: "trash") { confirmClear = true }
                    }
                }
            }
            .actionPrompt("清空对话？", isPresented: $confirmClear, message: "这次问答和草稿将一并清除。",
                          action: "清空", icon: .trash, destructive: true) { session.clear() }
        }
    }

    private var unavailable: some View {
        ContentUnavailableView {
            Label {
                Text(preferences.travelLocalOnly ? "旅行离线模式" : "选择助手模型")
            } icon: { AssistantGlyph(size: 40).foregroundStyle(AudioTheme.accent) }
        } description: {
            Text(preferences.assistantHint)
        } actions: {
            if preferences.catalog.services.isEmpty || preferences.travelLocalOnly {
                NavigationLink("模型中心") { ModelCenterDestination(showServices: true) }
            } else {
                NavigationLink("选择已配置的模型") { ModelUseSelection(use: .summary) }
            }
        }
    }

    private func conversation(_ service: MeetingConnection) -> some View {
        VStack(spacing: 0) {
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
            }.disabled(session.busy)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AudioTheme.sectionGap) {
                        if session.chat.turns.isEmpty && !session.busy { suggestions }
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
                .onChange(of: session.busy) { _, _ in proxy.scrollTo("assistant-bottom", anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer(service) }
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
            Text(verbatim: turn.answer).frame(maxWidth: .infinity, alignment: .leading)
                .lineSpacing(3).captionCard()
        }.font(.subheadline).textSelection(.enabled)
    }

    private func composer(_ service: MeetingConnection) -> some View {
        VStack(spacing: 6) {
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
                references.disabled(session.busy || !session.reference.isEmpty)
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
                        session.send(using: service, preferences: preferences)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title2).frame(width: 44, height: 44)
                    }.accessibilityLabel("发送给 \(service.model)").disabled(!valid || phase != .active)
                }
            }
            .padding(.horizontal, 4)
            .glassSurface(in: RoundedRectangle(cornerRadius: 24, style: .continuous), role: .panel)
            Text(session.chat.turns.isEmpty ? "仅发送问题和手动引用的文字" : "追问附带最近 \(min(3, session.chat.turns.count)) 轮问答")
                .font(.caption).foregroundStyle(AudioTheme.secondary)
        }.padding(.horizontal, AudioTheme.pageInset).padding(.vertical, 8)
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
