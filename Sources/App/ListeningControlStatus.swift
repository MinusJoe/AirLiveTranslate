import ActivityKit
import AVFAudio
import SwiftUI
import WidgetKit

struct ControlTapReceipt: Codable {
    static let key = "live.lastControlTap"
    let id: UUID
    let time: Date
    var status: String
}

struct ControlReadinessError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

struct ListeningControlStatus: View {
    @ObservedObject var model: TranslationViewModel
    @Environment(\.scenePhase) private var scene
    @AppStorage("live.localControlConsent") private var localConsent = false
    @State private var confirmLocal = false
    @State private var configured = "正在读取"
    @State private var microphone = ""
    @State private var activitiesEnabled = false
    @State private var revision = 0
    private struct Query: Equatable { let scene: ScenePhase; let revision: Int }

    static func extensionStatus(in bundle: Bundle) -> String {
        guard let folder = bundle.builtInPlugInsURL?.appendingPathComponent("AirLiveControls.appex"),
              let ext = Bundle(url: folder), let executable = ext.executableURL,
              FileManager.default.fileExists(atPath: executable.path) else { return "安装包中缺少控件扩展或可执行文件" }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return "控件扩展缺少执行权限，请检查重签安装包" }
        guard let host = bundle.bundleIdentifier, let id = ext.bundleIdentifier, id.hasPrefix(host + "."),
              let config = ext.object(forInfoDictionaryKey: "NSExtension") as? [String: Any],
              config["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension" else {
            return "扩展标识或类型不匹配，请检查重签配置"
        }
        guard let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              ext.object(forInfoDictionaryKey: "CFBundleVersion") as? String == build else {
            return "主 App 与控件的构建号不一致"
        }
        return "已随 App 安装"
    }

    var body: some View {
        List {
            Section {
                LabeledContent("控件扩展", value: Self.extensionStatus(in: .main))
                LabeledContent("系统配置", value: configured)
                LabeledContent("麦克风", value: microphone)
                LabeledContent("实时活动", value: activitiesEnabled ? "已开启" : "已关闭")
                Button("重新载入控件") {
                    ControlCenter.shared.reloadControls(ofKind: ListeningControlIdentity.kind)
                    revision += 1
                }
            }.surfaceRow()
            Section {
                if let receipt = model.lastControlTap {
                    Text(receipt.time.formatted(date: .abbreviated, time: .standard))
                    Text(receipt.status)
                } else { Text("主 App 尚未收到点按") }
            } header: { AudioSectionTitle("最近一次控制中心操作") }.surfaceRow()
            if !localConsent && model.modelPreferences.remote(for: .live) == nil {
                Section { Button("提前确认本机听译") { confirmLocal = true } }.surfaceRow()
            }
        }
        .audioList().navigationTitle("控制中心听译").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("允许从控制中心开始本机听译？", isPresented: $confirmLocal, titleVisibility: .visible) {
            Button("允许") { localConsent = true }
            Button("取消", role: .cancel) {}
        } message: { Text("以后点控件会使用麦克风，请先告知在场人员。自定义服务仍需单独确认。") }
        .task(id: Query(scene: scene, revision: revision)) {
            guard scene == .active else { return }
            switch AVAudioApplication.shared.recordPermission {
            case .granted: microphone = "已允许"
            case .denied: microphone = "已拒绝"
            default: microphone = "尚未授权"
            }
            activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
            do {
                let controls = try await ControlCenter.shared.currentControls()
                guard !Task.isCancelled else { return }
                configured = controls.contains { $0.kind == ListeningControlIdentity.kind } ? "系统已配置此控件" : "系统未返回此控件"
            } catch {
                if !Task.isCancelled { configured = "暂时无法查询" }
            }
        }
    }
}
