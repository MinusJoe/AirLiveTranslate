import SwiftUI
import WidgetKit

@main
struct AirPodsTranslatorApp: App {
    @AppStorage(AirLiveTypeface.key) private var typeface = AirLiveTypeface.standard
    @Environment(\.scenePhase) private var scenePhase
    init() { CaptionSize.prepare() }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.airLiveTypeface, typeface)
                .fontDesign(typeface.design)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active,
                  let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }
            let defaults = UserDefaults.standard
            let key = "control.lastReloadedBuild"
            guard defaults.string(forKey: key) != build else { return }
            ControlCenter.shared.reloadControls(ofKind: ListeningControlIdentity.kind)
            defaults.set(build, forKey: key)
        }
    }
}
