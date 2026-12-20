import SwiftUI

struct CatchUpView: View {
    @ObservedObject var model: TranslationViewModel
    let highlightInformation: Bool
    let requestReplay: (UUID?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(model.listeningWithoutHeadphones ? "连接耳机后可以补听这些译文。" : model.inputActive ? "补听时继续收音和翻译。结束后接回近期译音，较早的内容保留在这里。" : "补听只播放已有译文，不会启动收音。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !model.replayMessage.isEmpty {
                        Text(model.replayMessage).font(.footnote)
                    }
                    if model.isReplaying {
                        Button(model.replayingWhileListening ? "回到实时" : "停止重播") { model.stopReplay() }
                    } else if !model.unheardCaptions.isEmpty {
                        Button { requestReplay(nil) } label: { AudioActionLabel(title: "按顺序补听", symbol: .start) }
                            .buttonStyle(.plain)
                            .disabled(model.isBusy || model.listeningWithoutHeadphones)
                    }
                }.surfaceRow()
                Section {
                    if model.unheardCaptions.isEmpty {
                        Text("没有待补听内容").font(.title3).padding(.vertical, 12)
                    }
                    ForEach(model.unheardCaptions) { caption in
                        Button {
                            if model.replayingCaptionID == caption.id && model.isReplaying { model.stopReplay() }
                            else { requestReplay(caption.id) }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(caption.targetLanguage.name).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                                    Spacer()
                                    Image(systemName: model.replayingCaptionID == caption.id ? AirLiveSymbol.stop.rawValue : AirLiveSymbol.speaker.rawValue)
                                        .foregroundStyle(AudioTheme.accent)
                                }
                                HighlightedCaptionText(text: caption.translated, enabled: highlightInformation)
                                    .equatable().captionLine().foregroundStyle(AudioTheme.text)
                                Divider().accessibilityHidden(true)
                                Text(caption.original).captionLine().foregroundStyle(AudioTheme.secondary)
                                Text("首次：\(caption.status.rawValue)").font(.caption2).foregroundStyle(.secondary)
                                if caption.replayStatus != .never {
                                    Text("补听：\(caption.replayStatus.rawValue)").font(.caption2).foregroundStyle(.secondary)
                                }
                                if caption.isProvisional {
                                    Text("提前译出 · 可能修订").font(.caption).foregroundStyle(AudioTheme.accent)
                                }
                                if let note = caption.note {
                                    Text(note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .captionCard()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .disabled(!model.canReplay(caption) || model.isBusy || model.listeningWithoutHeadphones)
                        .accessibilityLabel(model.replayingCaptionID == caption.id && model.isReplaying
                                            ? "停止重播" : "补听译文：\(caption.translated)")
                        .accessibilityValue("原文：\(caption.original)。\(caption.status.rawValue)")
                    }
                } header: { AudioSectionTitle("待补听 \(model.unheardCaptions.count) 段") }
                .surfaceRow()
                Section {
                    Text("每批最多 20 段，总计不超过 12,000 字符；超过范围的内容留待下一批。字幕只保留在内存中，结束会话后清空。")
                        .font(.caption).foregroundStyle(.secondary)
                }.surfaceRow()
            }
            .audioList()
            .navigationTitle("未播内容补听")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: AirLiveSymbol.confirm.rawValue) { dismiss() } }
            }
        }
    }
}
