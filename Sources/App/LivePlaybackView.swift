import SwiftUI

struct LiveReplayButton: View {
    @ObservedObject var model: TranslationViewModel
    let caption: Caption

    var body: some View {
        if model.canReplay(caption) || model.hasOriginal(caption) {
            Menu {
                LivePlaybackMenu(model: model, caption: caption)
            } label: {
                Image(systemName: "headphones")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AudioTheme.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(model.hasOriginal(caption) ? "回听原声或译音" : "回听译音")
            .disabled(model.isBusy || model.dialogueOwnsAudio)
        }
    }
}

struct LivePlaybackMenu: View {
    @ObservedObject var model: TranslationViewModel
    let caption: Caption

    var body: some View {
        if model.isReplaying {
            Button("停止回听", systemImage: "stop.fill", role: .destructive) { model.stopReplay() }
        }
        if model.hasOriginal(caption) {
            Button("回听原声", systemImage: "waveform") {
                model.requestListeningReplay(caption.id, mode: .original)
            }
            if model.canReplay(caption) {
                Button("原声后听译音", systemImage: "arrow.right") {
                    model.requestListeningReplay(caption.id, mode: .alternating)
                }
                Button("从这里逐句交替回听", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    model.requestListeningReplay(caption.id, mode: .alternating, following: true)
                }
            }
        }
        if model.canReplay(caption) {
            Button("回听完整译音", systemImage: "speaker.wave.2.fill") {
                model.requestListeningReplay(caption.id, mode: .translation)
            }
        }
        if model.hasOriginal(caption) || model.canReplay(caption) {
            Picker("回听倍速", selection: $model.replaySpeed) {
                ForEach(ReplaySpeed.allCases) { speed in Text(speed.rawValue).tag(speed) }
            }
            .pickerStyle(.menu)
            .disabled(model.isReplaying)
        }
    }
}

private struct ListeningReplayConfirmation: ViewModifier {
    @ObservedObject var model: TranslationViewModel

    func body(content: Content) -> some View {
        content.confirmationDialog("暂停收音并回听？", isPresented: Binding(
            get: { model.pendingListeningReplay != nil },
            set: { if !$0 { model.pendingListeningReplay = nil } }
        ), titleVisibility: .visible, presenting: model.pendingListeningReplay) { request in
            Button("暂停并回听" + request.mode.rawValue) { model.performListeningReplay(request) }
            Button("取消", role: .cancel) { model.pendingListeningReplay = nil }
        } message: { request in
            if request.following {
                Text("按字幕顺序交替播放原声和译音，最多 20 条。没有完整音频的句子会跳过。结束后需手动恢复收音。")
            } else {
                Text("只通过耳机播放，结束后需手动恢复收音。")
            }
        }
    }
}

extension View {
    func livePlaybackConfirmation(_ model: TranslationViewModel) -> some View {
        modifier(ListeningReplayConfirmation(model: model))
    }
}
