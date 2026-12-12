import SwiftUI
import WidgetKit
import AppIntents

// The system Shortcuts control can invoke the host even if the custom tile
// has not rendered. Use exactly the same permission and session checks.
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
            ControlCenter.shared.reloadControls(ofKind: ListeningControlIdentity.kind)
            defaults.set(version, forKey: key)
        }
    }
}
