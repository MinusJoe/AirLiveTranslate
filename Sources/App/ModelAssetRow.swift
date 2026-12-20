import SwiftUI

extension WhisperPreset {
    var recognitionHint: String {
        switch self {
        case .base: "日常听译首选，自动识别多种语言。"
        case .small: "多语种听译，口音较重时可试用。"
        case .turbo: "多语种识别实验版，可能更慢、更耗电。"
        }
    }
}

struct ModelAssetLabel: View {
    let name: String
    let purpose: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
            if let purpose {
                Text(purpose).font(.caption).foregroundStyle(AudioTheme.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// The action is at the trailing edge even with long localized names or large type.
struct ModelAssetRow: View {
    @ObservedObject var library: ModelLibrary
    let kind: ModelResource
    let name: String
    var purpose: String? = nil
    var revision = 0

    private struct Probe: Hashable { let kind: ModelResource; let revision: Int }
    private var state: ModelResourceState { library.states[kind] ?? .checking }
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                ModelAssetLabel(name: name, purpose: purpose)
                if case .failed(let reason) = state {
                    Text(reason).font(.caption).foregroundStyle(AudioTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if case .preparing(let phase, _) = state {
                    Text(phase).font(.caption).foregroundStyle(AudioTheme.secondary)
                } else if state != .installed, let busy = library.otherWhisperPreparing(kind) {
                    Text("请等待 \(busy.label) 准备完成").font(.caption).foregroundStyle(AudioTheme.secondary)
                }
            }
            Spacer(minLength: 4)
            ModelAssetControl(library: library, kind: kind)
                .fixedSize(horizontal: true, vertical: false)
        }.frame(minHeight: AudioTheme.touchTarget)
            .task(id: Probe(kind: kind, revision: revision)) { await library.refresh([kind]) }
    }
}

struct ModelAssetControl: View {
    @ObservedObject var library: ModelLibrary
    let kind: ModelResource
    @State private var showReason = false

    private var state: ModelResourceState { library.states[kind] ?? .checking }
    var body: some View {
        Group {
            switch state {
            case .checking:
                ProgressView().controlSize(.small).accessibilityLabel("\(kind.title)，正在检查")
            case .missing: action(.download, "下载")
            case .cached: action(.cached, "验证本地文件")
            case .failed: action(.retry, "重试")
            case .installed:
                Image(airLive: .confirm).foregroundStyle(.green).accessibilityLabel("\(kind.title)，已就绪")
            case .unavailable(let reason):
                Button { showReason = true } label: {
                    Image(airLive: .unavailable).foregroundStyle(AudioTheme.secondary)
                        .frame(width: 44, height: 44)
                }.accessibilityLabel("\(kind.title)，不可用，查看原因")
                    .alert("资源不可用", isPresented: $showReason) { Button("好") {} } message: { Text(reason) }
            case .preparing(let label, let fraction):
                if let fraction, fraction.isFinite, fraction < 1 {
                    HStack(spacing: 5) {
                        Text(fraction.formatted(.percent.precision(.fractionLength(0)))).font(.caption2).monospacedDigit()
                        ZStack {
                            Circle().stroke(AudioTheme.separator, lineWidth: 2)
                            Circle().trim(from: 0, to: CGFloat(min(1, max(0, fraction))))
                                .stroke(AudioTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }.frame(width: 21, height: 21)
                    }.accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(kind.title)，\(label)").accessibilityValue(fraction.formatted(.percent))
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel("\(kind.title)，\(label)")
                }
            }
        }
        .font(.title3.weight(.medium)).buttonStyle(.borderless)
        .frame(minWidth: 44, minHeight: 44)
    }

    private func action(_ symbol: AirLiveSymbol, _ label: String) -> some View {
        let busy = library.otherWhisperPreparing(kind)
        let disabled = busy != nil || library.waitingForOtherPair(kind)
        return Button { library.request(kind) } label: {
            Image(airLive: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .foregroundStyle(disabled ? AudioTheme.secondary : AudioTheme.accent)
        .disabled(disabled)
        .accessibilityLabel("\(label)，\(kind.title)")
        .accessibilityHint(busy.map { "\($0.label) 正在准备，完成后请重试。" } ?? "")
    }
}

/// Recover a visible subtitle locally after its language pack becomes available.
/// Historical audio is never enqueued by this view.
struct MissingPackTranslation: View {
    @ObservedObject var library: ModelLibrary
    let pair: LiveLanguagePair
    let original: String
    let accept: (String) -> Void
    @State private var errorText = ""
    @State private var retry = 0
    private struct Attempt: Hashable {
        let pair: LiveLanguagePair
        let original: String
        let installed: Bool
        let retry: Int
    }
    var body: some View {
        let kind = ModelResource.translation(pair.source, pair.target)
        let installed = library.states[kind] == .installed
        Group {
            if !installed {
                ModelAssetRow(library: library, kind: kind, name: pair.label)
            } else if errorText.isEmpty {
                ProgressView("正在补译").font(.caption)
            } else {
                HStack {
                    Text(errorText).font(.caption)
                    Button { retry += 1 } label: { Image(airLive: .retry).frame(width: 44, height: 44) }
                        .accessibilityLabel("重试补译")
                }
            }
        }
        .task(id: Attempt(pair: pair, original: original, installed: installed, retry: retry)) {
            guard installed else { return }
            errorText = ""
            do {
                let route = try TextTranslationRoute(from: pair.source, to: pair.target, connection: nil, use: .live)
                defer { route.cancel() }
                let translated = try await route.translate(original).trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard !translated.isEmpty else { throw PipelineError.message("没有返回译文。") }
                accept(translated)
            } catch {
                guard !Task.isCancelled else { return }
                errorText = error.localizedDescription
                if error is MissingTranslationPack { await library.refresh([kind]) }
            }
        }
    }
}
