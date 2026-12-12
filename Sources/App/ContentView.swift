import SwiftUI
import Translation

private enum ListeningPage: Hashable {
    case live, simultaneous, conversation
}

private enum AirLiveSection: Hashable {
    case listen, translate, records, models
}

struct ContentView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var model = TranslationViewModel.shared
    @StateObject private var updates = AppUpdates()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showUpdate = false
    @StateObject private var workspace = TranslationWorkspace(listener: .shared)
    @State private var section = AirLiveSection.listen
    @State private var showSettings = false
    @AppStorage("captions.showOriginal") private var showOriginal = true
    @AppStorage("captions.highlightInformation") private var highlightInformation = true
    @State private var showCatchUp = false
    @State private var meetingSheet: MeetingMinutes?
    @State private var savedSummary: MeetingSummaryResult?
    @State private var askEnd = false
    @State private var askReplay = false
    @State private var pendingReplayID: UUID?
    @State private var askAwareness = false
    @State private var askSkip = false
    @State private var showConversation = false
    @State private var pendingMode: InterpretationMode?
    @State private var startAfterPreparation = false
    @State private var followsTranscript = true
    @AppStorage(TranscriptLayout.preferenceKey) private var readingLayout: TranscriptLayout = .article

    private var listeningRoot: some View {
        NavigationStack {
            VStack(spacing: 0) {
                brandBar.padding(.horizontal, 18).padding(.top, 2)
                if !typeSize.isAccessibilitySize {
                    modeAndRoute.padding(.horizontal, 20)
                    if model.isBusy || model.state == .failed { statusNotice }
                }
                if !typeSize.isAccessibilitySize && model.captions.isEmpty && model.draft.isEmpty {
                    ScrollView { emptyState }
                        .defaultScrollAnchor(.center, for: .alignment)
                        .frame(maxWidth: .infinity)
                } else { transcript }
            }
            .audioPage()
            .safeAreaInset(edge: .bottom, spacing: 0) { controls }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showSettings) {
                SettingsView(model: model, showOriginal: $showOriginal, highlightInformation: $highlightInformation)
            }
            .sheet(isPresented: $showCatchUp, onDismiss: { model.stopReplay() }) {
                CatchUpView(model: model, highlightInformation: highlightInformation,
                            requestReplay: { performReplay($0) })
            }
            .sheet(item: $meetingSheet) { meeting in
                MeetingMinutesView(minutes: meeting, listening: model.isRunning || model.isBusy || model.dialogueOwnsAudio, savedSummary: $savedSummary)
            }
            .sheet(isPresented: $showConversation) {
                ConversationView(model: model)
            }
            .confirmationDialog("暂停当前操作并切换模式？", isPresented: Binding(
                get: { pendingMode != nil }, set: { if !$0 { pendingMode = nil } }
            ), titleVisibility: .visible, presenting: pendingMode) { mode in
                Button("暂停并切换到" + mode.title) {
                    guard !model.dialogueOwnsAudio else { return }
                    startAfterPreparation = false
                    model.stop()
                    model.selectInterpretationMode(mode)
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showUpdate) {
                NavigationStack {
                    SoftwareUpdateView(isOffer: true)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { showUpdate = false } } }
                }
            }
            .confirmationDialog("结束这次听译？", isPresented: $askEnd, titleVisibility: .visible) {
                Button("结束并查看会议纪要") {
                    model.end(keepMinutes: true)
                    meetingSheet = model.readableMinutes
                }
                Button("结束并清空", role: .destructive) { savedSummary = nil; model.end() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("纪要收录已定稿内容。需要留存时，请在纪要页导出。")
            }
            .confirmationDialog("暂停" + model.interpretationMode.title + "并重播这句？", isPresented: $askReplay, titleVisibility: .visible) {
                Button("暂停并重播") { performReplay(pendingReplayID) }
                Button("取消", role: .cancel) { pendingReplayID = nil }
            } message: {
                Text("重播只播放已有译文，收音会暂停。结束后由你手动继续听译。")
            }
            .confirmationDialog(model.liveInput == .appPlayback ? "使用自定义服务翻译播放内容？" : "开始前，请让周围参与者知晓正在进行语音翻译。", isPresented: $askAwareness, titleVisibility: .visible) {
                Button(model.liveInput == .appPlayback ? "继续" : "已告知，开始听译") {
                    if model.liveInput == .microphone { model.awarenessConfirmed = true }
                    begin()
                }
                Button("取消", role: .cancel) {}
            } message: {
                if let remote = model.modelPreferences.remote(for: .live) {
                    Text("录音与声纹留在本机。识别出的待译文字、启用的最近两句上下文和匹配术语会发到 \(remote.baseURL)，使用 \(remote.model)。")
                } else {
                    Text("语音识别和翻译在本机进行。已定稿的文字可以导出为会议纪要。")
                }
            }
            .confirmationDialog("跳到当前讲话？", isPresented: $askSkip, titleVisibility: .visible) {
                Button("跳到当前") { model.skipToLive() }
                Button("继续按顺序听", role: .cancel) {}
            } message: {
                Text("停止当前及等待中的旧译音，相关字幕会标记未播完。")
            }
        }
    }

    var body: some View {
        TabView(selection: $section) {
            Tab("听译", systemImage: "waveform", value: AirLiveSection.listen) { listeningRoot }
            Tab("翻译", systemImage: "character.bubble", value: AirLiveSection.translate) {
                NavigationStack { TranslationDeskView(workspace: workspace) }
            }
            Tab("记录", systemImage: "clock", value: AirLiveSection.records) {
                NavigationStack { TranslationHistoryView(workspace: workspace) }
            }
            Tab("模型", systemImage: AirLiveSymbol.models.rawValue, value: AirLiveSection.models) {
                NavigationStack { ModelCenterDestination() }
            }
        }
        .tint(AudioTheme.accent)
        .environmentObject(workspace)
        .livePlaybackConfirmation(model)
        .onChange(of: section) { _, _ in
            workspace.stopVoice()
            workspace.cancelText()
        }
        .onChange(of: model.isBusy || model.isRunning || model.dialogueOwnsAudio || model.isReplaying) { _, occupied in
            if occupied { workspace.stopVoice() }
        }
        .alert(item: $workspace.disclosure) { prompt in
            Alert(title: Text("使用自定义服务翻译？"),
                  message: Text("本次任务的文字、匹配的术语和已开启的上下文将发送到 \(prompt.connection.baseURL)，使用 \(prompt.connection.model)。图片、文件和录音留在本机。"),
                  primaryButton: .default(Text("允许本次")) { workspace.resolve(true, id: prompt.id) },
                  secondaryButton: .cancel { workspace.resolve(false, id: prompt.id) })
        }
        .environmentObject(model.modelPreferences)
        .environmentObject(model)
        .environmentObject(updates)
        .background { GroupTranslationPreparation(coordinator: model.dialogue) }
        .background { LibraryTranslationPreparation(library: model.modelLibrary) }
        .translationTask(model.translationConfiguration) { session in
            await model.prepareResources(using: session)
        }
        .task { await model.refreshVariants() }
        .task(id: canOfferUpdate) {
            guard canOfferUpdate else { return }
            await updates.check(manual: false)
            guard !Task.isCancelled, canOfferUpdate, updates.takeAutomaticOffer() else { return }
            showUpdate = true
        }
        .onChange(of: model.resourcesReady) { _, ready in
            if ready { continueAfterPreparationIfReady() }
        }
        .onChange(of: model.state) { _, state in
            if state == .idle && model.captions.isEmpty { followsTranscript = true }
            if state == .failed || state == .paused { startAfterPreparation = false }
            else if state == .idle { continueAfterPreparationIfReady() }
            if state == .buffering, savedSummary?.meetingID != model.readableMinutes.id { savedSummary = nil }
        }
    }

    private var canOfferUpdate: Bool {
        scenePhase == .active && model.canConfigure && (model.state == .idle || model.state == .paused)
            && section == .listen && !showSettings && !showCatchUp && !showConversation && !showUpdate
            && meetingSheet == nil && pendingMode == nil && !askEnd && !askReplay && !askAwareness && !askSkip && !startAfterPreparation
    }

    private var brandBar: some View {
        HStack(spacing: 8) {
            DialogueMark().frame(width: 28, height: 28)
            Text(verbatim: "DuoWave").font(.title3.weight(.semibold)).fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 4)
            if typeSize >= .xxLarge {
                Menu {
                    Button { meetingSheet = model.readableMinutes } label: { Label("会议纪要", systemImage: AirLiveSymbol.minutes.rawValue) }
                    Button { showSettings = true } label: { Label("设置", systemImage: AirLiveSymbol.settings.rawValue) }
                } label: { headerIcon(.more) }.accessibilityLabel("更多工具")
            } else {
                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: 7) {
                        Button { meetingSheet = model.readableMinutes } label: { headerIcon(.minutes) }
                            .accessibilityLabel("会议纪要")
                        Button { showSettings = true } label: { headerIcon(.settings) }.accessibilityLabel("打开设置")
                    }
                }
            }
        }.foregroundStyle(AudioTheme.text).buttonStyle(.plain)
    }

    private func headerIcon(_ symbol: AirLiveSymbol) -> some View {
        Image(airLive: symbol).font(.subheadline.weight(.medium)).frame(width: 36, height: 36)
            .glassSurface(in: Circle(), role: .tool)
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private var modeAndRoute: some View {
        VStack(spacing: 0) {
            GlassChoiceBar("听译页面", selection: listeningPage, labelStyle: .subheadline, choices: [
                GlassChoice(id: .live, title: "实时听译"),
                GlassChoice(id: .simultaneous, title: "同声传译"),
                GlassChoice(id: .conversation, title: "面对面对话")
            ])
            TranscriptToolsRow(layout: $readingLayout) {
                HStack(spacing: 6) {
                    Text(model.sourceLabel)
                    Image(airLive: .languageDirection).foregroundStyle(AudioTheme.secondary)
                    Text(model.target.name)
                }.transcriptToolFont(.semibold)
            } tool: {
                if model.liveInput == .appPlayback {
                    Label("App 音频", systemImage: AirLiveSymbol.appAudio.rawValue)
                        .transcriptToolFont().foregroundStyle(AudioTheme.secondary)
                } else {
                    Menu {
                        if model.inputActive { Text(model.microphoneLabel) }
                        Picker("识别麦克风", selection: Binding(get: { model.captureSource }, set: model.selectMicrophone)) {
                            ForEach(CaptureSource.allCases) { Text($0.name).tag($0) }
                        }
                    } label: {
                        microphoneRouteIcons
                    }
                    .disabled(!model.canSelectMicrophone)
                    .accessibilityLabel("识别麦克风")
                    .accessibilityValue(model.switchingLiveRoute ? "正在切换音频设备" : model.microphoneLabel)
                    .accessibilityHint("选择收音方式")
                }
            }.padding(.horizontal, 2)
        }
        .padding(.vertical, 2)
    }

    private var listeningPage: Binding<ListeningPage> {
        Binding(get: {
            if showConversation { return .conversation }
            return model.interpretationMode == .simultaneous ? .simultaneous : .live
        }, set: { page in
            if page == .conversation { showConversation = true; return }
            let mode: InterpretationMode = page == .simultaneous ? .simultaneous : .live
            guard mode != model.interpretationMode else { return }
            if model.dialogueOwnsAudio { showConversation = true }
            else if model.canConfigure { model.selectInterpretationMode(mode) }
            else { pendingMode = mode }
        })
    }

    private var microphoneRouteIcons: some View {
        let input = (model.inputActive ? model.snapshot.microphone : nil) ?? model.captureSource
        let symbol: AirLiveSymbol
        switch input {
        case .phone: symbol = .phoneInput
        case .headset: symbol = .earbudInput
        case .automatic: symbol = .microphone
        }
        return HStack(spacing: 6) {
            if model.switchingLiveRoute {
                Image(airLive: .changingRoute)
            } else {
                Image(airLive: symbol)
                if model.inputActive, model.snapshot.microphone != nil {
                    Image(airLive: model.snapshot.output.isHeadphones ? .headphoneOutput : .captions)
                }
            }
        }
        .transcriptToolFont(.medium).imageScale(.medium)
        .foregroundStyle(AudioTheme.accent)
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }

    private var statusNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            if model.isBusy { ProgressView().controlSize(.small) }
            else { Image(airLive: .notice).foregroundStyle(AudioTheme.accent) }
            VStack(alignment: .leading, spacing: 6) {
                Text(model.message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                if model.state == .preparing || (model.state == .failed && !model.preparationResources.isEmpty) {
                    ModelPreparationStatus(library: model.modelLibrary, resources: model.preparationResources)
                } else if model.resourcesReady && !model.switchingLiveRoute && (model.state == .starting || model.state == .buffering) {
                    if model.automaticSource {
                        ModelPreparationStatus(library: model.modelLibrary, resources: [.worldSpeech])
                    } else {
                        Label("本次听译模型已就绪", systemImage: AirLiveSymbol.ready.rawValue)
                            .font(.caption).foregroundStyle(AudioTheme.secondary)
                    }
                }
                if model.state == .failed {
                    Button("查看设置") { showSettings = true }.font(.caption)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(AudioTheme.blueWash, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 22)
        .padding(.top, 10)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if typeSize.isAccessibilitySize {
                        modeAndRoute
                        if model.isBusy || model.state == .failed { statusNotice }
                        dockDetails
                    }
                    if model.captions.isEmpty && model.draft.isEmpty { emptyState }
                    else { captionEntries }
                    Color.clear.frame(height: 1).id("transcript-bottom")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
            }
            .trackTranscriptScroll(following: $followsTranscript, hasContent: !model.captions.isEmpty, proxy: proxy, bottom: "transcript-bottom")
            .onChange(of: model.captions.last?.id) { _, id in
                if id == nil { followsTranscript = true }
                else if followsTranscript { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
            }
            .onChange(of: model.captions.last?.translated) { _, _ in
                if followsTranscript { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
            }
            .onChange(of: model.draftTranslation) { _, text in
                if followsTranscript && !text.isEmpty { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var captionEntries: some View {
        AdaptiveRow {
            Text(readingLayout == .article ? "听译正文" : "实时字幕").font(.headline).foregroundStyle(AudioTheme.text)
            if readingLayout == .cards {
                Text(model.listeningWithoutHeadphones ? "连接耳机可补听" : "轻点译文重播")
            } else if model.hasEarlierReading {
                Button("完整记录") { meetingSheet = model.readableMinutes }
            }
        }.font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
        if readingLayout == .article {
            ForEach(model.readingParagraphs) { paragraph in
                TranscriptParagraphView(paragraph: paragraph, onInspect: { followsTranscript = false }, accessory: missingPackControl) { caption in
                    captionView(caption, latest: caption.id == model.captions.last?.id, discloseOriginal: true)
                }
                .contextMenu {
                    if let caption = paragraph.rows.first(where: { model.hasOriginal($0) }) ?? paragraph.rows.first(where: { model.canReplay($0) }) {
                        LivePlaybackMenu(model: model, caption: caption)
                    }
                    ForEach(paragraph.rows.filter { !$0.translated.isEmpty && !$0.isProvisional }) { row in
                        favoriteButton(row)
                    }
                }
            }
        } else {
            ForEach(model.captions) { caption in
                captionView(caption, latest: caption.id == model.captions.last?.id)
                    .captionCard(emphasized: caption.id == model.captions.last?.id).id(caption.id)
            }
        }
        if !model.draft.isEmpty {
            let draft = VStack(alignment: .leading, spacing: 6) {
                Text(model.draftTranslation.isEmpty ? "识别中 · 文字可能修订" : "预译 · 可能修订")
                    .font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                if !model.draftTranslation.isEmpty {
                    Text(model.draftTranslation).captionLine().foregroundStyle(AudioTheme.text)
                }
                if showOriginal {
                    Text(model.draft).captionLine().foregroundStyle(model.draftTranslation.isEmpty ? AudioTheme.text : AudioTheme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if readingLayout == .article { draft } else { draft.captionCard() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(airLive: model.liveInput == .appPlayback ? .appAudio : .captions)
                .font(.system(size: 32, weight: .medium)).foregroundStyle(AudioTheme.accent)
                .frame(width: 68, height: 56).accessibilityHidden(true)
            Text(model.inputActive ? "正在听" : (model.interpretationMode == .simultaneous ? "准备同传" : "准备听译"))
                .font(AudioTheme.headline).foregroundStyle(AudioTheme.text)
            Text(emptyStateHint)
                .font(.subheadline).foregroundStyle(AudioTheme.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 22).padding(.vertical, 20).frame(maxWidth: .infinity)
    }

    private var emptyStateHint: String {
        if model.liveInput == .appPlayback {
            return model.inputActive
                ? "切到其他 App 播放讲话。有声却没有字幕时，播放器可能限制了捕获。"
                : "戴上耳机开始听译，确认系统共享后切到播放器。"
        }
        if model.interpretationMode == .simultaneous { return "对方继续讲话时，已稳定的分句会先翻译。戴上耳机即可收听。" }
        return model.inputActive ? "对方开口后，字幕会出现在这里。" : "点开始听译。连接耳机可同时收听译文。"
    }

    private func captionView(_ caption: Caption, latest: Bool, discloseOriginal: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if latest || caption.status != .complete || model.hasOriginal(caption) {
                HStack(spacing: 6) {
                    AdaptiveRow {
                        if let detected = caption.detectedLanguage {
                            Text(detected.name).foregroundStyle(AudioTheme.secondary)
                        }
                        HStack(spacing: 4) {
                            if latest { Image(airLive: .speaking).foregroundStyle(AudioTheme.accent) }
                            Text(caption.status.rawValue).foregroundStyle(latest ? AudioTheme.accent : AudioTheme.secondary)
                        }
                    }.font(AudioTheme.meta)
                    Spacer(minLength: 0)
                    LiveReplayButton(model: model, caption: caption)
                }
            } else if let detected = caption.detectedLanguage {
                Text(detected.name).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
            }
            if model.canReplay(caption) && !model.listeningWithoutHeadphones {
                Button { requestReplay(caption.id) } label: {
                    translatedText(caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isBusy)
                .accessibilityLabel(model.replayingCaptionID == caption.id && model.isReplaying
                                    ? "停止重播" : "重播译文：\(caption.translated)")
                .accessibilityHint(model.isRunning ? "会先询问是否暂停" + model.interpretationMode.title : "使用这条译文原有的语言播放")
            } else {
                translatedText(caption).textSelection(.enabled)
            }
            if (showOriginal || discloseOriginal) && !caption.displaysOriginalAsPrimary {
                Divider().accessibilityHidden(true)
                HighlightedCaptionText(text: caption.original, enabled: highlightInformation)
                    .equatable().captionLine().foregroundStyle(AudioTheme.secondary).textSelection(.enabled)
            }
            if caption.replayStatus != .never {
                Label(caption.replayStatus.rawValue,
                      systemImage: model.replayingCaptionID == caption.id ? AirLiveSymbol.speaker.rawValue : AirLiveSymbol.replay.rawValue)
                    .font(.caption).foregroundStyle(AudioTheme.accent)
            }
            if caption.isProvisional {
                Text("提前译出 · 可能修订").font(.caption).foregroundStyle(AudioTheme.accent)
            }
            if caption.missingPack != nil {
                missingPackControl(caption)
            } else if let note = caption.note, !note.isEmpty {
                Text(note).font(.caption).foregroundStyle(AudioTheme.accent)
            }
        }
        .contextMenu {
            LivePlaybackMenu(model: model, caption: caption)
            if !caption.translated.isEmpty && !caption.isProvisional && caption.status != .superseded { favoriteButton(caption) }
        }
    }

    private func favoriteButton(_ caption: Caption) -> some View {
        Button {
            workspace.record(caption.original, translated: caption.translated, kind: .caption,
                             detected: caption.detectedLanguage ?? caption.sourceLanguage,
                             destination: caption.targetLanguage, favorite: true)
        } label: { Label("收藏 " + String(caption.translated.prefix(14)), systemImage: "star") }
    }

    @ViewBuilder private func missingPackControl(_ caption: Caption) -> some View {
        if let pair = caption.missingPack {
            MissingPackTranslation(library: model.modelLibrary, pair: pair, original: caption.original) {
                model.completeLocalCaption(caption.id, pair: pair, text: $0)
            }
        }
    }

    private func translatedText(_ caption: Caption) -> some View {
        HighlightedCaptionText(text: caption.displaysOriginalAsPrimary ? caption.original : (caption.translated.isEmpty ? "正在组织译文…" : caption.translated),
                               enabled: highlightInformation && !caption.translated.isEmpty)
            .equatable()
            .captionLine()
            .foregroundStyle(AudioTheme.text)
    }

    @ViewBuilder private var dockDetails: some View {
        if model.pendingSpeechCount > 2 || !model.unheardCaptions.isEmpty {
            AdaptiveRow {
                Text(model.unheardCaptions.isEmpty ? "译音正在追赶" : "待补听 \(model.unheardCaptions.count) 段")
                    .font(.caption).foregroundStyle(.secondary)
                if !model.unheardCaptions.isEmpty {
                    Button { showCatchUp = true } label: { Text("补听").font(.caption).frame(minHeight: 44) }
                }
                if model.isRunning && model.pendingSpeechCount > 2 {
                    Button { askSkip = true } label: { Text("跳到当前").font(.caption).frame(minHeight: 44) }
                }
            }
        }
        HStack(spacing: 7) {
            Circle().fill(model.inputActive || model.isReplaying ? AudioTheme.accent : AudioTheme.secondary)
                .frame(width: 7, height: 7)
            if model.isRunning && model.liveInput == .appPlayback {
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    Text(model.waitingForPlaybackSound(at: tick.date) ? "等待可捕获的播放声音" : "正在听译 App 音频")
                }
            } else {
                Text(model.dialogueOwnsAudio ? "面对面对话使用中" : model.isReplaying ? "重播译文 · 收音已暂停" : model.isRunning ? "正在" + model.interpretationMode.title : model.state.rawValue)
            }
            if model.listeningWithoutHeadphones {
                AudioRoutePicker().frame(width: 44, height: 44).accessibilityLabel("选择耳机输出")
            }
        }
        .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
        if !model.isRunning && !model.replayMessage.isEmpty {
            Text(model.replayMessage).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if !typeSize.isAccessibilitySize { dockDetails }
            HStack(spacing: 12) {
                Button {
                    if model.dialogueOwnsAudio {
                        showConversation = true
                    } else if model.isReplaying {
                        model.stopReplay()
                    } else if model.isRunning || model.isBusy {
                        startAfterPreparation = false
                        model.stop()
                    } else if (model.liveInput == .microphone && !model.awarenessConfirmed) || model.modelPreferences.remote(for: .live) != nil {
                        askAwareness = true
                    } else { begin() }
                } label: {
                    AudioActionLabel(title: primaryTitle, symbol: model.dialogueOwnsAudio ? .conversation : model.isReplaying ? .stop : model.isRunning || model.isBusy ? .pause : .start,
                             level: model.inputLevel, listening: model.inputActive)
                }
                .buttonStyle(.plain)
                if !model.dialogueOwnsAudio && (model.isRunning || model.isBusy || model.isReplaying || !model.captions.isEmpty) {
                    Button {
                        startAfterPreparation = false
                        if model.readableMinutes.lines.isEmpty { savedSummary = nil; model.end() }
                        else { askEnd = true }
                    } label: {
                        Text("结束").font(.subheadline)
                            .frame(minWidth: 48, minHeight: AudioTheme.actionHeight)
                            .padding(.horizontal, 3)
                            .glassSurface(in: Capsule(), role: .tool)
                            .foregroundStyle(AudioTheme.text)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 6)
        .padding(.top, 4)
    }

    private var primaryTitle: String {
        if model.dialogueOwnsAudio { return "返回面对面对话" }
        if model.isReplaying { return "停止重播" }
        let action = model.interpretationMode == .simultaneous ? "同传" : "听译"
        if model.switchingLiveRoute { return "暂停" + action }
        if model.state == .buffering { return "暂停收音" }
        if model.isBusy { return "取消准备" }
        if model.isRunning { return "暂停" + action }
        return (model.state == .paused ? "继续" : "开始") + action
    }

    private func begin() {
        model.stopReplay()
        guard model.source != model.target else { showSettings = true; return }
        if model.resourcesReady { model.start() }
        else {
            startAfterPreparation = true
            model.requestPreparation()
        }
    }

    private func requestReplay(_ id: UUID) {
        guard !model.isBusy else { return }
        if model.isReplaying && model.replayingCaptionID == id {
            model.stopReplay()
        } else if model.isRunning {
            pendingReplayID = id
            askReplay = true
        } else { performReplay(id) }
    }

    private func performReplay(_ id: UUID?) {
        startAfterPreparation = false
        if let id { model.replayCaption(id) }
        else { model.replayUnheard() }
        pendingReplayID = nil
    }

    private func continueAfterPreparationIfReady() {
        guard startAfterPreparation, model.resourcesReady, model.state == .idle else { return }
        startAfterPreparation = false
        model.start()
    }
}

private struct GroupTranslationPreparation: View {
    @ObservedObject var coordinator: DialogueCoordinator
    var body: some View {
        Color.clear.allowsHitTesting(false)
            .translationTask(coordinator.configuration) { session in await coordinator.prepare(using: session) }
    }
}

private struct LibraryTranslationPreparation: View {
    @ObservedObject var library: ModelLibrary
    var body: some View {
        Color.clear.allowsHitTesting(false)
            .translationTask(library.translationRequest) { session in await library.installRequestedPair(session) }
    }
}
