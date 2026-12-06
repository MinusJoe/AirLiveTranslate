import SwiftUI

@main
struct AirPodsTranslatorApp: App {
    @AppStorage(AirLiveTypeface.key) private var typeface = AirLiveTypeface.standard
    init() { CaptionSize.prepare() }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.airLiveTypeface, typeface)
                .fontDesign(typeface.design)
        }
    }
}
