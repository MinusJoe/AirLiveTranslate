import ActivityKit
import AppIntents
import Foundation

enum ListeningControlIdentity {
    // Keep this stable so previously added Control Center tiles can reload.
    static let kind = "AirLive.ListeningControl"
    static let symbol = "mic.fill"
    static let openKind = "AirLive.OpenApp"
    static let openSymbol = "arrow.up.forward.app.fill"
}

struct ListeningActivityAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable {
        case connecting, buffering, listening, paused, failed
        var title: String {
            switch self {
            case .connecting: return "正在连接音频"
            case .buffering: return "已收音，正在准备识别"
            case .listening: return "正在听译"
            case .paused: return "听译已暂停"
            case .failed: return "听译已停止，请检查 VoxTranslate"
            }
        }
    }
    struct ContentState: Codable, Hashable {
        let phase: Phase
        // Optional for compatibility with an in-flight activity after upgrade.
        var direction: String?
        var pending: Int?
        var replaying: Bool?
        var original: String?
        var translated: String?
        var simultaneous: Bool?
        var handsFree: Bool? = nil
        var dialogueState: String?
        var recognitionMode: String?
        var speakerLocked: Bool?
        var icon: String {
            if dialogueState != nil { return speakerLocked == true ? "person.crop.circle.badge.checkmark" : "person.2.fill" }
            if handsFree == true { return "phone.fill" }
            return replaying == true ? "headphones" : "waveform"
        }

        var label: String {
            if let dialogueState { return dialogueState }
            guard phase == .listening else { return phase.title }
            if handsFree == true { return "通话免提翻译" }
            if replaying == true { return "补听中 · 继续收音" }
            return "听译"
        }
    }
    let sessionID: String
}

private enum ControlHostError: LocalizedError {
    case unavailable
    var errorDescription: String? { "系统未能连接 VoxTranslate，请重新点按控件。" }
}

// A separate identifier keeps this widget action out of the Shortcuts catalog.
struct ControlListeningIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "切换麦克风听译"
    static let isDiscoverable = false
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
        try await TranslationViewModel.shared.toggleFromControl(origin: .tile) { remote in
            try await requestConfirmation(dialog: ToggleListeningIntent.confirmation(for: remote))
        }
        #endif
    }
}

// An independent foreground control. It never asks for microphone access,
// creates an activity, or changes an ongoing session.
struct OpenAirLiveIntent: AppIntent {
    static let title: LocalizedStringResource = "打开 VoxTranslate"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let isDiscoverable = false
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor func perform() async throws -> some IntentResult {
        #if !AIRLIVE_CONTROL_EXTENSION
        TranslationViewModel.shared.recordOpenControl()
        #endif
        return .result()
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

