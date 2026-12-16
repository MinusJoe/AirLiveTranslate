import SwiftUI
import Translation

struct ConversationView: View {
    @EnvironmentObject private var workspace: TranslationWorkspace
    @AppStorage("conversation.suggestions") private var suggestionsEnabled = true
    @ObservedObject var listener: TranslationViewModel
    @ObservedObject var coordinator: DialogueCoordinator
    @ObservedObject private var reply: ConversationReplyModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var page: ListeningPage
    @State private var localPartnerLanguages: [AppLanguage] = []
    @State private var confirmEnroll = false
    @State private var askCache = false
    @State private var extractionOffer: MeetingConnection?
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

    init(model: TranslationViewModel, page: Binding<ListeningPage>) {
        _page = page
        listener = model
        coordinator = model.dialogue
        reply = model.dialogue.reply
    }

    var body: some View {
        Group {
            if let editor = coordinator.editor {
                DialogueEntryEditor(editor: editor, busy: reply.phase != .idle, message: reply.message,
                                    submit: { coordinator.submitEditor(editor.id, text: $0) },
                                    cancel: { coordinator.cancelEditor(editor.id) }).id(editor.id)
            } else if showingCounter && !coordinator.realtimeBusy {
                CounterDisplayView(coordinator: coordinator, returnToList: { showingCounter = false },
                                   toggleCapture: toggleCapture)
            } else {
                VStack(spacing: 0) {
                    conversationHeader.padding(.horizontal, AudioTheme.pageInset).padding(.top, 2)
                    if !typeSize.isAccessibilitySize { conversationOptions }
                    if coordinator.realtimeBusy { liveTranscript } else { transcript }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { controls }
            }
        }
        .audioPage()
        .onAppear { coordinator.open() }
        .task { localPartnerLanguages = await ModelLibrary.translationLanguages() }
        .audioSheet(item: $notes) { snapshot in
            MeetingMinutesView(minutes: snapshot, listening: listener.dialogueOwnsAudio || coordinator.realtimeBusy, savedSummary: $summary)
        }
        .audioSheet(item: $openNotebook) { notebook in
            ListeningNotebookView(notebook: notebook, scene: workspace.preferences.scene)
        }
        .audioSheet(item: $repair) { item in CaptionRepairView(selection: item, workspace: workspace) }
        .actionPrompt(item: $coordinator.pendingSend) { request in
            let detail = request.profile.connection.map {
                "「\(request.text)」及术语、风格指令\n\($0.model) · \($0.baseURL)"
            } ?? ""
            return ActionPrompt(request.title, message: detail, primary: PromptAction(request.button, .cloud) {
                coordinator.confirm(request)
            })
        }
        .actionPrompt(item: $extractionOffer) { service in
            ActionPrompt("本次结束后自动提取？", message: "将整场对话（含续聊前）的定稿原文和说话人标签发送到 " + service.baseURL + " · " + service.model,
                         primary: PromptAction("开启", .cloud) {
                if listener.modelPreferences.dialogueAssistant == service, workspace.saveHistory {
                    coordinator.automaticExtraction = service
                }
            })
        }
        .onChange(of: listener.modelPreferences.dialogueAssistant) { _, _ in
            coordinator.automaticExtraction = nil
            coordinator.archive.cancelAnalysis()
        }
        .onChange(of: workspace.saveHistory) { _, saving in
            if !saving { coordinator.automaticExtraction = nil }
        }
        .actionPrompt("缓存本次对话原声？", isPresented: $askCache,
                      message: "请先征得在场人同意。仅在内存中保留最近 3 分钟的单人片段，结束即清除。", action: "开启", icon: .microphone) {
            coordinator.setSpeechCache(true)
        }
        .actionPrompt("登记声纹？", isPresented: $confirmEnroll,
                      message: additionalSample ? "用另一种语言独自说约 5 秒。最多存 3 段，仅限本机。"
                      : "独自说约 5 秒。新声纹将替换旧样本，仅存本机钥匙串。",
                      action: "采样", icon: .voiceprint) {
            coordinator.start(enrollment: true, additional: additionalSample)
        }
        .actionPrompt("删除声纹？", isPresented: $confirmDelete, message: "下次需重新登记。",
                      action: "删除", icon: .trash, destructive: true) { coordinator.removeVoiceprint() }
    }

    private var conversationHeader: some View {
        HStack(spacing: AudioTheme.itemGap) {
            DialogueMark().frame(width: 28, height: 28)
            if typeSize < .xxLarge {
                Text(verbatim: "DuoWave").font(.title3.weight(.semibold)).lineLimit(1)
            }
            Spacer(minLength: 0)
            ListeningNotesMenu(notebook: coordinator.realtimeBusy ? listener.notebook : coordinator.notebook,
                               showQuestions: { openNotebook = coordinator.realtimeBusy ? listener.notebook : coordinator.notebook },
                               showMinutes: { notes = coordinator.realtimeBusy ? listener.minutesForReview : coordinator.minutesForReview }) {
                Image(airLive: .minutes).audioToolIcon()
            }
            if !coordinator.realtimeBusy {
                Button { showingCounter = true } label: { Image(airLive: .counter).audioToolIcon() }
                    .accessibilityLabel("柜台双向展示")
                Menu {
                    NavigationLink {
                        TranslationHistoryView(workspace: workspace, initialSection: .dialogues)
                            .toolbar(.visible, for: .navigationBar)
                    } label: { Label("对话记录", systemImage: AirLiveSymbol.records.rawValue) }
                    NavigationLink {
                        NearbyTalkView(listener: listener)
                            .toolbar(.visible, for: .navigationBar)
                    } label: { Label("双机对话", systemImage: "qrcode.viewfinder") }
                        .disabled(!coordinator.canConfigureDialogue || !listener.canConfigure)
                    if coordinator.phase == .capturing {
                        Picker("锁定说话人", selection: Binding(get: { coordinator.lockedGuest }, set: coordinator.lockSpeaker)) {
                            Text("全部说话人").tag(nil as Int?)
                            ForEach(coordinator.lockOptions, id: \.self) { index in
                                Text(VoiceParty.guest(index).label).tag(Optional(index))
                            }
                        }.pickerStyle(.menu).disabled(coordinator.lockOptions.isEmpty && coordinator.lockedGuest == nil)
                    }
                    Toggle("本次缓存原声", isOn: Binding(get: { coordinator.cacheSpeech }, set: { value in
                        if value { askCache = true } else { coordinator.setSpeechCache(false) }
                    })).disabled(!coordinator.canAct)
                    devicePicker.pickerStyle(.menu)
                    Picker("场景", selection: $workspace.preferences.scene) {
                        ForEach(TranslationScene.allCases, id: \.self) { scene in
                            Label(scene.title, systemImage: scene.symbol).tag(scene)
                        }
                    }.pickerStyle(.menu)
                    Toggle("回复建议", isOn: $suggestionsEnabled)
                    if workspace.saveHistory, let service = listener.modelPreferences.dialogueAssistant {
                        Toggle("本次结束后提取要点", isOn: Binding(get: { coordinator.automaticExtraction == service }, set: { enabled in
                            if enabled { extractionOffer = service } else { coordinator.automaticExtraction = nil }
                        })).disabled(!coordinator.canAct)
                    }
                    Menu("我的声纹", systemImage: AirLiveSymbol.voiceprint.rawValue) {
                        Button(coordinator.enrolled ? "重新登记" : "登记声音") { additionalSample = false; confirmEnroll = true }
                        if coordinator.enrolled {
                            Button("补录另一种语言") { additionalSample = true; confirmEnroll = true }
                            Button("删除声纹", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) { confirmDelete = true }
                        }
                    }.disabled(!coordinator.canConfigureDialogue)
                } label: { Image(airLive: .more).audioToolIcon() }
                    .accessibilityLabel("对话选项")
            }
        }.foregroundStyle(AudioTheme.text).buttonStyle(.plain)
    }

    private var languages: [AppLanguage] {
        listener.modelPreferences.remote(for: .dialogue) == nil ? localPartnerLanguages : AppLanguage.allCases
    }

    private var conversationOptions: some View {
        VStack(spacing: 0) {
            ListeningTabs(selection: $page)
            if !coordinator.realtimeBusy {
                TranscriptToolsRow(layout: $readingLayout) {
                    HStack(spacing: 6) {
                        NavigationLink {
                            LanguageChooser(title: "我的语言", languages: languages, selected: listener.homeLanguage) {
                                if let language = $0 { listener.selectHomeLanguage(language) }
                            }.toolbar(.visible, for: .navigationBar)
                        } label: {
                            Text(listener.homeLanguage.localizedName).frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("我的语言，" + listener.homeLanguage.localizedName)
                        Image(systemName: "arrow.left.arrow.right").foregroundStyle(AudioTheme.secondary)
                        NavigationLink {
                            LanguageChooser(title: "对方的语言", languages: languages.filter { $0 != listener.homeLanguage },
                                            selected: coordinator.automaticLanguage ? nil : coordinator.language,
                                            allowsAutomatic: true, choose: coordinator.selectLanguage)
                                .toolbar(.visible, for: .navigationBar)
                        } label: {
                            Text(coordinator.automaticLanguage && coordinator.phase == .idle ? "自动识别" : coordinator.language.localizedName)
                                .foregroundStyle(AudioTheme.accent).frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityHint("选择对方语言或自动识别")
                    }
                    .buttonStyle(.plain).transcriptToolFont(.semibold)
                    .disabled(!coordinator.canConfigureDialogue)
                } tool: {
                    HStack(spacing: 2) {
                        recognitionChoice
                        if coordinator.lockedGuest != nil {
                            Button { coordinator.lockSpeaker(nil) } label: {
                                Image(systemName: "lock.fill").frame(width: 44, height: 44)
                            }.accessibilityLabel("解除说话人锁定")
                        } else if coordinator.phase == .idle {
                            TranslationRouteMenu(services: listener.modelPreferences, tool: .dialogue,
                                                 enabled: listener.canChangeSharedModel, iconOnly: true)
                        } else if coordinator.phase == .capturing, coordinator.device == .headphones, !coordinator.guestOptions.isEmpty {
                            speakerFocusMenu
                        }
                    }
                }
            }
        }.padding(.horizontal, typeSize.isAccessibilitySize ? 0 : AudioTheme.pageInset)
    }

    private var recognitionChoice: some View {
        let current = DialogueRecognition(speed: coordinator.recognitionSpeed)
        return Menu {
            Picker("面对面识别", selection: Binding(get: { coordinator.recognitionSpeed },
                                                  set: coordinator.selectRecognitionSpeed)) {
                ForEach(InterpretationSpeed.allCases) { speed in
                    Text(speed.title).tag(speed)
                }
            }.pickerStyle(.inline)
            Text(current.hint)
        } label: {
            HStack(spacing: 4) {
                Text(current.speed.title)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.footnote.weight(.medium)).foregroundStyle(AudioTheme.accent)
            .padding(.horizontal, 9).frame(minHeight: 30)
            .glassSurface(in: Capsule(), role: .tool)
            .frame(minHeight: AudioTheme.touchTarget).contentShape(Capsule())
        }
        .disabled(!coordinator.canAct)
        .accessibilityLabel("面对面识别")
        .accessibilityValue(current.speed.title)
        .accessibilityHint(current.hint + " 从下一段发言生效。")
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
            Image(airLive: .headphoneOutput)
                .foregroundStyle(AudioTheme.accent)
                .frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                .overlay(alignment: .topTrailing) {
                    if coordinator.focusedGuest != nil {
                        Image(systemName: "checkmark.circle.fill").font(.caption2)
                            .foregroundStyle(AudioTheme.accent).padding(4)
                    }
                }
                .contentShape(Rectangle())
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
                            Text(coordinator.automaticLanguage ? "先说话，自动识别对方语言" : "轮流说话即可").font(AudioTheme.headline)
                            Text(coordinator.playbackDevice == .phone
                                 ? "手机放在中间，点喇叭播放译文。"
                                 : "对方的译音送到耳机，你的译文点按外放。")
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
                                ForEach(paragraph.rows) { entry in
                                    if paragraph.rows.count == 1 { turnActions(entry) }
                                    else { Menu(String(entry.original.prefix(24))) { turnActions(entry) } }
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

    @ViewBuilder private func turnActions(_ entry: DialogueEntry) -> some View {
        if entry.repairLine != nil {
            Button(coordinator.cachedSpeech(entry.id) == nil ? "纠错与重译" : "重新识别与纠错", systemImage: "wand.and.stars") {
                repair = coordinator.reviewSelection(entry.id)
            }.disabled(!coordinator.canAct || coordinator.pendingSpeakers[entry.id] != nil)
        }
        if let party = entry.party, case .guest(let index) = party, coordinator.phase == .capturing,
           !entry.manuallyAssigned, coordinator.lockOptions.contains(index) {
            Button(coordinator.lockedGuest == index ? "解除锁定" : "锁定" + party.label, systemImage: "person.crop.circle.badge.checkmark") {
                coordinator.lockSpeaker(coordinator.lockedGuest == index ? nil : index)
            }
        }
        Button("删除这句", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) {
            coordinator.deleteTurn(entry.id)
        }.disabled(!coordinator.canAct)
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
            turnActions(entry)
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
        DialogueSaveStatus(store: coordinator.archive)
        if !coordinator.activityNotice.isEmpty { Text(coordinator.activityNotice).font(.footnote) }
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
            Text(workspace.saveHistory ? "对话自动保存在本机，可在「记录」查看。" : "已关闭历史，本次对话不会保存。")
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
                if coordinator.undoID != nil {
                    HStack {
                        Text("已删除一句").font(.footnote)
                        Spacer()
                        Button("撤销", systemImage: "arrow.uturn.backward") { coordinator.undoDeletion() }.disabled(!coordinator.canAct)
                    }
                } else if let index = coordinator.lockedGuest {
                    Text("仅接收" + VoiceParty.guest(index).label + (coordinator.enrolled ? "和已登记的我" : " · 其他声音将忽略"))
                        .font(.footnote).foregroundStyle(AudioTheme.secondary)
                }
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

    private func toggleCapture() {
        guard coordinator.phase == .idle else { coordinator.end(); return }
        coordinator.start(approved: coordinator.textProfile)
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
