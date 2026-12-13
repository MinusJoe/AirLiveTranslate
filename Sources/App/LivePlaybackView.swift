import SwiftUI

struct LiveReplayButton: View {
    @ObservedObject var model: TranslationViewModel
    let caption: Caption
    let review: () -> Void

    var body: some View {
        let playable = model.canReplay(caption) || model.hasOriginal(caption)
        if playable || caption.repairLine != nil {
            Menu {
                LivePlaybackMenu(model: model, caption: caption)
                if caption.repairLine != nil {
                    Button("纠错与重译", systemImage: "wand.and.stars", action: review)
                }
            } label: {
                Image(systemName: playable ? "headphones" : "ellipsis.circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AudioTheme.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(playable ? "回听、纠错与重译" : "纠错与重译")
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
            Button("回听原声", systemImage: AirLiveSymbol.listen.rawValue) {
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
            Button("回听完整译音", systemImage: AirLiveSymbol.speaker.rawValue) {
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
