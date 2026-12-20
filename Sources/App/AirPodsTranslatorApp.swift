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

    static func confirmation(for connection: MeetingConnection) -> IntentDialog {
        return "待译文字、已启用的上下文、命中术语与风格指令会发送至 \(connection.baseURL)，使用 \(connection.model)。允许本次并开始听译？"
    }
}

/// An explicit alternative for an installation whose widget extension
/// cannot be loaded after signing. This action always opens the main app.
struct ForegroundListeningIntent: AppIntent {
    static let title: LocalizedStringResource = "打开并切换听译"
    static let supportedModes: IntentModes = .foreground(.immediate)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor func perform() async throws -> some IntentResult {
        try await TranslationViewModel.shared.toggleFromControl(origin: .foregroundShortcut) { remote in
            try await requestConfirmation(dialog: ToggleListeningIntent.confirmation(for: remote))
        }
        return .result()
    }
}

struct HandsFreeCallListeningIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "开始通话免提翻译"
    static let supportedModes: IntentModes = .background
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor func perform() async throws -> some IntentResult {
        try await TranslationViewModel.shared.startHandsFreeCallFromControl { remote in
            try await requestConfirmation(dialog: ToggleListeningIntent.confirmation(for: remote))
        }
        return .result()
    }
}

struct AirLiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleListeningIntent(),
                    phrases: ["用 \(.applicationName) 切换听译"],
                    shortTitle: "开始或暂停听译", systemImageName: "mic.fill")
        AppShortcut(intent: ForegroundListeningIntent(),
                    phrases: ["打开 \(.applicationName) 并切换听译"],
                    shortTitle: "打开并切换听译", systemImageName: "waveform")
        AppShortcut(intent: HandsFreeCallListeningIntent(),
                    phrases: ["用 \(.applicationName) 开始通话免提翻译"],
                    shortTitle: "通话免提翻译", systemImageName: "phone.fill")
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

