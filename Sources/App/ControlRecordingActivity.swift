import ActivityKit
import Foundation

@MainActor
final class ControlRecordingActivity {
    private typealias Recording = Activity<ListeningActivityAttributes>
    private var activity: Recording?
    private var observer: Task<Void, Never>?
    private var authorizationObserver: Task<Void, Never>?
    private var update: Task<Void, Never>?
    var sessionID: String? { activity?.attributes.sessionID }

    var permitsCapture: Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, let activity else { return false }
        return activity.activityState == .active || activity.activityState == .stale
    }

    static func endOrphansAtProcessLaunch() {
        let old = Recording.activities
        Task {
            for item in old { await item.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func begin(onDismiss: @escaping @MainActor (String) -> Void) throws -> String {
        let authorization = ActivityAuthorizationInfo()
        guard authorization.areActivitiesEnabled else {
            throw ControlReadinessError("请在 iPhone 设置中为 DuoWave 开启实时活动，再从控制中心开始听译。")
        }
        let id = UUID().uuidString
        let item = try Recording.request(attributes: .init(sessionID: id),
                                         content: .init(state: .init(phase: .connecting), staleDate: nil), pushType: nil)
        activity = item
        observer = Task {
            guard !Task.isCancelled else { return }
            if item.activityState == .dismissed || item.activityState == .ended { onDismiss(id); return }
            for await state in item.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .dismissed || state == .ended { onDismiss(id); return }
            }
        }
        authorizationObserver = Task {
            guard !Task.isCancelled else { return }
            if !authorization.areActivitiesEnabled { onDismiss(id); return }
            for await enabled in authorization.activityEnablementUpdates {
                guard !Task.isCancelled else { return }
                if !enabled { onDismiss(id); return }
            }
        }
        return id
    }

    func show(_ phase: ListeningActivityAttributes.Phase) {
        guard let activity else { return }
        let previous = update
        update = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await activity.update(.init(state: .init(phase: phase), staleDate: nil))
        }
    }

    func finish(failed: Bool) {
        guard let activity else { return }
        self.activity = nil
        observer?.cancel()
        observer = nil
        authorizationObserver?.cancel()
        authorizationObserver = nil
        let previous = update
        update = nil
        Task {
            await previous?.value
            await activity.end(.init(state: .init(phase: failed ? .failed : .paused), staleDate: nil),
                               dismissalPolicy: failed ? .after(Date().addingTimeInterval(30)) : .immediate)
        }
    }
}
