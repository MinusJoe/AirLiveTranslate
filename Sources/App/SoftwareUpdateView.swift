import SwiftUI
import UIKit

struct SoftwareUpdateView: View {
    @EnvironmentObject private var updates: AppUpdates
    @EnvironmentObject private var services: MeetingModelPreferences
    var isOffer = false
    @State private var sharing: ExportedIPA?

    var body: some View {
        List {
            Section {
                LabeledContent("当前版本", value: "\(updates.installedVersion)（\(updates.installedBuild)）")
                Button {
                    Task { await updates.check(manual: true) }
                } label: {
                    HStack {
                        Text("检查更新")
                        Spacer()
                        if updates.checking { ProgressView() }
                    }
                }.disabled(updates.checking || updates.transfer.busy)
                if let notice = updates.notice { Text(notice).font(.footnote).foregroundStyle(AudioTheme.secondary) }
            }.surfaceRow()
            if let release = updates.release {
                Section {
                    LabeledContent("新版本", value: release.displayVersion)
                    if let notes = release.notes, !notes.isEmpty { Text(verbatim: notes).font(.subheadline) }
                    if release.supports(os: updates.osVersion) {
                        transferControls(release)
                    } else {
                        Text("此版本需要 iOS \(release.minimumIOS) 或更高版本。").font(.footnote)
                    }
                } header: { AudioSectionTitle("可用更新") }.surfaceRow()
            }
        }
        .audioList().navigationTitle(isOffer ? "发现新版本" : "软件更新").navigationBarTitleDisplayMode(.inline)
        .task { if !services.travelLocalOnly { await updates.check(manual: false) } }
        .sheet(item: $sharing) { item in IPAActivitySheet(file: item.url) }
    }

    @ViewBuilder private func transferControls(_ release: AppRelease) -> some View {
        switch updates.transfer {
        case .idle:
            Button(updates.hasCachedIPA ? "校验已下载的 IPA" : "下载 IPA · " + ByteCountFormatter.string(fromByteCount: release.bytes, countStyle: .file)) {
                updates.download()
            }.disabled(updates.checking)
        case .downloading(let fraction):
            ProgressView(value: fraction) {
                LabeledContent("正在下载", value: fraction.formatted(.percent.precision(.fractionLength(0))))
            }
            Button("取消下载") { updates.cancel() }
        case .verifying:
            ProgressView("正在校验 IPA")
            Button("取消") { updates.cancel() }
        case .failed(let reason):
            Text(reason).font(.footnote)
            Button("重试下载") { updates.download() }.disabled(updates.checking)
        case .ready(let file):
            Label("IPA 已校验", systemImage: AirLiveSymbol.ready.rawValue).foregroundStyle(AudioTheme.accent)
            IPASignerButton(file: file, canExport: { updates.canExport(file) }) {
                sharing = ExportedIPA(url: file)
            }.frame(minHeight: 44)
            Button("分享或存储到「文件」") {
                if updates.canExport(file) { sharing = ExportedIPA(url: file) }
            }
            Text("在签名工具中保留控件和分享扩展，完成签名后安装。").font(.footnote).foregroundStyle(AudioTheme.secondary)
        }
    }
}

private struct ExportedIPA: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Some signing apps register as document handlers; others expose a share extension.
private struct IPASignerButton: UIViewRepresentable {
    let file: URL
    let canExport: () -> Bool
    let fallback: () -> Void

    @MainActor final class Coordinator: NSObject {
        var parent: IPASignerButton
        var document: UIDocumentInteractionController?
        init(_ parent: IPASignerButton) { self.parent = parent }
        @objc func choose(_ sender: UIButton) {
            guard parent.canExport() else { return }
            let controller = UIDocumentInteractionController(url: parent.file)
            document = controller
            if !controller.presentOpenInMenu(from: sender.bounds, in: sender, animated: true) {
                document = nil
                parent.fallback()
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIButton {
        var config = UIButton.Configuration.tinted()
        config.title = "导入签名 App"
        config.image = UIImage(systemName: "square.and.arrow.up")
        config.imagePadding = 6
        let button = UIButton(configuration: config)
        button.addTarget(context.coordinator, action: #selector(Coordinator.choose(_:)), for: .touchUpInside)
        return button
    }
    func updateUIView(_ view: UIButton, context: Context) { context.coordinator.parent = self }
}

private struct IPAActivitySheet: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
