import ActivityKit
import AppIntents
import Foundation

enum ListeningControlIdentity {
    // Keep this stable so previously added Control Center tiles can reload.
    static let kind = "AirLive.ListeningControl"
    static let symbol = "mic.fill"
}

struct ListeningActivityAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable {
        case connecting, buffering, listening, paused, failed
        var title: String {
            switch self {
            case .connecting: return "正在连接麦克风"
            case .buffering: return "已收音，正在准备识别"
            case .listening: return "正在听译"
            case .paused: return "听译已暂停"
            case .failed: return "听译已停止，请检查 AirLive"
            }
        }
    }
    struct ContentState: Codable, Hashable { let phase: Phase }
    let sessionID: String
}

private enum ControlHostError: LocalizedError {
    case unavailable
    var errorDescription: String? { "系统未能连接 AirLive，请重新点按控件。" }
}

struct ToggleListeningIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "开始或暂停实时听译"
    static let supportedModes: IntentModes = .background
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor func perform() async throws -> some IntentResult {
        try await toggle()
        return .result()
    }

    @MainActor private func toggle() async throws {
        #if AIRLIVE_CONTROL_EXTENSION
        throw ControlHostError.unavailable
        #else
        try await TranslationViewModel.shared.toggleFromControl { connection in
            let dialog: IntentDialog
            if let connection {
                dialog = "请告知在场人员。本次待译文字会发送至 \(connection.baseURL)，使用 \(connection.model)。开始听译？"
            } else {
                dialog = "从控制中心开始时会使用麦克风在本机听译。每次开始前请告知在场人员。启用并开始？"
            }
            try await requestConfirmation(dialog: dialog)
        }
        #endif
    }
}

struct PauseListeningIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "暂停这次听译"
    static let supportedModes: IntentModes = .background
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static let isDiscoverable = false
    @Parameter(title: "听译会话") var sessionID: String

    init() {}
    init(sessionID: String) { self.sessionID = sessionID }
    @MainActor func perform() async throws -> some IntentResult {
        try pause()
        return .result()
    }

    @MainActor private func pause() throws {
        #if AIRLIVE_CONTROL_EXTENSION
        throw ControlHostError.unavailable
        #else
        TranslationViewModel.shared.pauseFromActivity(sessionID)
        #endif
    }
}
