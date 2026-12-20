import ActivityKit
import Foundation

@MainActor
final class ControlRecordingActivity {
    private typealias Recording = Activity<ListeningActivityAttributes>
    private var activity: Recording?
    private var observer: Task<Void, Never>?
    private var authorizationObserver: Task<Void, Never>?
    private var update: Task<Void, Never>?
    private var lastState: ListeningActivityAttributes.ContentState?
    private var lastPreview: LockCaptionPreview?
    private var pendingContent: ActivityContent<ListeningActivityAttributes.ContentState>?
    private(set) var startedFromControl = false
    var sessionID: String? { activity?.attributes.sessionID }

    var permitsCapture: Bool {
        // The Live Activity is presentation state. Swiping it away, letting it
        // expire, or losing authorization must not stop an audio session that
        // was started from the Control Center tile. Explicit pause/stop calls
        // `finish`, which clears `startedFromControl`.
        return startedFromControl
    }

    static func endOrphansAtProcessLaunch() {
        let old = Recording.activities
        Task {
            for item in old { await item.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func begin(fromControl: Bool = true, onDismiss: @escaping @MainActor (String) -> Void) throws -> String {
        let authorization = ActivityAuthorizationInfo()
        guard authorization.areActivitiesEnabled else {
            throw ControlReadinessError("请在 iPhone 设置中为 VoxTranslate 开启实时活动，再从控制中心开始听译。")
        }
        let id = UUID().uuidString
        let item = try Recording.request(attributes: .init(sessionID: id),
                                         content: .init(state: .init(phase: .connecting), staleDate: nil), pushType: nil)
        activity = item
        startedFromControl = fromControl
        lastPreview = nil
        pendingContent = nil
        lastState = nil
        observer = Task {
            guard !Task.isCancelled else { return }
            // Dismissing the island changes only its presentation. A control-
            // started audio session must keep running until the user pauses it.
            if item.activityState == .dismissed || item.activityState == .ended { return }
            for await state in item.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .dismissed || state == .ended { return }
            }
        }
        authorizationObserver = Task {
            guard !Task.isCancelled else { return }
            if !authorization.areActivitiesEnabled { return }
            for await enabled in authorization.activityEnablementUpdates {
                guard !Task.isCancelled else { return }
                if !enabled { return }
            }
        }
        return id
    }

    func show(_ phase: ListeningActivityAttributes.Phase, direction: String? = nil, pending: Int = 0,
              replaying: Bool = false, simultaneous: Bool = false, preview: LockCaptionPreview? = nil,
              dialogueState: String? = nil, recognitionMode: String? = nil, speakerLocked: Bool? = nil,
              handsFree: Bool = false) {
        guard let activity else { return }
        let visible = phase == .listening ? preview : nil
        let changed = lastPreview != visible
        lastPreview = visible
        let expires = visible?.expires
        let fresh = (expires?.timeIntervalSinceNow ?? 0) > 0
        var state = ListeningActivityAttributes.ContentState(phase: phase)
        state.direction = direction.map { LockScreenCaptions.clip($0, bytes: 80) }
        state.pending = max(0, min(pending, 99))
        state.replaying = replaying
        state.simultaneous = simultaneous
        state.handsFree = handsFree
        state.dialogueState = dialogueState
        state.recognitionMode = recognitionMode
        state.speakerLocked = speakerLocked
        if fresh {
            state.original = visible?.original
            state.translated = visible?.translated
        }
        guard changed || state != lastState else { return }
        lastState = state
        pendingContent = ActivityContent(state: state, staleDate: fresh ? expires : nil)
        guard update == nil else { return }
        let id = activity.attributes.sessionID
        update = Task { [weak self] in
            while !Task.isCancelled, let self, self.sessionID == id {
                guard let content = self.pendingContent else { self.update = nil; return }
                self.pendingContent = nil
                await activity.update(content)
            }
        }
    }

    func finish(failed: Bool) {
        guard let activity else { return }
        self.activity = nil
        startedFromControl = false
        lastState = nil
        lastPreview = nil
        pendingContent = nil
        observer?.cancel()
        observer = nil
        authorizationObserver?.cancel()
        authorizationObserver = nil
        let previous = update
        previous?.cancel()
        update = nil
        Task {
            await previous?.value
            await activity.end(.init(state: .init(phase: failed ? .failed : .paused), staleDate: nil),
                               dismissalPolicy: failed ? .after(Date().addingTimeInterval(30)) : .immediate)
        }
    }
}

