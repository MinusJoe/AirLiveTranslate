import AVKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: TranslationViewModel
    @Binding var showOriginal: Bool
    @Binding var highlightInformation: Bool
    @AppStorage(CaptionSize.key) private var captionPoints = CaptionSize.standard
    @Environment(\.airLiveTypeface) private var typeface

    var body: some View {
        List {
            Section {
                NavigationLink { LiveDirectionSettings(model: model) } label: {
                    LabeledContent("翻译方向", value: model.sourceLabel + " → " + model.target.name)
                }.disabled(!model.canConfigure)
                if LiveAudioInput.supportsAppPlayback {
                    Picker("听译来源", selection: $model.liveInput) {
                        Text("周围讲话").tag(LiveAudioInput.microphone)
                        Text("其他 App 播放声音").tag(LiveAudioInput.appPlayback)
                    }.disabled(!model.canConfigure)
                }
            } header: { AudioSectionTitle("听译") } footer: {
                if !model.canConfigure { Text("暂停当前操作后可更改听译设置。") }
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
                NavigationLink("同传与回听") { ListeningReplaySettings(model: model) }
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

private struct ListeningReplaySettings: View {
    @ObservedObject var model: TranslationViewModel
    @State private var askCapture = false
    @State private var askClear = false

    private var explanation: String {
        switch model.playbackStrategy {
        case .complete: return "按设定语速尽量逐句播完。最多积压约 90 秒，超出时保留字幕供补听。"
        case .catchUp: return "积压时略过部分停顿词和完全重复的陈述。开启「播报跟随语速」后可适度加速。"
        case .concise:
            if !LivePlaybackBriefing.supports(model.target) {
                return "当前本机 AI 或目标语言不可用，将播放完整译文。"
            }
            return "本机 AI 从多句译文中选取重点句。涉及金额、时间或否定时优先保留全文。短句、超时或识别不稳时播完整译文。字幕和回听始终保留全文。"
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
                Picker("同传模式", selection: Binding(get: { model.interpretationSpeed }, set: model.selectInterpretationSpeed)) {
                    ForEach(InterpretationSpeed.allCases) { speed in Text(speed.title).tag(speed) }
                }.pickerStyle(.segmented).disabled(!model.canConfigure)
            } header: { AudioSectionTitle("同传模式") } footer: {
                switch model.interpretationSpeed {
                case .fast: Text("优先跟上快语速，更早显示和播报稳定分句。后续可能修订。")
                case .balanced: Text("兼顾响应和分句完整度，适合日常交流。")
                case .accurate: Text("等更多上下文再确认分句，适合会议和专业内容。等待时间可能更长。")
                }
                if !model.canConfigure { Text("暂停后可切换，仅影响同声传译。") }
            }.surfaceRow()
            InterpretationTranslationSettings(model: model, services: model.modelPreferences)
            Section {
                Picker("播报策略", selection: $model.playbackStrategy) {
                    ForEach(SimultaneousPlayback.allCases) { strategy in
                        Text(strategy.rawValue).tag(strategy)
                    }
                }.disabled(!model.canConfigure)
                if model.playbackStrategy != .complete {
                    Toggle("播报跟随语速", isOn: $model.adaptiveRateEnabled).disabled(!model.canConfigure)
                }
            } header: { AudioSectionTitle("同声传译") } footer: { Text(explanation) }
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
        .navigationTitle("同传与回听").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .confirmationDialog("启用本次会话原声缓存？", isPresented: $askCapture, titleVisibility: .visible) {
            Button("已获得同意，启用缓存") { model.setOriginalReplayEnabled(true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请先获得在场参与者同意。从 App 手动启动的麦克风听译会在内存中循环保留最近 3 分钟的声音，锁屏后继续。原声不写入文件、不上传。控制中心和快捷指令启动时不缓存。")
        }
        .confirmationDialog("关闭并清空原声？", isPresented: $askClear, titleVisibility: .visible) {
            Button("关闭并清空", role: .destructive) { model.setOriginalReplayEnabled(false) }
            Button("取消", role: .cancel) {}
        } message: { Text("已缓存的原声将不可恢复。字幕和译文会保留。") }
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
                             ? "需要系统实际开启远场。耳机不可用时停止收音，不会切回手机。"
                             : "先试耳机远场，再试普通耳机收音。只有自动模式才会退回手机。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.automaticSource {
                    NavigationLink {
                        LiveRecognitionSettings(model: model)
                    } label: { LabeledContent("识别模型", value: model.speechPreset.label) }
                    Toggle("口音增强复核", isOn: $model.accentAssist).disabled(!model.canConfigure)
                } else if model.availableVariants.isEmpty {
                    LabeledContent("识别地区", value: "暂无可选地区")
                } else {
                    NavigationLink { SpeechRegionChooser(model: model) } label: {
                        LabeledContent("识别地区", value: model.sourceVariant.name)
                    }.disabled(!model.canConfigure)
                }
                if model.interpretationMode == .simultaneous {
                    NavigationLink { ListeningReplaySettings(model: model) } label: {
                        LabeledContent("同声传译", value: model.playbackStrategy.rawValue)
                    }
                } else {
                    Toggle("快速响应", isOn: $model.lowLatencyEnabled).disabled(!model.canConfigure)
                }
                Button(model.resourcesReady ? "重新检查语言资源" : "准备离线语言") { model.requestPreparation() }
                    .disabled(!model.canConfigure)
                if model.state == .preparing || model.state == .failed {
                    Text(model.message).font(.footnote).foregroundStyle(AudioTheme.secondary)
                    ModelPreparationStatus(library: model.modelLibrary, resources: model.preparationResources)
                } else if model.resourcesReady {
                    Label("本次听译模型已就绪", systemImage: AirLiveSymbol.ready.rawValue).font(.footnote)
                }
            } header: { AudioSectionTitle("识别") }.surfaceRow()
            Section {
                Picker("播放耳侧", selection: $model.outputSide) {
                    Text("双耳").tag(OutputSide.both)
                    if model.snapshot.output.supportsSingleEar || model.outputSide == .left { Text("左耳").tag(OutputSide.left) }
                    if model.snapshot.output.supportsSingleEar || model.outputSide == .right { Text("右耳").tag(OutputSide.right) }
                }.disabled(!model.canConfigure)
                if model.interpretationMode != .simultaneous || model.playbackStrategy != .complete {
                    Toggle("播报跟随语速", isOn: $model.adaptiveRateEnabled).disabled(!model.canConfigure)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("播报速度")
                    Slider(value: $model.speakingRate, in: 0.35...0.6).accessibilityLabel("基础播报速度")
                }.disabled(!model.canConfigure)
            } header: { AudioSectionTitle("耳机与播报") }.surfaceRow()
            Section {
                Toggle("高亮与核对关键信息", isOn: $highlightInformation)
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
                Text("默认仅显示状态。打开字幕后，其他人可能看到最近的定稿。系统可能隐藏文字或延迟刷新。控制中心启动时始终保留状态。")
            }.surfaceRow()
            Section {
                NavigationLink("设备状态") { ListeningDeviceStatus(model: model) }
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
                LabeledContent("实时跳过 / 拥塞未播累计", value: "\(model.skippedAudioCount) 段")
                if model.interpretationMode == .simultaneous {
                    let metrics = model.latestMetrics
                    let previews = model.automaticSource ? "识别预览 \(metrics.automaticPreviews) 次 · " : ""
                    Text("\(previews)本机预译 \(metrics.localDraftsShown) 次 · 提前提交 \(metrics.earlyClauses) 段").font(.caption)
                }
                if let first = model.latestMetrics.firstInterpretation {
                    Text("同传首段结束到译文：约 \(first.captionSeconds, specifier: "%.2f") 秒").font(.caption)
                    if let seconds = first.playbackSeconds {
                        Text("同一段结束到译音排队：约 \(seconds, specifier: "%.2f") 秒（不含耳机传输）").font(.caption)
                    }
                }
                if let seconds = model.latestMetrics.recognitionLagSeconds {
                    Text("收音进度领先最近识别片尾：\(seconds, specifier: "%.2f") 秒").font(.caption)
                }
                if let seconds = model.latestMetrics.commitLagSeconds {
                    Text("最近分句从片尾到提交：约 \(seconds, specifier: "%.2f") 秒").font(.caption)
                }
                if let seconds = model.latestMetrics.translationSeconds {
                    Text("最近翻译执行：\(seconds, specifier: "%.2f") 秒").font(.caption)
                }
                if let seconds = model.latestMetrics.playbackQueueSeconds {
                    Text("最近播报排队：\(seconds, specifier: "%.2f") 秒").font(.caption)
                }
                if let seconds = model.latestMetrics.firstBufferScheduledSeconds {
                    Text("提交到首块音频排队：\(seconds, specifier: "%.2f") 秒").font(.caption)
                }
            } header: { AudioSectionTitle("设备与处理状态") }.surfaceRow()
        }
        .settingsList().navigationTitle("设备状态").navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.cancelProbe() }
        .onChange(of: scene) { _, phase in if phase == .background { model.cancelProbe() } }
        .confirmationDialog("测试耳机是否收到周围声音？", isPresented: $confirmProbe, titleVisibility: .visible) {
            Button("开始 10 秒测试") { model.checkHeadsetSignal() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("戴好双耳，手机放远，让另一台设备在你面前播放英文。仅测耳机远场的输入电平，不保留录音，不使用手机麦克风。")
        }
        .toolbar(.visible, for: .navigationBar)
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
