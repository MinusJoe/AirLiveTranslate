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
    @State private var pendingStart: DialogueCoordinator.StartRequest?
    @State private var localPartnerLanguages: [AppLanguage] = []
    @State private var confirmEnroll = false
    @State private var additionalSample = false
    @State private var confirmDelete = false
    @State private var notes: MeetingMinutes?
    @State private var openNotebook: ListeningNotebook?
    @State private var repair: RepairSelection?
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
                        ListeningNotesMenu(notebook: coordinator.realtimeBusy ? listener.notebook : coordinator.notebook,
                                           showQuestions: { openNotebook = coordinator.realtimeBusy ? listener.notebook : coordinator.notebook },
                                           showMinutes: { notes = coordinator.realtimeBusy ? listener.minutesForReview : coordinator.minutesForReview }) {
                            Image(airLive: .minutes)
                        }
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
        .audioSheet(item: $notes) { snapshot in
            MeetingMinutesView(minutes: snapshot, listening: listener.dialogueOwnsAudio || coordinator.realtimeBusy, savedSummary: $summary)
        }
        .audioSheet(item: $openNotebook) { notebook in
            ListeningNotebookView(notebook: notebook, scene: workspace.preferences.scene)
        }
        .audioSheet(item: $repair) { item in CaptionRepairView(selection: item, workspace: workspace) }
        .interactiveDismissDisabled(coordinator.editor != nil)
        .confirmationDialog("替换上次对话记录？",
                            isPresented: Binding(get: { pendingStart != nil }, set: { if !$0 { pendingStart = nil } }),
                            titleVisibility: .visible, presenting: pendingStart) { request in
            if request.replacing != nil, !coordinator.notebook.report.items.isEmpty {
                Button("沿用关注问题，替换记录") {
                    coordinator.start(approved: request.profile, replacing: request.replacing, keepQuestions: true)
                }
            }
            Button("替换并开始新对话", role: .destructive) {
                coordinator.start(approved: request.profile, replacing: request.replacing)
            }
            Button("取消", role: .cancel) {}
        } message: { request in
            Text(startMessage(request))
        }
        .confirmationDialog(coordinator.pendingSend?.title ?? "确认发送？",
                            isPresented: Binding(get: { coordinator.pendingSend != nil },
                                                 set: { if !$0 { coordinator.pendingSend = nil } }),
                            titleVisibility: .visible, presenting: coordinator.pendingSend) { request in
            Button(request.button) { coordinator.confirm(request) }
            Button("取消", role: .cancel) {}
        } message: { request in
            if let service = request.profile.connection {
                Text("将「\(request.text)」、匹配术语和翻译风格指令发给 \(service.baseURL)，使用 \(service.model)。")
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
            if !coordinator.realtimeBusy {
                AdaptiveRow {
                    if coordinator.automaticLanguage {
                        Text("中文回复译成 \(coordinator.language.name)").font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                    }
                    if coordinator.phase == .idle {
                        TranslationRouteMenu(services: listener.modelPreferences, tool: .dialogue,
                                             enabled: listener.canChangeSharedModel)
                    } else if coordinator.phase == .capturing, coordinator.device == .headphones, !coordinator.guestOptions.isEmpty {
                        speakerFocusMenu
                    }
                }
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

    private var speakerFocusMenu: some View {
        let label = coordinator.focusedGuest.map { "仅播" + VoiceParty.guest($0).label } ?? "播报全部对方"
        return Menu {
            Section("按本次识别的声纹筛选 · 手动改名不登记声纹") {
                Picker("自动播报对象", selection: Binding(get: { coordinator.focusedGuest }, set: coordinator.selectGuest)) {
                    Text("全部对方").tag(nil as Int?)
                    ForEach(coordinator.guestOptions, id: \.self) { index in
                        Text(VoiceParty.guest(index).label).tag(Optional(index))
                    }
                }.pickerStyle(.inline)
            }
        } label: {
            Label(label, systemImage: AirLiveSymbol.headphoneOutput.rawValue)
                .font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("耳机自动播报，" + label)
        .accessibilityHint("只按本次识别到的声纹筛选播报。手动改过标签的句子可以点喇叭播放。")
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
                LazyVStack(alignment: .leading, spacing: AudioTheme.sectionGap) {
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
                            Button("完整记录") { notes = coordinator.minutesForReview }
                        }
                        ForEach(coordinator.readingParagraphs) { paragraph in
                            TranscriptParagraphView(paragraph: paragraph, onInspect: { followsGroup = false }, accessory: { entry in
                                if let draft = previewText(for: entry) {
                                    Text(draft).captionLine().foregroundStyle(AudioTheme.accent)
                                        .textSelection(.enabled).accessibilityLabel("暂译，" + draft)
                                }
                                missingPackControl(entry, warningsOnly: true)
                            }) { entry in entryBody(entry) }
                            .contextMenu {
                                ForEach(paragraph.rows.filter { $0.repairLine != nil }) { entry in
                                    Button("纠错与重译 · " + String(entry.original.prefix(22))) {
                                        repair = coordinator.reviewSelection(entry.id)
                                    }.disabled(!coordinator.canAct || coordinator.pendingSpeakers[entry.id] != nil)
                                }
                            }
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
                }.padding(.horizontal, AudioTheme.pageInset).padding(.vertical, 10)
            }
            .trackTranscriptScroll(following: $followsGroup, hasContent: !coordinator.entries.isEmpty, proxy: proxy, bottom: "group-bottom")
            .onChange(of: coordinator.entries.last?.id) { _, id in
                if id == nil { followsGroup = true }
                else if followsGroup { proxy.scrollTo("group-bottom", anchor: .bottom) }
            }
            .onChange(of: coordinator.entries.last(where: { !$0.translated.isEmpty })?.id) { _, _ in
                if followsGroup { proxy.scrollTo("group-bottom", anchor: .bottom) }
            }
            .onChange(of: coordinator.preview) { _, draft in
                if followsGroup, draft != nil { proxy.scrollTo("group-bottom", anchor: .bottom) }
            }
            .onAppear { if followsGroup && !coordinator.entries.isEmpty { proxy.scrollTo("group-bottom", anchor: .bottom) } }
        }
    }

    private func amountButton(_ question: DialogueQuestion) -> some View {
        Button { ask(question) } label: {
            Label(question.label, systemImage: AirLiveSymbol.followUp.rawValue).frame(minHeight: 44)
        }.disabled(!coordinator.canAct)
    }

    private func previewText(for entry: DialogueEntry) -> String? {
        guard entry.translationPending, coordinator.preview?.id == entry.id else { return nil }
        return coordinator.preview?.text
    }

    private func entryBody(_ entry: DialogueEntry) -> some View {
        let draft = previewText(for: entry)
        return VStack(alignment: .leading, spacing: 7) {
            AdaptiveRow {
                DialogueSpeakerLabel(entry: entry, coordinator: coordinator)
                if coordinator.automaticLanguage, entry.kind == .heard {
                    Text(entry.sourceLanguage?.name ?? "语种未确定")
                }
                if entry.kind == .typed { Text("手动填写") }
                if entry.translationPending { Text(draft == nil ? "翻译中" : "暂译 · 可能修订") }
                if case .correction = entry.kind { Text("更正回复") }
                if entry.supersededBy != nil { Text("已更正") }
                if entry.repairLine != nil {
                    Button { repair = coordinator.reviewSelection(entry.id) } label: {
                        Image(systemName: "wand.and.stars").frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                    }.accessibilityLabel("纠错与重译")
                        .disabled(!coordinator.canAct || coordinator.pendingSpeakers[entry.id] != nil)
                }
                if entry.correctionLanguage != nil {
                    Button { coordinator.beginCorrection(of: entry.id) } label: {
                        Label("更正", systemImage: AirLiveSymbol.edit.rawValue).frame(minHeight: 44)
                    }
                        .disabled(!coordinator.canAct || coordinator.pendingSpeakers[entry.id] != nil)
                }
            }.font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
            HStack(alignment: .top, spacing: 8) {
                Text(draft ?? (entry.translated.isEmpty ? entry.original : entry.translated))
                    .captionLine().textSelection(.enabled)
                if let destination = entry.playback(in: coordinator.playbackDevice) {
                    playbackButton(entry, destination: destination)
                }
            }
            if draft != nil || (!entry.translated.isEmpty && entry.translated != entry.original) {
                Divider().accessibilityHidden(true)
                Text(entry.original).captionLine().foregroundStyle(AudioTheme.secondary).textSelection(.enabled)
            }
            missingPackControl(entry)
            DialogueReverseCheck(entry: entry).id(entry.translated)
        }
        .contextMenu {
            if entry.repairLine != nil {
                Button("纠错与重译", systemImage: "wand.and.stars") { repair = coordinator.reviewSelection(entry.id) }
                    .disabled(!coordinator.canAct || coordinator.pendingSpeakers[entry.id] != nil)
            }
            if !entry.translated.isEmpty, !entry.isProvisional, entry.supersededBy == nil {
                Button {
                    workspace.record(entry.original, translated: entry.translated, kind: .conversation,
                                     detected: entry.sourceLanguage, destination: entry.translatedLanguage, favorite: true)
                } label: { Label("收藏这句话", systemImage: "star") }
            }
        }
    }

    @ViewBuilder private func missingPackControl(_ entry: DialogueEntry, warningsOnly: Bool = false) -> some View {
        if let pair = entry.missingPack {
            MissingPackTranslation(library: listener.modelLibrary, pair: pair, original: entry.original) {
                coordinator.completeLocalEntry(entry.id, pair: pair, text: $0)
            }
        } else if let notice = entry.translationNotice {
            Text(verbatim: notice).font(.caption).foregroundStyle(AudioTheme.secondary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        SpokenRevisionHint(notebook: coordinator.notebook, lineID: entry.id)
        TranslationCheckRow(entry: entry, warningsOnly: warningsOnly)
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
                .frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget).contentShape(Rectangle())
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
                        if listener.hasEarlierReading { Button("完整记录") { notes = listener.minutesForReview } }
                        ForEach(listener.readingParagraphs) { paragraph in
                            TranscriptParagraphView(paragraph: paragraph, onInspect: { followsLive = false }) { row in mirrorCaption(row) }
                        }
                    } else {
                        ForEach(listener.captions.filter { $0.status != .superseded }) { row in
                            mirrorCaption(row).captionCard()
                        }
                    }
                    if !listener.draft.isEmpty {
                        if !listener.draftTranslation.isEmpty {
                            Text("本机预译 · 可能修订").font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                            Text(listener.draftTranslation).captionLine()
                        }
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
            .onChange(of: listener.captions.last?.visiblePartial) { _, _ in if followsLive { proxy.scrollTo("live-bottom", anchor: .bottom) } }
            .onChange(of: listener.draft) { _, _ in if followsLive { proxy.scrollTo("live-bottom", anchor: .bottom) } }
        }
    }

    private func mirrorCaption(_ row: Caption) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let preview = row.visiblePartial {
                Text(row.partialLabel).font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                Text(preview).captionLine()
                Divider().accessibilityHidden(true)
            } else if !row.translated.isEmpty {
                Text(row.translated).captionLine()
                Divider().accessibilityHidden(true)
            }
            Text(row.original).captionLine().foregroundStyle(AudioTheme.secondary)
        }.textSelection(.enabled)
    }

    @ViewBuilder private var conversationStatus: some View {
        ListeningProgressButton(notebook: coordinator.notebook) { openNotebook = coordinator.notebook }
        if coordinator.canShowTypingFallback { Button { coordinator.showTypingFallback() } label: { Label("直接递给对方填写", systemImage: AirLiveSymbol.typeReply.rawValue) } }
        if !coordinator.message.isEmpty {
            Text(coordinator.message).font(.footnote).foregroundStyle(AudioTheme.secondary)
        }
        if let status = coordinator.translationStatus {
            Text(status).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
        }
        if coordinator.phase == .preparing {
            ModelPreparationStatus(library: listener.modelLibrary, resources: coordinator.preparationResources)
        }
        if coordinator.phase == .idle && coordinator.entries.isEmpty {
            Text("切换页面会继续收音，点「结束对话」停止。")
                .font(.caption).foregroundStyle(AudioTheme.secondary)
        }
    }

    private var controls: some View {
        VStack(spacing: AudioTheme.sectionGap) {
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
                                    (coordinator.phase == .capturing ? "结束对话" : coordinator.bufferingOpening ? "停止收音" : "取消"),
                                  symbol: coordinator.phase == .idle ? .microphone : .stop,
                                  showsQuestions: coordinator.phase == .capturing || !coordinator.entries.isEmpty,
                                  questionsEnabled: coordinator.canAct, toggle: toggleCapture, ask: ask)
            }
        }.audioDock()
    }

    private func ask(_ question: DialogueQuestion) {
        coordinator.ask(question)
    }

    private func startMessage(_ request: DialogueCoordinator.StartRequest) -> String {
        let replacement = request.replacing == nil ? "" : (coordinator.notebook.report.items.isEmpty
            ? "新对话会替换上次对话记录。" : "上次对话及线索会被清空。选择沿用可保留问题。")
        guard let remote = request.profile.connection else { return replacement }
        return replacement + "待译文字、已启用的上下文、匹配术语和翻译风格指令会发送到 \(remote.baseURL)，使用 \(remote.model)。录音与声纹留在本机。"
    }

    private func toggleCapture() {
        guard coordinator.phase == .idle else { coordinator.end(); return }
        let request = coordinator.startRequest
        if request.needsConfirmation { pendingStart = request }
        else { coordinator.start(approved: request.profile) }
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
                        Image(airLive: question.symbol).font(AudioTheme.icon)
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
