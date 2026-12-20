import SwiftUI
import UIKit

@MainActor
final class ListeningAlerts {
    private var filter = CaptionAlertFilter()

    func receive(_ line: MeetingLine) {
        let prefs = UserDefaults.standard
        guard prefs.bool(forKey: "assist.haptic"), UIApplication.shared.applicationState == .active,
              filter.accepts(line, names: prefs.string(forKey: "assist.keywords") ?? "",
                             travel: prefs.object(forKey: "assist.travel") as? Bool ?? true,
                             now: ProcessInfo.processInfo.systemUptime) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}

struct ListeningAssistSection: View {
    @AppStorage("assist.volume") private var volume = false
    @AppStorage("assist.haptic") private var haptic = false
    @AppStorage("assist.travel") private var travel = true
    @AppStorage("assist.keywords") private var keywords = ""

    var body: some View {
        Section {
            Toggle("智能耳机音量", isOn: $volume)
            Toggle("关键词振动", isOn: $haptic)
            if haptic {
                Toggle("金额、时间和登机口", isOn: $travel)
                TextField("姓名或关键词，用逗号分隔", text: $keywords, axis: .vertical)
                    .lineLimit(1...3).onChange(of: keywords) { keywords = String(keywords.prefix(500)) }
            }
        } header: { AudioSectionTitle("听译与面对面") } footer: {
            if volume { Text("安静时降低译音，嘈杂时恢复到当前音量。") }
            if haptic { Text("在前台提醒，同一句只振动一次。") }
        }.surfaceRow()
    }
}
