import SwiftUI
import Translation

struct ConversationView: View {
    @EnvironmentObject private var workspace: TranslationWorkspace
    @AppStorage("conversation.suggestions") private var suggestionsEnabled = true
    @ObservedObject var listener: TranslationViewModel
    @ObservedObject var coordinator: DialogueCoordinator
    @ObservedObject private var reply: ConversationReplyModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    @State private var confirmStart = false
    @State private var localPartnerLanguages: [AppLanguage] = []
    @State private var pendingQuestion: DialogueQuestion?
    @State private var confirmQuestion = false
    @State private var confirmEnroll = false
    @State private var additionalSample = false
    @State private var confirmDelete = false
    @State private var notes: MeetingMinutes?
    @State private var summary: MeetingSummaryResult?
    @State private var showingCounter = false
    @State private var followsGroup = true
    @State private var followsLive = true
    @AppStorage(TranscriptLayout.preferenceKey) private var readingLayout: TranscriptLayout = .article

    init(model: TranslationViewModel) {
        listener = model
        coordinator = model.dialogue
        reply = model.dialogue.reply
    }

    var body: some View {
        NavigationStack {
            Group {
                if let editor = coordinator.editor {
                    DialogueEntryEditor(editor: editor, busy: reply.phase != .idle, message: reply.message,
                                        submit: { coordinator.submitEditor(editor.id, text: $0) },
                                        cancel: { coordinator.cancelEditor(editor.id) }).id(editor.id)
                } else if showingCounter && !coordinator.realtimeBusy {
                    CounterDisplayView(coordinator: coordinator, returnToList: { showingCounter = false },
                                       toggleCapture: toggleCapture)
                } else {
                    VStack(spacing: 4) {
                        if !typeSize.isAccessibilitySize { conversationOptions }
                        if coordinator.realtimeBusy {
                            liveTranscript
                        } else {
                            transcript
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { controls }
                }
            }
            .navigationTitle("面对面对话").navigationBarTitleDisplayMode(.inline)
            .toolbar(showingCounter && !coordinator.realtimeBusy ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                if coordinator.editor == nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { notes = coordinator.realtimeBusy ? listener.readableMinutes : coordinator.minutes } label: { Image(airLive: .minutes) }
                            .accessibilityLabel("对话记录与导出")
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Toggle("回复建议", isOn: $suggestionsEnabled)
                            Picker("场景", selection: $workspace.preferences.scene) {
                                ForEach(TranslationScene.allCases, id: \.self) { scene in
                                    Label(scene.title, systemImage: scene.symbol).tag(scene)
                                }
                            }
                        } label: { Label("对话场景", systemImage: workspace.preferences.scene.symbol) }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showingCounter = true } label: {
                            Label("柜台展示", systemImage: AirLiveSymbol.counter.rawValue)
                        }.labelStyle(.iconOnly).disabled(coordinator.realtimeBusy)
                        .accessibilityLabel("柜台双向展示").accessibilityHint("手机平放，对面读外语，你读中文。")
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("返回") { dismiss() } }
                }
            }
            .audioPage()
        }
        .onAppear { coordinator.open() }
        .task { localPartnerLanguages = await ModelLibrary.translationLanguages() }
        .sheet(item: $notes) { snapshot in
            MeetingMinutesView(minutes: snapshot, listening: listener.dialogueOwnsAudio || coordinator.realtimeBusy, savedSummary: $summary)
        }
        .interactiveDismissDisabled(coordinator.editor != nil)
        .confirmationDialog("开始连续听译？", isPresented: $confirmStart, titleVisibility: .visible) {
            Button("已告知在场人员，开始") { coordinator.start() }
        } message: {
            Text("请先告知所有参与者。返回其他页面后仍会收音，直到点「结束对话」。新对话会替换上次对话记录。")
            if let remote = listener.modelPreferences.remote(for: .dialogue) {
                Text("待译文字、启用的最近两句上下文和匹配术语会发送到 \(remote.baseURL)，使用 \(remote.model)。录音与声纹留在本机。")
            }
        }
        .confirmationDialog("使用提供商翻译这句追问？", isPresented: $confirmQuestion, titleVisibility: .visible) {
            Button("翻译并播放") { if let pendingQuestion { coordinator.ask(pendingQuestion) } }
            Button("取消", role: .cancel) {}
        } message: {
            if let pendingQuestion, let service = coordinator.textConnection {
                Text("发送到 \(service.baseURL)：\(pendingQuestion.prompt)")
            }
        }
        .confirmationDialog("登记我的声音", isPresented: $confirmEnroll, titleVisibility: .visible) {
            Button("开始采样") { coordinator.start(enrollment: true, additional: additionalSample) }
        } message: {
            Text(additionalSample ? "请用另一种语言独自说约五秒。最多保存三段声音特征，样本只存在本机。"
                 : "接下来请独自说约五秒。声音特征保存在本机钥匙串，重新登记成功后会替换旧样本。")
        }
        .confirmationDialog("删除本机保存的我的声纹？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除声纹", role: .destructive) { coordinator.removeVoiceprint() }
        }
    }

    private var conversationOptions: some View {
        VStack(alignment: .leading, spacing: 4) {
            TranscriptToolsRow(layout: $readingLayout) {
                NavigationLink {
                    let languages = listener.modelPreferences.remote(for: .dialogue) == nil ? localPartnerLanguages : AppLanguage.allCases
                    LanguageChooser(title: "对方的语言", languages: languages.filter { $0 != .chinese },
                                    selected: coordinator.automaticLanguage ? nil : coordinator.language,
                                    allowsAutomatic: true, choose: coordinator.selectLanguage)
                } label: {
                    Label(coordinator.automaticLanguage ? "自动识别" : coordinator.language.localizedName,
                          systemImage: AirLiveSymbol.speakerChoice.rawValue)
                        .transcriptToolFont()
                        .frame(minHeight: 44)
                }.disabled(!coordinator.canConfigureDialogue)
            } tool: {
                Menu {
                    Button(coordinator.enrolled ? "重新登记我的声音" : "登记我的声音") { additionalSample = false; confirmEnroll = true }
                        .disabled(!coordinator.canConfigureDialogue)
                    if coordinator.enrolled {
                        Button("补录另一种语言") { additionalSample = true; confirmEnroll = true }
                            .disabled(!coordinator.canConfigureDialogue)
                        Button("删除我的声纹", role: .destructive) { confirmDelete = true }
                            .disabled(coordinator.phase != .idle)
                    }
                } label: {
                    Label(coordinator.enrolled ? "已登记声纹" : "我的声纹", systemImage: AirLiveSymbol.voiceprint.rawValue)
                        .transcriptToolFont().frame(minHeight: 44)
                }
            }
            if coordinator.automaticLanguage && !coordinator.realtimeBusy {
                Text("中文回复译成 \(coordinator.language.name)").font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
            }
            if !coordinator.realtimeBusy {
                if typeSize.isAccessibilitySize {
                    devicePicker.pickerStyle(.menu)
                } else {
                    GlassChoiceBar("对话设备", selection: Binding(get: { coordinator.devicePreference },
                                                               set: coordinator.selectDevice), choices: deviceChoices)
                        .disabled(!coordinator.canAct)
                }
            }
        }.padding(.horizontal, typeSize.isAccessibilitySize ? 0 : 20)
    }

    private var devicePicker: some View {
        Picker("对话设备", selection: Binding(get: { coordinator.devicePreference }, set: coordinator.selectDevice)) {
            ForEach(deviceChoices) { choice in Text(choice.title).tag(choice.id) }
        }
        .disabled(!coordinator.canAct)
    }

    private var deviceChoices: [GlassChoice<DialogueDevice?>] {
        [GlassChoice(id: nil, title: "自动")] + DialogueDevice.allCases.map {
            GlassChoice(id: Optional($0), title: $0.rawValue)
        }
    }

    private var transcript: some View {
        let latestPartner = coordinator.entries.last(where: { $0.speaker == .partner })?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if typeSize.isAccessibilitySize { conversationOptions }
                    if coordinator.entries.isEmpty {
                        VStack(spacing: 12) {
                            Image(airLive: .participants).font(.title2).foregroundStyle(AudioTheme.accent)
                            Text(coordinator.automaticLanguage ? "自动识别对方语言" : "中文 ⇄ \(coordinator.language.name)").font(AudioTheme.headline)
                            Text(coordinator.playbackDevice == .phone
                                 ? "把手机放在你们之间。双方译文显示在这里，点喇叭就能用手机播放。"
                                 : "你说的话点喇叭才会外放，对方的中文译音自动送到耳机。")
                                .font(.subheadline).foregroundStyle(AudioTheme.secondary)
                        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 34)
                    }
                    if readingLayout == .article {
                        if coordinator.minutes.lines.count > coordinator.entries.count {
                            Button("完整记录") { notes = coordinator.minutes }
                        }
                        ForEach(coordinator.readingParagraphs) { paragraph in
                            TranscriptParagraphView(paragraph: paragraph, onInspect: { followsGroup = false }, accessory: missingPackControl) { entry in entryBody(entry) }
                            if let latestPartner, paragraph.rows.contains(where: { $0.id == latestPartner }),
                               let question = coordinator.amountQuestion { amountButton(question) }
                        }
                    } else {
                        ForEach(coordinator.entries) { entry in
                            entryBody(entry).captionCard(emphasized: entry.id == coordinator.entries.last?.id)
                            if entry.id == latestPartner, let question = coordinator.amountQuestion { amountButton(question) }
                        }
                    }
                    conversationStatus
                    Color.clear.frame(height: 1).id("group-bottom")
                }.padding(.horizontal, 20).padding(.vertical, 10)
            }
            .trackTranscriptScroll(following: $followsGroup, hasContent: !coordinator.entries.isEmpty, proxy: proxy, bottom: "group-bottom")
            .onChange(of: coordinator.entries.last?.id) { _, id in
                if id == nil { followsGroup = true }
                else if followsGroup { proxy.scrollTo("group-bottom", anchor: .bottom) }
            }
            .onChange(of: coordinator.entries.last(where: { !$0.translated.isEmpty })?.id) { _, _ in
                if followsGroup { proxy.scrollTo("group-bottom", anchor: .bottom) }
            }
            .onAppear { if followsGroup && !coordinator.entries.isEmpty { proxy.scrollTo("group-bottom", anchor: .bottom) } }
        }
    }

    private func amountButton(_ question: DialogueQuestion) -> some View {
        Button { ask(question) } label: {
            Label(question.label, systemImage: AirLiveSymbol.followUp.rawValue).frame(minHeight: 44)
        }.disabled(!coordinator.canAct)
    }

    private func entryBody(_ entry: DialogueEntry) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            AdaptiveRow {
                DialogueSpeakerLabel(entry: entry, coordinator: coordinator)
                if coordinator.automaticLanguage, entry.kind == .heard {
                    Text(entry.sourceLanguage?.name ?? "语种未确定")
                }
                if entry.kind == .typed { Text("手动填写") }
                if entry.translationPending { Text("翻译中") }
                if case .correction = entry.kind { Text("更正回复") }
                if entry.supersededBy != nil { Text("已更正") }
                if entry.correctionLanguage != nil {
                    Button { coordinator.beginCorrection(of: entry.id) } label: {
                        Label("更正", systemImage: AirLiveSymbol.edit.rawValue).frame(minHeight: 44)
                    }
                        .disabled(!coordinator.canAct || coordinator.pendingSpeakers[entry.id] != nil)
                }
            }.font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
            HStack(alignment: .top, spacing: 8) {
                Text(entry.translated.isEmpty ? entry.original : entry.translated)
                    .captionLine().textSelection(.enabled)
                if let destination = entry.playback(in: coordinator.playbackDevice) {
                    playbackButton(entry, destination: destination)
                }
            }
            if !entry.translated.isEmpty && entry.translated != entry.original {
                Divider().accessibilityHidden(true)
                Text(entry.original).captionLine().foregroundStyle(AudioTheme.secondary).textSelection(.enabled)
            }
            missingPackControl(entry)
            DialogueReverseCheck(entry: entry).id(entry.translated)
        }
        .contextMenu {
            if !entry.translated.isEmpty, !entry.isProvisional, entry.supersededBy == nil {
                Button {
                    workspace.record(entry.original, translated: entry.translated, kind: .conversation,
                                     detected: entry.sourceLanguage, destination: entry.translatedLanguage, favorite: true)
                } label: { Label("收藏这句话", systemImage: "star") }
            }
        }
    }

    @ViewBuilder private func missingPackControl(_ entry: DialogueEntry) -> some View {
        if let pair = entry.missingPack {
            MissingPackTranslation(library: listener.modelLibrary, pair: pair, original: entry.original) {
                coordinator.completeLocalEntry(entry.id, pair: pair, text: $0)
            }
        } else if let notice = entry.translationNotice {
            Text(notice).font(.caption).foregroundStyle(AudioTheme.secondary)
        }
    }

    private func playbackButton(_ entry: DialogueEntry, destination: DialoguePlayback) -> some View {
        let label: String
        switch destination {
        case .phoneSpeaker(let language):
            label = "用手机扬声器播放\(language.name)译文"
        case .earpiece(let language):
            label = "用耳机播放\(language.name)译文"
        }
        return Button { coordinator.play(entry) } label: {
            Label(label, systemImage: destination.symbol.rawValue).labelStyle(.iconOnly)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(AudioTheme.accent)
        .accessibilityLabel(label)
        .disabled(!coordinator.canAct || coordinator.pendingSpeakers[entry.id] != nil)
    }

    /// The primary listener remains the only audio owner; this is a read-only mirror.
    private var liveTranscript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if typeSize.isAccessibilitySize { conversationOptions }
                    Text("\(listener.interpretationMode.title) · \(listener.sourceLabel) → \(listener.target.name)")
                        .font(.headline)
                    Text("\(listener.interpretationMode.title)正在使用音频。停止后可以开始面对面对话。")
                        .font(.footnote).foregroundStyle(AudioTheme.secondary)
                    if readingLayout == .article {
                        if listener.hasEarlierReading { Button("完整记录") { notes = listener.readableMinutes } }
                        ForEach(listener.readingParagraphs) { paragraph in
                            TranscriptParagraphView(paragraph: paragraph, onInspect: { followsLive = false }) { row in mirrorCaption(row) }
                        }
                    } else {
                        ForEach(listener.captions.filter { $0.status != .superseded }) { row in
                            mirrorCaption(row).captionCard()
                        }
                    }
                    if !listener.draft.isEmpty {
                        Text(listener.draft).captionLine().foregroundStyle(AudioTheme.secondary)
                            .accessibilityLabel("识别中，" + listener.draft)
                    }
                    Color.clear.frame(height: 1).id("live-bottom")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .onAppear {
                if followsLive && !listener.captions.isEmpty { proxy.scrollTo("live-bottom", anchor: .bottom) }
            }
            .trackTranscriptScroll(following: $followsLive, hasContent: !listener.captions.isEmpty, proxy: proxy, bottom: "live-bottom")
            .onChange(of: listener.captions.last?.id) { _, id in
                if id == nil { followsLive = true }
                else if followsLive { proxy.scrollTo("live-bottom", anchor: .bottom) }
            }
            .onChange(of: listener.captions.last?.translated) { _, _ in if followsLive { proxy.scrollTo("live-bottom", anchor: .bottom) } }
            .onChange(of: listener.draft) { _, _ in if followsLive { proxy.scrollTo("live-bottom", anchor: .bottom) } }
        }
    }

    private func mirrorCaption(_ row: Caption) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !row.translated.isEmpty {
                Text(row.translated).captionLine()
                Divider().accessibilityHidden(true)
            }
            Text(row.original).captionLine().foregroundStyle(AudioTheme.secondary)
        }.textSelection(.enabled)
    }

    @ViewBuilder private var conversationStatus: some View {
        if coordinator.canShowTypingFallback { Button { coordinator.showTypingFallback() } label: { Label("直接递给对方填写", systemImage: AirLiveSymbol.typeReply.rawValue) } }
        if !coordinator.message.isEmpty {
            Text(coordinator.message).font(.footnote).foregroundStyle(AudioTheme.secondary)
        }
        if coordinator.phase == .preparing {
            ModelPreparationStatus(library: listener.modelLibrary, resources: coordinator.preparationResources)
        }
        if coordinator.phase == .idle && coordinator.entries.isEmpty {
            Text("请先告知在场人员。切换页面会继续收音，点「结束对话」停止。")
                .font(.caption).foregroundStyle(AudioTheme.secondary)
        }
    }

    private var controls: some View {
        VStack(spacing: 4) {
            if coordinator.realtimeBusy {
                Button { listener.stop(reason: listener.interpretationMode.title + "已手动停止。") } label: {
                    AudioActionLabel(title: "停止" + listener.interpretationMode.title, symbol: .stop)
                }.buttonStyle(.plain)
            } else {
                if suggestionsEnabled, coordinator.phase == .capturing, let row = coordinator.replyCandidate {
                    DialogueReplyStrip(coordinator: coordinator, workspace: workspace, row: row)
                        .id(row.id)
                }
                DialogueActionBar(title: coordinator.phase == .idle ? "开始连续对话" :
                                    (coordinator.phase == .capturing ? "结束对话" : "取消"),
                                  symbol: coordinator.phase == .idle ? .microphone : .stop,
                                  showsQuestions: coordinator.phase == .capturing || !coordinator.entries.isEmpty,
                                  questionsEnabled: coordinator.canAct, toggle: toggleCapture, ask: ask)
            }
        }.padding(.horizontal, 20).padding(.vertical, 8)
    }

    private func ask(_ question: DialogueQuestion) {
        if coordinator.phase == .idle, question.phrase(in: coordinator.language) == nil, coordinator.textConnection != nil {
            pendingQuestion = question
            confirmQuestion = true
        } else { coordinator.ask(question) }
    }

    private func toggleCapture() {
        if coordinator.phase == .idle {
            if coordinator.entries.isEmpty && !showingCounter && listener.modelPreferences.remote(for: .dialogue) == nil {
                coordinator.start()
            } else { confirmStart = true }
        } else { coordinator.end() }
    }
}

struct DialogueActionBar: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let symbol: AirLiveSymbol
    let showsQuestions: Bool
    let questionsEnabled: Bool
    let toggle: () -> Void
    let ask: (DialogueQuestion) -> Void

    var body: some View {
        if !showsQuestions {
            primary
        } else if typeSize.isAccessibilitySize {
            HStack(spacing: 8) {
                primary
                questionMenu
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    primary
                    shortcuts
                }
                HStack(spacing: 8) {
                    primary
                    questionMenu
                }
            }
        }
    }

    private var primary: some View {
        Button(action: toggle) { AudioActionLabel(title: title, symbol: symbol) }.buttonStyle(.plain)
    }

    private var shortcuts: some View {
        HStack(spacing: 0) {
            ForEach(DialogueQuestion.allCases) { question in
                Button { ask(question) } label: {
                    VStack(spacing: 2) {
                        Image(airLive: question.symbol).font(.subheadline.weight(.medium))
                        Text(question.shortLabel).font(.caption2)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(question.label)
                .accessibilityShowsLargeContentViewer { Label(question.label, systemImage: question.symbol.rawValue) }
            }
        }
        .padding(.horizontal, 4)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(AudioTheme.accent).buttonStyle(.plain)
        .glassSurface(in: Capsule(), role: .panel)
        .disabled(!questionsEnabled)
    }

    private var questionMenu: some View {
        Menu {
            ForEach(DialogueQuestion.allCases) { question in
                Button { ask(question) } label: { Label(question.label, systemImage: question.symbol.rawValue) }
            }
        } label: {
            Label("追问", systemImage: AirLiveSymbol.followUp.rawValue)
                .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .glassSurface(in: Circle(), role: .tool).disabled(!questionsEnabled)
    }
}
