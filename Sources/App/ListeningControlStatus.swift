import ActivityKit
import AVFAudio
import SwiftUI
import UIKit
import WidgetKit

enum ControlEntry: String, Codable, CaseIterable {
    case tile, shortcut, openApp, foregroundShortcut

    var title: String {
        switch self {
        case .tile: "实时听译磁贴"
        case .shortcut: "听译快捷指令"
        case .openApp: "打开 VoxTranslate 磁贴"
        case .foregroundShortcut: "前台听译快捷指令"
        }
    }
}

struct ControlTapReceipt: Codable {
    static let key = "live.lastControlTap"
    static let historyKey = "live.controlReceipts"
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
    var origin: ControlEntry?

    static func restore(from defaults: UserDefaults) -> [Self] {
        if let data = defaults.data(forKey: historyKey),
           let records = try? JSONDecoder().decode([Self].self, from: data) {
            return records
        }
        guard let data = defaults.data(forKey: key),
              let legacy = try? JSONDecoder().decode(Self.self, from: data) else { return [] }
        return [legacy]
    }
}

struct ControlReadinessError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

struct ListeningControlStatus: View {
    @ObservedObject var model: TranslationViewModel
    @Environment(\.scenePhase) private var scene
    @State private var configured = "正在读取"
    @State private var microphone = ""
    @State private var activitiesEnabled = false
    @State private var revision = 0
    @State private var checkStarted: Date?
    @State private var hostActions = "正在读取"
    @State private var widgetActions = "正在读取"
    @State private var foregroundAction = "正在读取"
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
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            guard let value = bundle.object(forInfoDictionaryKey: key) as? String,
                  ext.object(forInfoDictionaryKey: key) as? String == value else {
                return "主 App 与控件的版本不一致"
            }
        }
        return "已嵌入"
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

    // Best-effort information, never a reason to block a working control.
    // Newer SDKs may use a different metadata format.
    static func actionStatus(data: Data, host: Bool) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let actions = json["actions"] as? [String: Any] else { return "无法判断" }
        let expected = ["ControlListeningIntent", "OpenAirLiveIntent", "PauseListeningIntent"]
        guard expected.allSatisfy({ actions[$0] != nil }) else { return "未找到完整控件指令" }
        if host {
            guard actions["ToggleListeningIntent"] != nil,
                  let shortcuts = json["autoShortcuts"] as? [[String: Any]],
                  shortcuts.contains(where: { $0["actionIdentifier"] as? String == "ToggleListeningIntent" })
            else { return "未找到听译快捷指令" }
        }
        return "已找到"
    }

    static func foregroundStatus(data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let actions = json["actions"] as? [String: Any] else { return "无法判断" }
        guard actions["ForegroundListeningIntent"] != nil else { return "未找到前台指令" }
        let shortcuts = json["autoShortcuts"] as? [[String: Any]] ?? []
        return shortcuts.contains { $0["actionIdentifier"] as? String == "ForegroundListeningIntent" }
            ? "已找到" : "未注册为快捷指令"
    }

    private static func readActions(in bundle: Bundle?, host: Bool, foreground: Bool = false) -> String {
        guard let bundle else { return "未找到扩展" }
        let url = bundle.bundleURL.appendingPathComponent("Metadata.appintents/extract.actionsdata")
        guard FileManager.default.fileExists(atPath: url.path) else { return "未找到文件" }
        guard let data = try? Data(contentsOf: url) else { return "文件不可读" }
        return foreground ? foregroundStatus(data: data) : actionStatus(data: data, host: host)
    }

    static func configurationLabel(kinds: [String]) -> String {
        let listen = kinds.contains(ListeningControlIdentity.kind)
        let open = kinds.contains(ListeningControlIdentity.openKind)
        switch (listen, open) {
        case (true, true): return "两项均已配置"
        case (true, false): return "已配置实时听译"
        case (false, true): return "已配置打开 VoxTranslate"
        case (false, false): return "未返回 VoxTranslate 控件"
        }
    }

    @ViewBuilder private func entryRow(_ entry: ControlEntry) -> some View {
        let receipt = model.controlReceipts.first { $0.origin == entry }
        if let receipt, receipt.appVersion != nil, receipt.appVersion == ControlTapReceipt.installedVersion,
           receipt.time >= (checkStarted ?? Date.distantPast) {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(entry.title, value: receipt.time.formatted(date: .abbreviated, time: .standard))
                Text(receipt.status).font(.footnote).foregroundStyle(AudioTheme.secondary)
            }
        } else {
            LabeledContent(entry.title, value: checkStarted == nil ? "本版未收到" : "检查后未收到")
        }
    }

    // Do not include subtitle text, activity content, model URLs, Keychain
    // information, or the user-defined name of an audio device.
    private var checkReport: String {
        var rows = [
            "VoxTranslate " + (ControlTapReceipt.installedVersion ?? "版本未知"),
            "iOS " + UIDevice.current.systemVersion,
            Self.extensionStatus(in: .main), Self.permissionLabel(mode: fileMode),
            configured, "麦克风 " + microphone, activitiesEnabled ? "实时活动已开启" : "实时活动已关闭",
            "主程序 " + hostActions, "扩展 " + widgetActions, "前台快捷指令 " + foregroundAction
        ]
        for origin in ControlEntry.allCases {
            let arrived = model.controlReceipts.contains {
                $0.origin == origin && $0.appVersion != nil && $0.appVersion == ControlTapReceipt.installedVersion &&
                $0.time >= (checkStarted ?? .distantPast)
            }
            rows.append(origin.title + (arrived ? " 已送达" : " 未送达"))
        }
        return rows.joined(separator: "\n")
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
                    ControlCenter.shared.reloadAllControls()
                    revision += 1
                }
            }.surfaceRow()
            Section {
                ForEach(ControlEntry.allCases, id: \.self) { entry in entryRow(entry) }
                Button(checkStarted == nil ? "开始一次检查" : "重新检查") {
                    checkStarted = Date()
                    revision += 1
                }
                if checkStarted != nil {
                    Text("分别点两个磁贴，再运行后台和前台快捷指令。回到这里查看哪些操作已送达。")
                        .font(.footnote).foregroundStyle(AudioTheme.secondary)
                    ShareLink(item: checkReport) { Label("分享检查结果", systemImage: AirLiveSymbol.exportFile.rawValue) }
                }
            } header: { AudioSectionTitle("主 App 收到的操作") }.surfaceRow()
            Section {
                DisclosureGroup("控件空白或点按无响应") {
                    LabeledContent("主 App 指令文件", value: hostActions)
                    LabeledContent("前台备用快捷指令", value: foregroundAction)
                    LabeledContent("扩展指令文件", value: widgetActions)
                    Text("先添加「打开 VoxTranslate」测试显示和启动。它不会开启麦克风。")
                    Text("听译磁贴不可用时，在系统「快捷指令」中运行 VoxTranslate 的「开始或暂停听译」。成功后可将这条指令放到控制中心。")
                    Text("如果后台启动也失败，可改用「打开并切换听译」。它会先打开主 App，不依赖控件扩展。")
                    Text("若都未送达，请核对重签后的主程序与控件扩展。文件存在和权限齐全不能证明签名有效。")
                }
            }.surfaceRow()
        }
        .audioList().navigationTitle("控制中心听译").navigationBarTitleDisplayMode(.inline)
        .task(id: Query(scene: scene, revision: revision)) {
            guard scene == .active else { return }
            configured = "正在读取"
            hostActions = Self.readActions(in: .main, host: true)
            foregroundAction = Self.readActions(in: .main, host: true, foreground: true)
            widgetActions = Self.readActions(in: Self.embeddedControl(in: .main), host: false)
            switch AVAudioApplication.shared.recordPermission {
            case .granted: microphone = "已允许"
            case .denied: microphone = "已拒绝"
            default: microphone = "尚未授权"
            }
            activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
            do {
                let controls = try await ControlCenter.shared.currentControls()
                guard !Task.isCancelled else { return }
                configured = Self.configurationLabel(kinds: controls.map(\.kind))
            } catch {
                if !Task.isCancelled { configured = "暂时无法查询" }
            }
        }
    }
}
