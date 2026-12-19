import SwiftUI

struct InterpretationTranslationSettings: View {
    @ObservedObject var model: TranslationViewModel
    @ObservedObject var services: MeetingModelPreferences

    var showServicesLink = true

    var body: some View {
        Section {
            TranslationRouteMenu(services: services, tool: model.translationTool,
                                 enabled: model.canConfigure, showTitle: true,
                                 localOnly: model.translationMode == .local, titleOverride: "听译模型")
            if services.translationConnection(model.translationTool) != nil {
                Picker("翻译方式", selection: Binding(get: { model.translationMode }, set: model.selectTranslationMode)) {
                    ForEach(LiveTranslationMode.allCases) { option in Text(option.label).tag(option) }
                }.disabled(!model.canConfigure)
            }
            if showServicesLink { NavigationLink("管理翻译服务") { ModelCenterDestination(showServices: true) } }
        } header: { AudioSectionTitle("翻译") } footer: {
            if model.isRunning, let notice = model.providerNotice {
                Text(notice)
            } else if services.translationConnection(model.translationTool) != nil {
                switch model.translationMode {
                case .local: Text("只用本机，保留已选模型。")
                case .provider: Text("模型边译边显示，译完再播。")
                case .hybrid: Text("本机先预译，模型校正后播报。")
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
            } header: { Text("自动语种 · 听译") } footer: {
                Text("自动识别选一个即可。Turbo 占用更多内存。固定语种使用 Apple 语音识别。")
            }.surfaceRow()
            Section {
                ModelAssetRow(library: model.modelLibrary, kind: .whisper(model.speechPreset), name: model.speechPreset.label)
            } header: { Text("当前模型") } footer: {
                Text("其他模型需手动下载。只影响自动识别。")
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
                    Text("这里显示增强前的音量。若只有自己说话时有反应，试试系统麦克风的「标准」模式。")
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
