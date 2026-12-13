import SwiftUI

struct InterpretationTranslationSettings: View {
    @ObservedObject var model: TranslationViewModel
    @ObservedObject var services: MeetingModelPreferences

    var body: some View {
        Section {
            TranslationRouteMenu(services: services, tool: .live, enabled: model.canConfigure, showTitle: true)
            TranslationRouteMenu(services: services, tool: .simultaneous, enabled: model.canConfigure, showTitle: true,
                                 localOnly: model.translationMode == .local)
            if services.translationConnection(.simultaneous) != nil {
                Picker("同传翻译", selection: Binding(get: { model.translationMode }, set: model.selectTranslationMode)) {
                    ForEach(LiveTranslationMode.allCases) { option in Text(option.label).tag(option) }
                }.disabled(!model.canConfigure)
            } else {
                LabeledContent("同传翻译", value: LiveTranslationMode.local.label)
            }
            NavigationLink("选择翻译服务") { ModelCenterDestination(showServices: true) }
        } header: { AudioSectionTitle("同传翻译") } footer: {
            if services.translationConnection(.simultaneous) == nil {
                Text("为同声传译选择提供商后，可开启模型流式或混合翻译。")
            } else {
                switch model.translationMode {
                case .local:
                    Text("同声传译仅使用本机翻译包。普通听译仍按模型中心的选择运行。")
                case .provider:
                    Text("只发送已提交的分句。模型返回时逐步显示，完整译句才会播出。")
                case .hybrid:
                    Text("有本机翻译包时先显示预译，再显示模型结果。预译不播报。模型失败时优先采用可用的本机完整译文。")
                }
            }
        }.surfaceRow()
    }
}

struct LiveRecognitionSettings: View {
    @ObservedObject var model: TranslationViewModel
    var body: some View {
        List {
            Section {
                ForEach(WhisperPreset.allCases) { preset in
                    Button {
                        model.selectSpeechPreset(preset)
                    } label: {
                        HStack {
                            ModelAssetLabel(name: preset.label, purpose: preset.recognitionHint)
                            Spacer()
                            if model.speechPreset == preset {
                                Image(airLive: .confirm).foregroundStyle(AudioTheme.accent)
                            }
                        }.frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.canConfigure)
                    .accessibilityAddTraits(model.speechPreset == preset ? .isSelected : [])
                }
            } header: { Text("自动语种 · 听译与同传") } footer: {
                Text("自动识别选一个即可。Turbo 占用更多内存。固定语种使用 Apple 语音识别。")
            }.surfaceRow()
            Section {
                ModelAssetRow(library: model.modelLibrary, kind: .whisper(model.speechPreset), name: model.speechPreset.label)
            } header: { Text("当前模型") } footer: {
                Text("增强模型需手动下载。更改识别模型不影响翻译服务、面对面或文件翻译。")
            }.surfaceRow()
        }.audioList().navigationTitle("识别模型").navigationBarTitleDisplayMode(.inline)
    }
}

struct ListeningMicrophoneDetails: View {
    @ObservedObject var model: TranslationViewModel
    private var snapshot: AudioSnapshot { model.snapshot }
    var body: some View {
        Group {
            Picker("识别麦克风", selection: Binding(get: { model.captureSource }, set: model.selectMicrophone)) {
                ForEach(CaptureSource.allCases) { choice in Text(choice.name).tag(choice) }
            }.disabled(!model.canSelectMicrophone)
            if snapshot.hasBeenChecked, snapshot.microphone != nil {
                LabeledContent("实际收音", value: snapshot.inputModeLabel)
                LabeledContent("远场状态", value: snapshot.farFieldStatus)
                if let reason = snapshot.fallbackReason {
                    Label(reason, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(AudioTheme.accent)
                }
                if snapshot.hardwareSampleRate > 0 {
                    LabeledContent("输入格式", value: "\(Int(snapshot.hardwareSampleRate)) Hz · \(snapshot.inputChannelCount) 声道")
                }
                if model.inputActive, snapshot.microphone == .headset {
                    if let raw = model.inputDiagnostics.rawDecibels {
                        LabeledContent("原始电平") { Text("\(raw, specifier: "%.1f") dBFS").monospacedDigit() }
                    }
                    if model.enhanceHeadset {
                        LabeledContent("弱声增益") { Text("\(model.appliedGain, specifier: "%.1f")×").monospacedDigit() }
                    }
                    if let hint = model.inputHint { Text(hint).font(.footnote).foregroundStyle(AudioTheme.accent) }
                    Text("电平显示增强前的输入。手机放远后，先自己说一句，再听附近人声。若只有自己说话时电平明显，可在系统麦克风模式中尝试「标准」。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ListeningPipelineDetails: View {
    @ObservedObject var model: TranslationViewModel
    var body: some View {
        let signal = model.inputDiagnostics
        let metrics = model.latestMetrics
        Group {
            LabeledContent("识别引擎", value: model.automaticSource ? model.speechPreset.label : "Apple Speech")
            if model.automaticSource {
                Text("检测 \(signal.windows) 个语音窗 · 空结果 \(signal.emptyWindows) 个 · 定稿 \(signal.recognised) 条")
                    .font(.caption)
            }
            LabeledContent("翻译响应", value: model.streamStatus)
            if let seconds = model.lastModelResponseSeconds {
                LabeledContent("最近一次模型首字") { Text("\(seconds, specifier: "%.2f") 秒").monospacedDigit() }
            }
            if let first = metrics.firstModelTextSeconds {
                Text("首个模型文字返回：\(first, specifier: "%.2f") 秒 · 流式更新 \(metrics.streamUpdates) 次")
                    .font(.caption)
            }
            if let value = metrics.synthesisSeconds {
                Text("最近合成至排队：\(value, specifier: "%.2f") 秒 · 预合成命中 \(metrics.prefetchedUtterances) 次")
                    .font(.caption)
            }
        }
    }
}
