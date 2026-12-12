import ActivityKit
import AVFAudio
import SwiftUI
import WidgetKit

struct ControlTapReceipt: Codable {
    static let key = "live.lastControlTap"
    static var installedVersion: String? {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return nil }
        return "\(version)（\(build)）"
    }

    let id: UUID
    let time: Date
    var status: String
    // A previous build's receipt can survive an in-place update. An absent
    // version in an older receipt must never count as a tap on this build.
    var appVersion: String? = ControlTapReceipt.installedVersion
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

    private static func embeddedControl(in bundle: Bundle) -> Bundle? {
        guard let folder = bundle.builtInPlugInsURL?.appendingPathComponent("AirLiveControls.appex") else { return nil }
        return Bundle(url: folder)
    }

    static func extensionStatus(in bundle: Bundle) -> String {
        guard let ext = embeddedControl(in: bundle), let executable = ext.executableURL,
              FileManager.default.fileExists(atPath: executable.path) else { return "未找到控件扩展或其主程序" }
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

    // isExecutableFile tests this process's privileges. WidgetKit launches the
    // extension in a separate process, so report the file's mode independently.
    static func permissionLabel(mode: Int?) -> String {
        guard let mode else { return "无法读取文件权限" }
        let bits = mode & 0o777
        let octal = String(format: "%04o", UInt32(bits))
        if bits & 0o111 == 0 { return "\(octal) · 缺少执行位" }
        if bits & 0o111 != 0o111 { return "\(octal) · 部分执行位缺失" }
        return "\(octal) · 执行位齐全"
    }

    private var fileMode: Int? {
        guard let executable = Self.embeddedControl(in: .main)?.executableURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: executable.path) else { return nil }
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
    }

    private var missingMetadata: String? {
        guard let ext = Self.embeddedControl(in: .main) else { return nil }
        let names: [String] = [(Bundle.main, "主 App"), (ext, "控件扩展")].compactMap { bundle, name in
            let file = bundle.bundleURL.appendingPathComponent("Metadata.appintents/extract.actionsdata")
            return FileManager.default.fileExists(atPath: file.path) ? nil : name
        }
        guard !names.isEmpty else { return nil }
        return "在\(names.joined(separator: "和"))中未找到听译指令的元数据文件，请检查重签工具是否移除了该文件。"
    }

    var body: some View {
        List {
            Section {
                if let version = ControlTapReceipt.installedVersion {
                    LabeledContent("安装版本", value: version)
                }
                LabeledContent("控件扩展", value: Self.extensionStatus(in: .main))
                LabeledContent("扩展文件权限", value: Self.permissionLabel(mode: fileMode))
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
                    if receipt.appVersion != ControlTapReceipt.installedVersion || receipt.appVersion == nil {
                        Text(receipt.appVersion.map { "来自其他版本 · \($0)" } ?? "旧记录，版本未知")
                            .font(.footnote).foregroundStyle(AudioTheme.secondary)
                    }
                    Text(receipt.status)
                } else { Text("主 App 尚未收到操作") }
            } header: { AudioSectionTitle("最近一次控件或快捷指令操作") }.surfaceRow()
            Section {
                DisclosureGroup("控件空白或点按无响应") {
                    if let missingMetadata { Text(missingMetadata) }
                    if let fileMode, fileMode & 0o111 != 0o111 {
                        Text("请检查重签后的 IPA，确认 AirLiveControls.appex 内的主程序权限为 0755，并为扩展单独签名。")
                    }
                    Text("重新载入后仍空白时，移除旧控件并重新添加。也可以在系统「快捷指令」中运行 AirLive 的「开始或暂停听译」，再回来核对上方操作时间。")
                }
            }.surfaceRow()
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
            configured = "正在读取"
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
