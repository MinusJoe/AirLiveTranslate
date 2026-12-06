import SwiftUI

struct CatchUpView: View {
    @ObservedObject var model: TranslationViewModel
    let highlightInformation: Bool
    let requestReplay: (UUID?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var askPause = false
    @State private var pendingID: UUID?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(model.listeningWithoutHeadphones ? "连接耳机后可以补听这些译文。" : "补听会暂停实时收音，结束后可手动恢复。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !model.replayMessage.isEmpty {
                        Text(model.replayMessage).font(.footnote)
                    }
                    if model.isReplaying {
                        Button("停止重播", role: .destructive) { model.stopReplay() }
                    } else if !model.unheardCaptions.isEmpty {
                        Button { request(nil) } label: { AudioActionLabel(title: "按顺序补听", symbol: .start) }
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
                            else { request(caption.id) }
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
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .confirmationDialog("暂停实时听译后补听？", isPresented: $askPause, titleVisibility: .visible) {
                Button("暂停并补听") { requestReplay(pendingID) }
                Button("取消", role: .cancel) { pendingID = nil }
            } message: {
                Text("补听只播放已有译文，结束后由你手动恢复实时收音。")
            }
        }
    }

    private func request(_ id: UUID?) {
        if model.isRunning { pendingID = id; askPause = true }
        else { requestReplay(id) }
    }
}
