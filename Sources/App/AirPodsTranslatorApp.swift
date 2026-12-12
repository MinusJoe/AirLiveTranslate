import SwiftUI
import WidgetKit
import AppIntents

// Only the app exports this action. Preserve its original identifier for saved
// shortcuts without making Shortcuts resolve an action in the widget process.
struct ToggleListeningIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "开始或暂停实时听译"
    static let supportedModes: IntentModes = .background
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor func perform() async throws -> some IntentResult {
        try await TranslationViewModel.shared.toggleFromControl(origin: .shortcut) { remote in
            try await requestConfirmation(dialog: Self.confirmation(for: remote))
        }
        return .result()
    }

    static func confirmation(for connection: MeetingConnection?) -> IntentDialog {
        if let connection {
            return "请告知在场人员。本次待译文字会发送至 \(connection.baseURL)，使用 \(connection.model)。将参考本场最近两句和命中术语。开始听译？"
        }
        return "将使用麦克风在本机听译。每次开始前请告知在场人员。启用并开始？"
    }
}

struct AirLiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleListeningIntent(),
                    phrases: ["用 \(.applicationName) 切换听译"],
                    shortTitle: "开始或暂停听译", systemImageName: "mic.fill")
    }
}

@main
struct AirPodsTranslatorApp: App {
    @AppStorage(AirLiveTypeface.key) private var typeface = AirLiveTypeface.standard
    @Environment(\.scenePhase) private var scenePhase
    init() {
        CaptionSize.prepare()
        AirLiveShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.airLiveTypeface, typeface)
                .fontDesign(typeface.design)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active, let version = ControlTapReceipt.installedVersion else { return }
            let defaults = UserDefaults.standard
            let key = "control.lastReloadedBuild"
            guard defaults.string(forKey: key) != version else { return }
            ControlCenter.shared.reloadAllControls()
            defaults.set(version, forKey: key)
        }
    }
}
