import SwiftUI
import Translation

struct ConversationView: View {
    @ObservedObject var listener: TranslationViewModel
    @ObservedObject var coordinator: DialogueCoordinator
    @ObservedObject private var reply: ConversationReplyModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    @State private var confirmStart = false
    @State private var confirmEnroll = false
    @State private var additionalSample = false
    @State private var confirmDelete = false
    @State private var notes: MeetingMinutes?
    @State private var summary: MeetingSummaryResult?
    @State private var showingCounter = false
    @State private var followsGroup = true
    @State private var followsLive = true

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
                        Button { notes = coordinator.minutes } label: { Image(airLive: .minutes) }
                            .accessibilityLabel("对话记录与导出")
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
        .sheet(item: $notes) { snapshot in
            MeetingMinutesView(minutes: snapshot, listening: listener.dialogueOwnsAudio || coordinator.realtimeBusy, savedSummary: $summary)
        }
        .interactiveDismissDisabled(coordinator.editor != nil)
        .confirmationDialog("开始连续听译？", isPresented: $confirmStart, titleVisibility: .visible) {
            Button("已告知在场人员，开始") { coordinator.start() }
        } message: {
            Text("请先告知所有参与者。返回其他页面后仍会收音，直到点「结束对话」。新对话会替换上次对话记录。")
            if let remote = listener.modelPreferences.remote(for: .dialogue) {
                Text("识别出的待译文字会发送到 \(remote.baseURL)，使用 \(remote.model)。录音与声纹留在本机。")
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
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
            layout {
                Picker("对方的语言", selection: Binding(get: { coordinator.language }, set: coordinator.selectLanguage)) {
                    ForEach(AppLanguage.allCases.filter { $0 != .chinese }) { Text($0.name).tag($0) }
                }.disabled(!coordinator.canConfigureDialogue)
                if !typeSize.isAccessibilitySize { Spacer() }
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
                        .font(.subheadline).frame(minHeight: 44)
                }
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
                            Image(airLive: .participants).font(.largeTitle).foregroundStyle(AudioTheme.accent)
                            Text("中文 ⇄ \(coordinator.language.name)").font(AudioTheme.headline)
                            Text(coordinator.device == .phone
                                 ? "把手机放在你们之间。双方译文显示在这里，点喇叭就能用手机播放。"
                                 : "你说的话点喇叭才会外放，对方的中文译音自动送到耳机。")
                                .font(.subheadline).foregroundStyle(AudioTheme.secondary)
                        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 34)
                    }
                    ForEach(coordinator.entries) { entry in
                        VStack(alignment: .leading, spacing: 7) {
                            AdaptiveRow {
                                DialogueSpeakerLabel(entry: entry, coordinator: coordinator)
                                if entry.kind == .typed { Text("手动填写") }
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
                                if let destination = entry.playback(in: coordinator.device) {
                                    playbackButton(entry, destination: destination)
                                }
                            }
                            if !entry.translated.isEmpty && entry.translated != entry.original {
                                Divider().accessibilityHidden(true)
                                Text(entry.original).captionLine().foregroundStyle(AudioTheme.secondary).textSelection(.enabled)
                            }
                        }
                        .captionCard(emphasized: entry.id == coordinator.entries.last?.id)
                        if entry.id == latestPartner, let question = coordinator.amountQuestion {
                            Button { coordinator.ask(question) } label: {
                                Label(question.label, systemImage: AirLiveSymbol.followUp.rawValue).frame(minHeight: 44)
                            }.disabled(!coordinator.canAct)
                        }
                    }
                    conversationStatus
                    if typeSize.isAccessibilitySize { followUpButtons }
                    Color.clear.frame(height: 1).id("group-bottom")
                }.padding(.horizontal, 20).padding(.vertical, 10)
            }
            .trackTranscriptScroll(following: $followsGroup)
            .onChange(of: coordinator.entries.last?.id) { _, id in
                if id == nil { followsGroup = true }
                else if followsGroup { proxy.scrollTo("group-bottom", anchor: .bottom) }
            }
            .onAppear { if followsGroup && !coordinator.entries.isEmpty { proxy.scrollTo("group-bottom", anchor: .bottom) } }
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
                    Text("实时听译 · \(listener.source.name) → \(listener.target.name)")
                        .font(.headline)
                    Text("实时听译正在使用音频。停止后可以开始面对面对话。")
                        .font(.footnote).foregroundStyle(AudioTheme.secondary)
                    ForEach(listener.captions.filter { $0.status != .superseded }) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            if !row.translated.isEmpty {
                                Text(row.translated).captionLine()
                                Divider().accessibilityHidden(true)
                            }
                            Text(row.original).captionLine().foregroundStyle(AudioTheme.secondary)
                        }.textSelection(.enabled).captionCard()
                    }
                    if !listener.draft.isEmpty { Text(listener.draft).captionLine().foregroundStyle(AudioTheme.secondary).captionCard() }
                    Color.clear.frame(height: 1).id("live-bottom")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .onAppear {
                if followsLive && !listener.captions.isEmpty { proxy.scrollTo("live-bottom", anchor: .bottom) }
            }
            .trackTranscriptScroll(following: $followsLive)
            .onChange(of: listener.captions.last?.translated) { _, _ in if followsLive { proxy.scrollTo("live-bottom", anchor: .bottom) } }
            .onChange(of: listener.draft) { _, _ in if followsLive { proxy.scrollTo("live-bottom", anchor: .bottom) } }
        }
    }

    @ViewBuilder private var followUpButtons: some View {
        if coordinator.phase == .capturing || !coordinator.entries.isEmpty {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) { questionChoices }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { questionChoices }
                }.scrollIndicators(.hidden)
            }
        }
    }

    private var questionChoices: some View {
        ForEach(DialogueQuestion.allCases) { question in
            Button { coordinator.ask(question) } label: { Text(question.label).frame(minHeight: 44) }
                .buttonStyle(.glass).disabled(!coordinator.canAct)
        }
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
        VStack(alignment: .leading, spacing: 9) {
            if coordinator.realtimeBusy {
                Button { listener.stop(reason: "实时听译已手动停止。") } label: {
                    AudioActionLabel(title: "停止实时听译", symbol: .stop)
                }.buttonStyle(.plain)
            } else {
                if !typeSize.isAccessibilitySize { followUpButtons }
                Button(action: toggleCapture) {
                    AudioActionLabel(title: coordinator.phase == .idle ? "开始连续对话" :
                                        (coordinator.phase == .capturing ? "结束对话" : "取消"),
                                     symbol: coordinator.phase == .idle ? .microphone : .stop)
                }.buttonStyle(.plain)
            }
        }.padding(.horizontal, 20).padding(.vertical, 8)
    }

    private func toggleCapture() {
        if coordinator.phase == .idle {
            if coordinator.entries.isEmpty && !showingCounter && listener.modelPreferences.remote(for: .dialogue) == nil {
                coordinator.start()
            } else { confirmStart = true }
        } else { coordinator.end() }
    }
}
