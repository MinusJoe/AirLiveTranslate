import SwiftUI

struct ModelPreparationStatus: View {
    @ObservedObject var library: ModelLibrary
    let resources: [ModelResource]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(resources, id: \.self) { kind in
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title).font(.footnote.weight(.medium))
                    ResourceProgressLine(state: library.states[kind] ?? .checking)
                }.accessibilityElement(children: .combine)
            }
        }
    }
}

struct ResourceProgressLine: View {
    let state: ModelResourceState

    var body: some View {
        Group {
            switch state {
            case .checking: Text("正在检查")
            case .missing: Text("未安装")
            case .cached: Text("已有本地文件 · 待加载验证")
            case .installed: Label("已安装 · 可用", systemImage: AirLiveSymbol.ready.rawValue)
            case .unavailable(let reason): Text(reason)
            case .failed(let reason): Text("准备失败：\(reason)")
            case .preparing(let label, let fraction):
                if let fraction, fraction < 1 {
                    ProgressView(value: fraction) {
                        Text(label)
                    } currentValueLabel: {
                        Text("准备 \(fraction.formatted(.percent.precision(.fractionLength(0))))").monospacedDigit()
                    }
                } else {
                    HStack(spacing: 5) { ProgressView().controlSize(.mini); Text(label) }
                }
            }
        }
        .font(.caption).foregroundStyle(AudioTheme.secondary)
    }
}
