import AVKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: TranslationViewModel
    @Binding var showOriginal: Bool
    @Binding var highlightInformation: Bool
    @AppStorage(CaptionSize.key) private var captionPoints = CaptionSize.standard
    @Environment(\.airLiveTypeface) private var typeface
    @AppStorage(AssistantHost.enabledKey) private var assistantEnabled = true

    var body: some View {
        List {
            Section {
                NavigationLink { LiveDirectionSettings(model: model) } label: {
                    LabeledContent("翻译方向", value: model.isBidirectional
                                   ? model.homeLanguage.localizedName + " ⇄ " + model.target.localizedName
                                   : model.sourceLabel + " → " + model.target.localizedName)
                }.disabled(!model.canConfigure)
                if LiveAudioInput.supportsAppPlayback {
                    Picker("听译来源", selection: $model.liveInput) {
                        Text("周围讲话").tag(LiveAudioInput.microphone)
                        Text("其他 App 播放声音").tag(LiveAudioInput.appPlayback)
                    }.disabled(!model.canConfigure)
                }
                NavigationLink { ListeningReplaySettings(model: model) } label: {
                    LabeledContent("听译与回听", value: model.listeningTiming.title)
                }
            } header: { AudioSectionTitle("听译") } footer: {
                if !model.canConfigure { Text("暂停后可修改。") }
            }.surfaceRow()
            Section {
                NavigationLink {
                    TypographySettings(pair: model.languagePair, showOriginal: showOriginal, highlight: highlightInformation)
                } label: {
                    LabeledContent("字体与字号", value: "\(typeface.name) · \(captionPoints) pt")
                }
                Toggle("显示原文", isOn: $showOriginal)
            } header: { AudioSectionTitle("字幕") }
            .surfaceRow()
            Section {
                Toggle(isOn: $assistantEnabled) {
                    Label { Text("AI 助手悬浮球") } icon: { AssistantGlyph() }
                }
                AssistantIconPicker()
                if model.liveInput == .microphone && (model.inputActive || model.captureSource == .headset) {
                    NavigationLink { ListeningDeviceStatus(model: model) } label: {
                        LabeledContent("收音状态", value: model.inputActive ? model.snapshot.inputModeLabel : "检查设备")
                    }
                }
                NavigationLink("更多设置") {
                    AdvancedListeningSettings(model: model, highlightInformation: $highlightInformation)
                }
                NavigationLink("软件更新") { SoftwareUpdateView() }
            }.surfaceRow()
        }
        .settingsList()
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

private struct AssistantIconPicker: View {
    @AppStorage(AssistantIcon.key) private var stored = AssistantIcon.standard.rawValue
    private var selection: AssistantIcon { AssistantIcon.resolve(stored) }
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        DisclosureGroup {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8),
                                    count: typeSize.isAccessibilitySize ? 1 : 2),
                      spacing: 8) {
                ForEach(AssistantIcon.allCases, id: \.self) { icon in
                    let selected = selection == icon
                    Button { stored = icon.rawValue } label: {
                        VStack(spacing: 6) {
                            icon.glyph(size: 32)
                            Text(icon.title).font(.caption.weight(.medium))
                                .foregroundStyle(selected ? AudioTheme.accent : AudioTheme.text)
                        }
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(selected ? AudioTheme.blueWash : Color.clear, in: AudioTheme.cardShape)
                        .overlay(alignment: .topTrailing) {
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 13)).foregroundStyle(AudioTheme.accent)
                                    .padding(5).accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(icon.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(.vertical, 8)
        } label: {
            LabeledContent("助手图标", value: selection.title)
        }
    }
}

struct ListeningTimingControls: View {
    @ObservedObject var model: TranslationViewModel
    var inSettings = false

    private var timing: some View {
        Picker("翻译时机", selection: Binding(get: { model.listeningTiming }, set: model.selectTiming)) {
            ForEach(ListeningTiming.allCases) { timing in Text(timing.title).tag(timing) }
        }
    }

    var body: some View {
        if inSettings { timing.pickerStyle(.segmented) }
        else { timing }
        if model.listeningTiming == .clause {
            Picker("翻译响应", selection: Binding(get: { model.interpretationSpeed }, set: model.selectInterpretationSpeed)) {
                ForEach(InterpretationSpeed.allCases) { speed in Text(speed.responseTitle).tag(speed) }
            }
        }
    }
}

private struct ListeningReplaySettings: View {
    @ObservedObject var model: TranslationViewModel
    @State private var askCapture = false
    @State private var askClear = false

    private var explanation: String {
        switch model.playbackStrategy {
        case .complete: return "逐句播报。积压超过约 90 秒后可补听。"
        case .catchUp: return "积压时自动精简译音，字幕和重播保留全文。"
        case .concise:
            if model.briefingService == nil {
                return "未启用在线翻译，将播放完整译文。"
            }
            return "开启后将译文发给当前听译模型精简，可能额外计费。超时或涉及关键信息时播全文。"
        }
    }

    private var originalHint: String {
        if model.liveInput != .microphone { return "切换到「周围讲话」后可启用原声缓存。" }
        if model.originalReplayEnabled { return "暂停后仍可回听。结束会话、清空字幕或关闭缓存会清除原声。" }
        if !model.canConfigure { return "暂停听译后可以开启本次会话的原声缓存。" }
        return "开启后，从 App 手动开始的麦克风听译可回听最近 3 分钟原声。"
    }

    var body: some View {
        List {
            Section {
                ListeningTimingControls(model: model, inSettings: true)
                    .disabled(!model.canConfigure)
                Picker("识别精度", selection: Binding(get: { model.recognitionQuality }, set: model.selectRecognitionQuality)) {
                    ForEach(ListeningQuality.allCases) { Text($0.title).tag($0) }
                }.disabled(!model.canConfigure)
                if model.liveInput == .microphone {
                    Picker("环境降噪", selection: Binding(get: { model.noiseFilter }, set: model.selectNoiseFilter)) {
                        ForEach(ListeningNoise.allCases) { Text($0.title).tag($0) }
                    }.disabled(!model.canConfigure)
                }
            } header: { AudioSectionTitle("识别与翻译") } footer: {
                Text(model.canConfigure ? model.listeningTiming.hint : "暂停后可修改。")
                if model.liveInput == .microphone && model.noiseFilter == .strong {
                    Text("远处或轻声讲话容易漏听时，改用标准。")
                }
            }.surfaceRow()
            InterpretationTranslationSettings(model: model, services: model.modelPreferences)
            ListeningAssistSection().disabled(!model.canConfigure)
            Section {
                Picker("播报策略", selection: $model.playbackStrategy) {
                    ForEach(SimultaneousPlayback.allCases) { strategy in
                        Text(strategy.title).tag(strategy)
                    }
                }.disabled(!model.canConfigure)
                if model.playbackStrategy == .concise, let service = model.briefingService {
                    Toggle("在线精简 · " + service.model, isOn: Binding(
                        get: { model.permittedBriefingService == service },
                        set: model.permitCurrentBriefing
                    )).disabled(!model.canConfigure)
                }
                if model.playbackStrategy != .complete {
                    Toggle("播报跟随语速", isOn: $model.adaptiveRateEnabled).disabled(!model.canConfigure)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("播报速度")
                    Slider(value: $model.speakingRate, in: 0.35...0.6).accessibilityLabel("基础播报速度")
                }.disabled(!model.canConfigure)
            } header: { AudioSectionTitle("播报") } footer: { Text(explanation) }
            .surfaceRow()
            Section {
                Toggle("本次会话缓存原声", isOn: Binding(
                    get: { model.originalReplayEnabled },
                    set: { if $0 { askCapture = true } else { askClear = true } }
                ))
                .disabled(!model.originalReplayEnabled && (!model.canConfigure || model.liveInput != .microphone))
                if model.originalReplayEnabled {
                    Button("关闭并清空原声", role: .destructive) { askClear = true }
                }
            } header: { AudioSectionTitle("原声回听") } footer: { Text(originalHint) }
            .surfaceRow()
            Section {
                Picker("回听倍速", selection: $model.replaySpeed) {
                    ForEach(ReplaySpeed.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(model.isReplaying)
            } header: { AudioSectionTitle("回听倍速") } footer: {
                Text("仅影响耳机回听和补听。听译中回听会继续收音和翻译，结束后自动接回近期译音。")
            }.surfaceRow()
        }
        .settingsList()
        .navigationTitle("听译与回听").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .actionPrompt("缓存原声？", isPresented: $askCapture,
                      message: "请先征得在场人同意。仅本次手动听译，锁屏后继续。最近 3 分钟留在内存，不写入文件或上传。",
                      action: "已获同意并开启", icon: .confirm) {
            model.setOriginalReplayEnabled(true)
        }
        .actionPrompt("关闭原声缓存？", isPresented: $askClear, message: "清空原声，保留字幕和译文。",
                      action: "清空", icon: .trash, destructive: true) {
            model.setOriginalReplayEnabled(false)
        }
    }
}

private struct AdvancedListeningSettings: View {
    @ObservedObject var model: TranslationViewModel
    @Binding var highlightInformation: Bool

    var body: some View {
        List {
            Section {
                if model.liveInput == .microphone {
                    Picker("识别麦克风", selection: Binding(get: { model.captureSource }, set: model.selectMicrophone)) {
                        ForEach(CaptureSource.allCases) { Text($0.name).tag($0) }
                    }.disabled(!model.canSelectMicrophone)
                    if model.captureSource != .phone {
                        Toggle("耳机弱声增强", isOn: $model.enhanceHeadset).disabled(!model.canConfigure)
                        Text(model.captureSource == .headset
                             ? "仅限支持远场的耳机。不可用时停止收音。"
                             : "优先耳机收音。耳机麦克风不可用时改用 iPhone。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.automaticSource {
                    NavigationLink {
                        LiveRecognitionSettings(model: model)
                    } label: { LabeledContent("识别模型", value: model.speechPreset.label) }
                } else if model.availableVariants.isEmpty {
                    LabeledContent("识别地区", value: "暂无可选地区")
                } else {
                    NavigationLink { SpeechRegionChooser(model: model) } label: {
                        LabeledContent("识别地区", value: model.sourceVariant.name)
                    }.disabled(!model.canConfigure)
                }
                Toggle("口音与语境复核", isOn: $model.accentAssist).disabled(!model.canConfigure)
                Button(model.resourcesReady ? "重新检查语言资源" : "准备离线语言") { model.requestPreparation() }
                    .disabled(!model.canConfigure)
                if model.state == .preparing || model.state == .failed {
                    Text(model.message).font(.footnote).foregroundStyle(AudioTheme.secondary)
                    ModelPreparationStatus(library: model.modelLibrary, resources: model.preparationResources)
                } else if model.resourcesReady {
                    Label("模型已就绪", systemImage: AirLiveSymbol.ready.rawValue).font(.footnote)
                }
            } header: { AudioSectionTitle("识别") }.surfaceRow()
            Section {
                Picker("播放耳侧", selection: $model.outputSide) {
                    Text("双耳").tag(OutputSide.both)
                    if model.snapshot.output.supportsSingleEar || model.outputSide == .left { Text("左耳").tag(OutputSide.left) }
                    if model.snapshot.output.supportsSingleEar || model.outputSide == .right { Text("右耳").tag(OutputSide.right) }
                }.disabled(!model.canConfigure)
            } header: { AudioSectionTitle("耳机") }.surfaceRow()
            Section {
                Toggle("关键信息高亮与核对", isOn: $highlightInformation)
                NavigationLink("汇率与单位换算") { ConversionSettingsView() }
            } header: { AudioSectionTitle("字幕") }.surfaceRow()
            Section {
                Picker("锁屏与灵动岛", selection: Binding(get: { model.lockScreenCaptions }, set: model.selectLockDisplay)) {
                    ForEach(LockScreenCaptions.allCases) { mode in Text(mode.title).tag(mode) }
                }
                if !model.activityNotice.isEmpty {
                    Text(model.activityNotice).font(.footnote).foregroundStyle(AudioTheme.secondary)
                }
            } footer: {
                Text("听译和面对面共用此设置。默认仅显示状态，展开灵动岛可查看详情。锁屏字幕可能被他人看到。")
            }.surfaceRow()
            Section {
                NavigationLink("设备状态") { ListeningDeviceStatus(model: model) }
                NavigationLink("听译诊断") { ListeningPerformance(model: model) }
                NavigationLink("控制中心听译") { ListeningControlStatus(model: model) }
            }.surfaceRow()
        }
        .settingsList().navigationTitle("更多设置").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task { await model.refreshVariants() }
    }
}

struct ListeningDeviceStatus: View {
    @ObservedObject var model: TranslationViewModel
    @Environment(\.scenePhase) private var scene
    @State private var confirmProbe = false

    var body: some View {
        List {
            Section {
                HStack {
                    Button("检查音频设备") { model.checkAudio() }.disabled(!model.canConfigure)
                    Spacer()
                    AudioRoutePicker().frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget).accessibilityLabel("选择系统音频输出")
                }
                if model.liveInput == .microphone {
                    if let seconds = model.probeSeconds {
                        Button(seconds == 0 ? "取消连接" : "停止远场测试 · \(seconds) 秒") { model.cancelProbe() }
                    } else {
                        Button("测试耳机远场 · 10 秒") { confirmProbe = true }.disabled(!model.canConfigure)
                    }
                }
            }.surfaceRow()
            Section {
                if model.liveInput == .microphone {
                    LabeledContent("麦克风权限", value: model.microphonePermission)
                    ListeningMicrophoneDetails(model: model)
                }
                LabeledContent("输入", value: model.snapshot.inputName)
                LabeledContent("输出", value: model.snapshot.outputName)
                LabeledContent(model.automaticSource ? "最近识别语种" : "实际识别地区", value: model.actualLocaleIdentifier)
                Text(model.probeSeconds != nil ? "远场测试中" : (model.inputActive ? "当前会话" : "上次检测结果，当前未收音"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(model.snapshot.detail).font(.caption).foregroundStyle(.secondary)
                Text(model.message).font(.footnote)
                if model.inputActive || model.probeSeconds != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        let waiting = model.waitingForPlaybackSound(at: tick.date)
                        ProgressView(value: waiting ? 0 : Double(model.inputLevel)) {
                            Text(waiting ? "等待可捕获的播放声音" : "输入电平").font(.caption)
                        }
                    }
                }
                LabeledContent("等待翻译", value: "\(model.pendingCount) 段")
                ListeningPipelineDetails(model: model)
                LabeledContent("等待播报", value: "\(model.pendingSpeechCount) 段")
                LabeledContent("累计未播报", value: "\(model.skippedAudioCount) 段")
                if model.listeningTiming == .clause {
                    let metrics = model.latestMetrics
                    let previews = model.automaticSource ? "识别预览 \(metrics.automaticPreviews) 次 · " : ""
                    Text("\(previews)本机预译 \(metrics.localDraftsShown) 次 · 提前提交 \(metrics.earlyClauses) 段").font(.caption)
                }
                if let first = model.latestMetrics.firstInterpretation {
                    Text("首段结束到译文：约 \(first.captionSeconds, specifier: "%.2f") 秒").font(.caption)
                    if let seconds = first.playbackSeconds {
                        Text("同一段结束到译音排队：约 \(seconds, specifier: "%.2f") 秒（不含耳机传输）").font(.caption)
                    }
                }
                if let seconds = model.latestMetrics.recognitionLagSeconds {
                    Text("识别落后收音 \(seconds, specifier: "%.2f") 秒").font(.caption)
                }
                if let seconds = model.latestMetrics.commitLagSeconds {
                    Text("分句提交约 \(seconds, specifier: "%.2f") 秒").font(.caption)
                }
                if let seconds = model.latestMetrics.translationSeconds {
                    Text("翻译用时 \(seconds, specifier: "%.2f") 秒").font(.caption)
                }
                if let seconds = model.latestMetrics.playbackQueueSeconds {
                    Text("播报排队 \(seconds, specifier: "%.2f") 秒").font(.caption)
                }
                if let seconds = model.latestMetrics.firstBufferScheduledSeconds {
                    Text("提交到首块音频排队：\(seconds, specifier: "%.2f") 秒").font(.caption)
                }
            } header: { AudioSectionTitle("设备与处理状态") }.surfaceRow()
        }
        .settingsList().navigationTitle("设备状态").navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.cancelProbe() }
        .onChange(of: scene) { _, phase in if phase == .background { model.cancelProbe() } }
        .actionPrompt("测试耳机收音？", isPresented: $confirmProbe,
                      message: "戴好双耳，手机放远，在面前播放英文。仅测 10 秒耳机电平，不保留录音。",
                      action: "测试", icon: .headphoneOutput) { model.checkHeadsetSignal() }
        .toolbar(.visible, for: .navigationBar)
    }
}

private struct ListeningPerformance: View {
    @ObservedObject var model: TranslationViewModel

    private func time(_ label: String, _ seconds: Double?) -> some View {
        LabeledContent(label) {
            if let seconds { Text("\(seconds * 1000, specifier: "%.0f") ms").monospacedDigit() }
            else { Text("—") }
        }
    }

    var body: some View {
        let metrics = model.latestMetrics
        let history = metrics.latency
        List {
            Section {
                if let sample = history.latest {
                    time("语音结束到分句提交", sample.commit - sample.endpoint)
                    time("等待翻译", sample.began - sample.commit)
                    time("模型首字", sample.firstToken.map { $0 - sample.began })
                    time("完整翻译", sample.final.map { $0 - sample.began })
                    time("语音结束到译文", sample.final.map { $0 - sample.endpoint })
                    time("语音结束到首段译音排队", sample.audio.map { $0 - sample.endpoint })
                } else { Text("听译后显示耗时").foregroundStyle(.secondary) }
            } header: { AudioSectionTitle("最近一段") } footer: {
                Text("从识别标记的语音结束时刻估算。译音统计到音频排队，不含耳机传输。")
            }.surfaceRow()
            Section {
                time("译文中位数", history.percentile(0.5, audio: false))
                time("译文 P90", history.percentile(0.9, audio: false))
                time("译音中位数", history.percentile(0.5, audio: true))
                time("译音 P90", history.percentile(0.9, audio: true))
            } header: { AudioSectionTitle("近期耗时") } footer: {
                Text("最近 60 段中，已出译文 \(history.samples.filter { $0.final != nil }.count) 段，已排队译音 \(history.samples.filter { $0.audio != nil }.count) 段。P90 表示九成样本在此时间内完成。")
            }.surfaceRow()
            Section {
                LabeledContent("增量预译", value: "\(metrics.incrementalDrafts) 次")
                LabeledContent("流式预播", value: "\(metrics.streamedLeads) 段")
                LabeledContent("模型语义分段", value: "\(metrics.modelBreaks) 次")
                if model.liveInput == .microphone {
                    LabeledContent("人声检测", value: metrics.voiceDetector)
                    LabeledContent("过滤环境声", value: "\(metrics.rejectedNoise) 段")
                }
                LabeledContent("语境修正", value: "\(metrics.accentCorrections) 段")
                if model.automaticSource {
                    LabeledContent("语种切换待确认", value: "\(metrics.heldLanguageChanges) 次")
                    LabeledContent("语音二次复核", value: "\(metrics.reviewedWindows) 段")
                }
                LabeledContent("待译 / 待播", value: "\(model.pendingCount) / \(model.pendingSpeechCount)")
            } header: { AudioSectionTitle("处理统计") }.surfaceRow()
        }
        .settingsList().navigationTitle("听译诊断").navigationBarTitleDisplayMode(.inline)
    }
}

private extension View {
    func settingsList() -> some View {
        audioList().font(.subheadline)
            .environment(\.defaultMinListRowHeight, 44)
    }
}

private struct TypographySettings: View {
    @AppStorage(AirLiveTypeface.key) private var typeface = AirLiveTypeface.standard
    let pair: LiveLanguagePair
    let showOriginal: Bool
    let highlight: Bool

    var body: some View {
        List {
            Section {
                Picker("全局字体", selection: $typeface) {
                    ForEach(AirLiveTypeface.allCases) { font in Text(font.name).fontDesign(font.design).tag(font) }
                }
            }.surfaceRow()
            Section {
                CaptionSizeControl(pair: pair, showOriginal: showOriginal, highlight: highlight)
            } header: { AudioSectionTitle("字幕预览") }.surfaceRow()
        }
        .settingsList().navigationTitle("字体与字号").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

private struct CaptionSizeControl: View {
    @AppStorage(CaptionSize.key) private var captionPoints = CaptionSize.standard

    let pair: LiveLanguagePair
    let showOriginal: Bool
    let highlight: Bool

    private func sample(_ language: AppLanguage) -> String {
        switch language {
        case .chinese: return "请在上午 9:00 前还车。"
        case .english: return "Please return the car by 9:00 AM."
        case .japanese: return "午前9:00までに車を返してください。"
        case .korean: return "오전 9:00까지 차를 반납해 주세요."
        default: return language.nativeName + " · 09:00"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Stepper(value: $captionPoints, in: CaptionSize.range) {
                AdaptiveRow {
                    Text("字幕字号")
                    Text("\(captionPoints) pt").monospacedDigit().foregroundStyle(AudioTheme.secondary)
                }
            }
            .accessibilityLabel("字幕字号")
            .accessibilityValue("\(captionPoints) 点")

            VStack(alignment: .leading, spacing: 8) {
                HighlightedCaptionText(text: sample(pair.target), enabled: highlight).captionLine()
                if showOriginal {
                    Divider().accessibilityHidden(true)
                    HighlightedCaptionText(text: sample(pair.source), enabled: highlight)
                        .captionLine().foregroundStyle(AudioTheme.secondary)
                }
            }
            .captionCard()
            .accessibilityElement(children: .combine)
        }
        .padding(.vertical, 4)
    }
}

struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor(AudioTheme.accent)
        view.activeTintColor = UIColor(AudioTheme.accent)
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
