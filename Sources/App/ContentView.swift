import SwiftUI
import Translation

enum ListeningPage: Hashable {
    case listening, conversation
}

struct ListeningTabs: View {
    @Binding var selection: ListeningPage

    var body: some View {
        GlassChoiceBar("听译页面", selection: $selection, labelStyle: .subheadline, choices: [
            GlassChoice(id: .listening, title: "听译"),
            GlassChoice(id: .conversation, title: "面对面")
        ])
    }
}

private enum AirLiveSection: Hashable {
    case listen, translate, tools, models, settings
}

/// A tap starts only the selected route, even when preparation takes time.
/// The connection contains a Keychain reference, never a copied credential.
private struct ListeningStart: Equatable {
    let input: LiveAudioInput
    let mode: ListeningTiming
    let languageKey: String
    let profile: TranslationProfile
}

struct ContentView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model = TranslationViewModel.shared
    @StateObject private var updates = AppUpdates()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showUpdate = false
    @State private var showAssistant = false
    @StateObject private var workspace = TranslationWorkspace(listener: .shared)
    @State private var section = AirLiveSection.listen
    @State private var showSettings = false
    @State private var showModel = false
    @AppStorage("captions.showOriginal") private var showOriginal = true
    @AppStorage("captions.highlightInformation") private var highlightInformation = true
    @State private var showCatchUp = false
    @State private var showNotebook = false
    @State private var repair: RepairSelection?
    @State private var meetingSheet: MeetingMinutes?
    @State private var savedSummary: MeetingSummaryResult?
    @State private var askEnd = false
    @State private var pendingStart: ListeningStart?
    @State private var askSkip = false
    @State private var showConversation = false
    @State private var listeningNavigation = UUID()
    @State private var showDirection = false
    @State private var startAfterPreparation = false
    @State private var followsTranscript = true
    @AppStorage(TranscriptLayout.preferenceKey) private var readingLayout: TranscriptLayout = .article

    private var listeningContent: some View {
        VStack(spacing: 0) {
            brandBar.padding(.horizontal, AudioTheme.pageInset).padding(.top, 2)
            if !typeSize.isAccessibilitySize {
                modeAndRoute.padding(.horizontal, AudioTheme.pageInset)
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
    }

    private var listeningRoot: some View {
        NavigationStack {
            Group {
                if showConversation {
                    ConversationView(model: model, page: listeningPage)
                } else {
                    listeningContent
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showSettings) {
                SettingsView(model: model, showOriginal: $showOriginal, highlightInformation: $highlightInformation)
            }
            .navigationDestination(isPresented: $showModel) {
                ModelCenterDestination(showServices: true)
            }
            .audioSheet(isPresented: $showCatchUp) {
                CatchUpView(model: model, highlightInformation: highlightInformation,
                            requestReplay: { requestReplay($0) })
            }
            .audioSheet(isPresented: $showNotebook) {
                ListeningNotebookView(notebook: model.notebook, scene: workspace.preferences.scene)
            }
            .audioSheet(item: $repair) { item in
                CaptionRepairView(selection: item, workspace: workspace)
            }
            .audioSheet(item: $meetingSheet) { meeting in
                MeetingMinutesView(minutes: meeting, listening: model.isRunning || model.isBusy || model.dialogueOwnsAudio, savedSummary: $savedSummary)
            }
            .navigationDestination(isPresented: $showDirection) {
                LiveDirectionSettings(model: model).toolbar(.visible, for: .navigationBar)
            }
            .audioSheet(isPresented: $showUpdate) {
                NavigationStack {
                    SoftwareUpdateView(isOffer: true)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { AudioCloseButton { showUpdate = false } } }
                }
            }
            .actionPrompt("结束听译？", isPresented: $askEnd, message: "清空后无法恢复本次字幕。",
                          action: "查看纪要", icon: .minutes,
                          alternate: PromptAction("清空字幕", .trash, destructive: true) {
                savedSummary = nil
                model.end()
            }) {
                model.end(keepMinutes: true)
                meetingSheet = model.readableMinutes
            }
            .actionPrompt("跳到当前？", isPresented: $askSkip, message: "未播完的译音可稍后补听。",
                          action: "跳过", icon: .skip) { model.skipToLive() }
        }
    }

    var body: some View {
        TabView(selection: $section) {
            Tab("听译", systemImage: AirLiveSymbol.listen.rawValue, value: AirLiveSection.listen) { listeningRoot.id(listeningNavigation) }
            Tab("翻译", systemImage: AirLiveSymbol.translate.rawValue, value: AirLiveSection.translate) {
                NavigationStack { TranslationDeskView(workspace: workspace) }
            }
            Tab("工具", systemImage: AirLiveSymbol.tools.rawValue, value: AirLiveSection.tools) {
                NavigationStack { TravelToolsView(workspace: workspace) }
            }
            Tab("设置", systemImage: AirLiveSymbol.settings.rawValue, value: AirLiveSection.settings) {
                NavigationStack {
                    SettingsView(model: model, showOriginal: $showOriginal,
                                 highlightInformation: $highlightInformation)
                }
            }
        }
        .tint(AudioTheme.accent)
        .modifier(AssistantHost(presented: $showAssistant))
        .overlay(alignment: .top) { SaveFeedbackBanner() }
        .actionPrompt(item: $workspace.disclosure) { request in
            ActionPrompt("在线回译个人记忆？", message: request.detail,
                         primary: PromptAction("发送", .cloud) { workspace.resolve(true, id: request.id) },
                         onCancel: { workspace.resolve(false, id: request.id) })
        }
        .actionPromptHost()
        .environmentObject(workspace.saveFeedback)
        .environmentObject(workspace)
        .onReceive(model.dialogue.didResume) { _ in
            showConversation = true
            listeningNavigation = UUID()
            section = .listen
        }
        .onChange(of: section) { _, _ in
            workspace.stopVoice()
            workspace.cancelText()
        }
        .onChange(of: model.isBusy || model.isRunning || model.dialogueOwnsAudio || model.isReplaying) { _, occupied in
            if occupied { workspace.stopVoice() }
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
            guard canOfferUpdate, !model.modelPreferences.travelLocalOnly else { return }
            await updates.check(manual: false)
            guard !Task.isCancelled, canOfferUpdate, updates.takeAutomaticOffer() else { return }
            showUpdate = true
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.dialogue.checkpointConversation() }
            if phase == .active { model.dialogue.archive.retry() }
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
            && meetingSheet == nil && repair == nil && !showDirection && !showNotebook
            && !askEnd && !askSkip && !startAfterPreparation && !showAssistant
    }

    private var brandBar: some View {
        HStack(spacing: 8) {
            DialogueMark().frame(width: 28, height: 28)
            AppWordmark()
            Spacer(minLength: 4)
            if typeSize >= .xxLarge {
                Menu {
                    Button { showNotebook = true } label: { Label("带着问题听", systemImage: "questionmark.bubble") }
                    Button { meetingSheet = model.minutesForReview } label: { Label("会议纪要", systemImage: AirLiveSymbol.minutes.rawValue) }
                    Button { showModel = true } label: { Label("模型", systemImage: AirLiveSymbol.models.rawValue) }
                } label: { headerIcon(.more) }.accessibilityLabel("更多工具")
            } else {
                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: AudioTheme.itemGap) {
                        ListeningNotesMenu(notebook: model.notebook, showQuestions: { showNotebook = true },
                                           showMinutes: { meetingSheet = model.minutesForReview }) { headerIcon(.minutes) }
                        Button { showModel = true } label: { headerIcon(.models) }.accessibilityLabel("打开模型中心")
                    }
                }
            }
        }.foregroundStyle(AudioTheme.text).buttonStyle(.plain)
    }

    private func headerIcon(_ symbol: AirLiveSymbol) -> some View {
        Image(airLive: symbol).audioToolIcon()
    }

    private var modeAndRoute: some View {
        VStack(spacing: 0) {
            ListeningTabs(selection: listeningPage)
            TranscriptToolsRow(layout: $readingLayout) {
                Button { showDirection = true } label: {
                    HStack(spacing: 5) {
                        Text(model.isBidirectional ? model.homeLanguage.localizedName : model.sourceLabel)
                        Image(systemName: model.isBidirectional ? "arrow.left.arrow.right" : AirLiveSymbol.languageDirection.rawValue)
                            .foregroundStyle(AudioTheme.secondary)
                        Text(model.target.localizedName).foregroundStyle(AudioTheme.accent)
                        if model.canConfigure { Image(systemName: "chevron.down").font(.caption2) }
                    }
                    .transcriptToolFont(.semibold)
                    .frame(minHeight: AudioTheme.touchTarget).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!model.canConfigure)
                .accessibilityLabel("翻译方向")
                .accessibilityValue(model.direction.descriptionText)
                .accessibilityHint("暂停后可更换语种和场景")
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
                        if model.inputActive {
                            Text("当前输入 · " + model.snapshot.inputModeLabel)
                            if let reason = model.snapshot.fallbackReason { Text(reason) }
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
        Binding(get: { showConversation ? .conversation : .listening }, set: { page in
            showConversation = page == .conversation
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
                        ModelPreparationStatus(library: model.modelLibrary, resources: [.whisper(model.speechPreset)])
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
        .padding(AudioTheme.cardInset)
        .background(AudioTheme.blueWash, in: AudioTheme.cardShape)
        .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : AudioTheme.pageInset)
        .padding(.top, AudioTheme.itemGap)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AudioTheme.sectionGap) {
                    if typeSize.isAccessibilitySize {
                        modeAndRoute
                        if model.isBusy || model.state == .failed { statusNotice }
                        if !model.replayingWhileListening { dockDetails }
                    }
                    if model.captions.isEmpty && model.draft.isEmpty { emptyState }
                    else { captionEntries }
                    Color.clear.frame(height: 1).id("transcript-bottom")
                }
                .padding(.horizontal, AudioTheme.pageInset)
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
            .onChange(of: model.captions.last?.visiblePartial) { _, _ in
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
            if readingLayout == .article && model.hasEarlierReading {
                Button("完整记录") { meetingSheet = model.minutesForReview }
            }
            styleChoice
        }.font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
        if readingLayout == .article {
            ForEach(model.readingParagraphs) { paragraph in
                TranscriptParagraphView(paragraph: paragraph, onInspect: { followsTranscript = false }, accessory: { caption in
                    missingPackControl(caption)
                    SpokenRevisionHint(notebook: model.notebook, lineID: caption.id)
                    TranslationCheckRow(caption: caption, model: model, warningsOnly: true)
                }) { caption in
                    captionView(caption, latest: caption.id == model.captions.last?.id, discloseOriginal: true)
                }
                .contextMenu {
                    if let caption = paragraph.rows.first(where: { model.hasOriginal($0) }) ?? paragraph.rows.first(where: { model.canReplay($0) }) {
                        LivePlaybackMenu(model: model, caption: caption)
                    }
                    let editable = paragraph.rows.filter { $0.repairLine != nil }
                    if !editable.isEmpty {
                        Menu("纠错与重译", systemImage: "wand.and.stars") {
                            ForEach(editable) { row in
                                Button(String(row.original.prefix(32))) { repair = model.reviewSelection(row.id) }
                            }
                        }
                    }
                    let removable = paragraph.rows.filter { model.canDeleteCaption($0) }
                    if !removable.isEmpty {
                        Menu("删除单句", systemImage: "trash") {
                            ForEach(removable) { row in
                                Button(String(row.original.prefix(32)), role: .destructive) { model.deleteCaption(row.id) }
                            }
                        }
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

    private var styleChoice: some View {
        Menu {
            ListeningTimingControls(model: model)
        } label: {
            HStack(spacing: 5) {
                Text(model.listeningTiming.title)
                if model.canConfigure { Image(systemName: "chevron.down").font(.caption2) }
            }
            .font(.footnote.weight(.medium)).foregroundStyle(AudioTheme.accent)
            .padding(.horizontal, 12).frame(minHeight: 32)
            .glassSurface(in: Capsule(), role: .tool)
            .frame(minHeight: AudioTheme.touchTarget).contentShape(Capsule())
        }
        .disabled(!model.canConfigure)
        .accessibilityLabel("翻译时机").accessibilityValue(model.listeningTiming.title)
        .accessibilityHint(model.listeningTiming.hint)
    }

    private var emptyTitle: String {
        if model.inputActive { return "正在听" }
        if model.state == .paused { return "听译已暂停" }
        if model.isBusy { return model.state.rawValue }
        if model.state == .failed { return "请检查听译设置" }
        return "准备听译"
    }

    private var emptyState: some View {
        VStack(spacing: AudioTheme.itemGap) {
            if model.liveInput == .appPlayback {
                Image(airLive: .appAudio).font(.largeTitle).foregroundStyle(AudioTheme.accent)
                    .frame(height: 56).accessibilityHidden(true)
            } else if !typeSize.isAccessibilitySize { ListeningWave() }
            Text(emptyTitle)
                .font(AudioTheme.headline).foregroundStyle(AudioTheme.text)
            if let hint = emptyStateHint { Text(hint).font(.footnote).foregroundStyle(AudioTheme.secondary) }
            if let remote = model.liveConnection {
                Label("文字翻译 · " + remote.model, systemImage: AirLiveSymbol.cloud.rawValue)
                    .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityValue(remote.baseURL)
            }
            if model.canConfigure {
                styleChoice.padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, AudioTheme.pageInset).padding(.vertical, 20).frame(maxWidth: .infinity)
    }

    private var emptyStateHint: String? {
        guard model.state != .paused && model.state != .failed else { return nil }
        if model.liveInput == .appPlayback {
            return model.inputActive
                ? "切到播放器。受限内容可能没有字幕。"
                : "戴上耳机，确认共享后切到播放器。"
        }
        if model.inputActive { return "等待对方说话…" }
        return model.isBidirectional ? model.direction.descriptionText : nil
    }

    private func captionView(_ caption: Caption, latest: Bool, discloseOriginal: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if latest || discloseOriginal || caption.status != .complete || model.hasOriginal(caption) {
                HStack(spacing: 6) {
                    AdaptiveRow {
                        if let detected = caption.detectedLanguage {
                            Text(detected == caption.targetLanguage ? detected.name : detected.name + " → " + caption.targetLanguage.name).foregroundStyle(AudioTheme.secondary)
                        }
                        HStack(spacing: 4) {
                            if latest { Image(airLive: .speaking).foregroundStyle(AudioTheme.accent) }
                            Text(caption.visiblePartial == nil ? caption.status.rawValue : caption.partialLabel)
                                .foregroundStyle(latest ? AudioTheme.accent : AudioTheme.secondary)
                        }
                    }.font(AudioTheme.meta)
                    Spacer(minLength: 0)
                    LiveReplayButton(model: model, caption: caption) { repair = model.reviewSelection(caption.id) }
                }
            } else if let detected = caption.detectedLanguage {
                Text(detected == caption.targetLanguage ? detected.name : detected.name + " → " + caption.targetLanguage.name).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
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
                .accessibilityHint(model.isRunning ? "只用耳机回听，收音与字幕继续" : "使用这条译文原有的语言播放")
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
            if let match = caption.personalMatch {
                if match.isExact {
                    if match.replacement != nil {
                        DisclosureGroup(match.label) {
                            Text("识别原文 · " + match.query).font(.footnote).textSelection(.enabled)
                        }.font(.caption).foregroundStyle(AudioTheme.secondary)
                    } else {
                        Text(match.label).font(.caption).foregroundStyle(AudioTheme.secondary)
                    }
                } else if !caption.isProvisional, caption.repairLine != nil {
                    PersonalMemorySuggestionView(match: match) { entry in
                        model.adoptMemory(match, entry: entry, for: caption.id)
                    }
                }
            }
            if caption.missingPack != nil {
                missingPackControl(caption)
            } else if let note = caption.note, !note.isEmpty {
                Text(note).font(.caption).foregroundStyle(AudioTheme.accent)
            }
            SpokenRevisionHint(notebook: model.notebook, lineID: caption.id)
            TranslationCheckRow(caption: caption, model: model)
        }
        .contextMenu {
            LivePlaybackMenu(model: model, caption: caption)
            if model.canDeleteCaption(caption) {
                Button("删除这句", systemImage: "trash", role: .destructive) { model.deleteCaption(caption.id) }
            }
            if caption.repairLine != nil {
                Button("纠错与重译", systemImage: "wand.and.stars") { repair = model.reviewSelection(caption.id) }
            }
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
        HighlightedCaptionText(text: caption.visiblePartial ?? (caption.displaysOriginalAsPrimary ? caption.original : (caption.translated.isEmpty ? "正在组织译文…" : caption.translated)),
                               enabled: highlightInformation && !caption.translated.isEmpty)
            .equatable()
            .captionLine()
            .foregroundStyle(AudioTheme.text)
    }

    private var hasStatus: Bool {
        model.state != .idle || model.isReplaying || model.dialogueOwnsAudio
            || !model.unheardCaptions.isEmpty || model.pendingSpeechCount > 2
    }

    private var sessionTime: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let seconds = Int(model.listeningDuration)
            Text(verbatim: String(format: "%02d:%02d", seconds / 60, seconds % 60))
                .monospacedDigit().accessibilityLabel("已听译 \(seconds / 60) 分 \(seconds % 60) 秒")
        }
    }

    @ViewBuilder private var statusLabel: some View {
        if model.isRunning, let notice = model.providerNotice {
            Text(notice + " · 仍在收音").foregroundStyle(AudioTheme.accent)
        } else if model.isRunning && model.liveInput == .appPlayback {
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                Text(model.waitingForPlaybackSound(at: tick.date) ? "等待可捕获的播放声音" : "正在听译 App 音频")
            }
        } else if model.isRunning {
            HStack(spacing: 5) {
                Text("正在听译")
                Text("·").accessibilityHidden(true)
                sessionTime
            }
        } else {
            Text(model.dialogueOwnsAudio ? "面对面对话使用中" : model.isReplaying ? "重播译文 · 收音已暂停" : model.state.rawValue)
        }
    }

    @ViewBuilder private var statusActions: some View {
        if !model.unheardCaptions.isEmpty {
            Button { showCatchUp = true } label: {
                Text("补听 \(model.unheardCaptions.count)").frame(minHeight: AudioTheme.touchTarget)
            }.accessibilityLabel("补听 \(model.unheardCaptions.count) 段")
        }
        if model.isRunning && model.pendingSpeechCount > 2 {
            Button { askSkip = true } label: {
                Text("跳到当前").frame(minHeight: AudioTheme.touchTarget)
            }.accessibilityHint("播报速度会根据积压情况自动调整")
        }
        if model.listeningWithoutHeadphones {
            AudioRoutePicker().frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                .accessibilityLabel("选择耳机输出")
        }
        ListeningProgressButton(notebook: model.notebook) { showNotebook = true }
    }

    @ViewBuilder private var dockDetails: some View {
        if model.inputActive, model.liveInput == .microphone, let notice = model.inputHint ?? model.snapshot.fallbackReason {
            Button { showSettings = true } label: {
                Label(notice, systemImage: AirLiveSymbol.notice.rawValue).font(.caption).multilineTextAlignment(.leading)
            }.accessibilityHint("查看听译设置")
        }
        if hasStatus {
            let label = HStack(spacing: 7) {
                if model.inputActive {
                    let level = model.inputLevel.isFinite ? Double(min(1, max(0, model.inputLevel))) : 0
                    Image(airLive: .listen).font(AudioTheme.icon).foregroundStyle(AudioTheme.accent)
                        .opacity(reduceMotion ? 1 : 0.6 + 0.4 * level).accessibilityHidden(true)
                } else {
                    Circle().fill(model.isReplaying ? AudioTheme.accent : AudioTheme.secondary)
                        .frame(width: 7, height: 7).accessibilityHidden(true)
                }
                statusLabel
            }.foregroundStyle(AudioTheme.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AudioTheme.itemGap) {
                    label.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    HStack(spacing: AudioTheme.itemGap) { statusActions }.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    label
                    AdaptiveRow { statusActions }
                }
            }
            .font(.footnote.weight(.medium)).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        } else {
            ListeningProgressButton(notebook: model.notebook) { showNotebook = true }
        }
        if !model.isRunning && !model.replayMessage.isEmpty {
            Text(model.replayMessage).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var controls: some View {
        VStack(spacing: AudioTheme.statusGap) {
            if model.removedCaptionID != nil {
                HStack {
                    Text("已删除一句").font(.footnote)
                    Spacer()
                    Button("撤销", systemImage: "arrow.uturn.backward") { model.undoDeleteCaption() }
                }
            }
            VStack(spacing: 4) {
                if let notice = model.replayNotice, model.isRunning {
                    Text(notice).font(.footnote).foregroundStyle(AudioTheme.secondary)
                }
                if model.replayingWhileListening {
                    AdaptiveRow {
                        Label("听译中 · " + model.replayMessage, systemImage: AirLiveSymbol.headphoneOutput.rawValue)
                            .font(.footnote).foregroundStyle(AudioTheme.accent)
                        Button("回到实时") { model.stopReplay() }
                            .font(.footnote.weight(.semibold)).frame(minHeight: 44)
                            .accessibilityHint("停止回听，继续播放近期译音")
                    }
                } else if !typeSize.isAccessibilitySize { dockDetails }
            }
            HStack(spacing: 12) {
                Button {
                    if model.dialogueOwnsAudio {
                        showConversation = true
                    } else if model.isRunning || model.isBusy {
                        startAfterPreparation = false
                        model.stop()
                    } else if model.isReplaying {
                        model.stopReplay()
                    } else { requestStart() }
                } label: {
                    AudioActionLabel(title: primaryTitle, symbol: primarySymbol)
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
        .audioDock()
    }

    private var primarySymbol: AirLiveSymbol {
        if model.dialogueOwnsAudio { return .conversation }
        if model.isRunning || model.isBusy { return .pause }
        if model.isReplaying { return .stop }
        return model.state == .paused ? .start : .listen
    }

    private var primaryTitle: String {
        if model.dialogueOwnsAudio { return "返回面对面对话" }
        if model.isReplaying && !model.isRunning { return "停止重播" }
        let action = "听译"
        if model.switchingLiveRoute { return "暂停" + action }
        if model.state == .buffering { return "暂停收音" }
        if model.isBusy { return "取消准备" }
        if model.isRunning { return "暂停" + action }
        return (model.state == .paused ? "继续" : "开始") + action
    }

    private var currentStart: ListeningStart {
        ListeningStart(input: model.liveInput, mode: model.listeningTiming,
                       languageKey: model.languageKey, profile: model.liveProfile)
    }

    private func requestStart() {
        let request = currentStart
        pendingStart = request
        model.stopReplay()
        guard model.source != model.target else { showSettings = true; return }
        if model.resourcesReady { pendingStart = nil; model.start(approved: request.profile) }
        else {
            startAfterPreparation = true
            model.requestPreparation()
        }
    }

    private func requestReplay(_ id: UUID?) {
        guard !model.isBusy else { return }
        startAfterPreparation = false
        if let id, model.isReplaying && model.replayingCaptionID == id { model.stopReplay() }
        else if let id { model.replayCaption(id) }
        else { model.replayUnheard() }
    }

    private func continueAfterPreparationIfReady() {
        guard startAfterPreparation, model.state == .idle else { return }
        startAfterPreparation = false
        guard let request = pendingStart, request == currentStart else { pendingStart = nil; return }
        guard model.resourcesReady else { pendingStart = nil; return }
        pendingStart = nil
        model.start(approved: request.profile)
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
        let requestID = library.manualRequestID
        Color.clear.allowsHitTesting(false)
            .translationTask(library.translationRequest) { session in
                if let requestID { await library.installRequestedPair(session, requestID: requestID) }
            }
    }
}
