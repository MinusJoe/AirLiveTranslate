import Combine
import Foundation

/// One owner per dialogue coordinator. Queue whole-session snapshots off the
/// main actor and serialize disk operations, including deletes and retries.
@MainActor
final class DialogueHistoryStore: ObservableObject {
    @Published private(set) var conversations: [SavedDialogue] = []
    @Published private(set) var loading = false
    @Published private(set) var deleting = false
    @Published private(set) var warning = ""
    @Published private(set) var unreadable: Set<UUID> = []
    private let defaults: UserDefaults
    private let disk: DialogueHistoryFiles
    private var tail: Task<Void, Never>?
    private var tickets: [UUID: UUID] = [:]
    private var failed: [UUID: MeetingMinutes] = [:]
    private var current: UUID?
    private var active: UUID?
    private var lastCheckpoint: TimeInterval?
    private var loaded = false
    private var loadFailed = false
    private var deleteFailed = false

    init(defaults: UserDefaults, folder: URL? = nil) {
        self.defaults = defaults
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        disk = DialogueHistoryFiles(folder: folder ?? base.appendingPathComponent("DuoWave/Conversations", isDirectory: true))
    }

    var ids: Set<UUID> { Set(conversations.map(\.id)).union(unreadable) }
    var canRetry: Bool { loadFailed || !failed.isEmpty || !unreadable.isEmpty }
    private var enabled: Bool { defaults.object(forKey: "desk.saveHistory") as? Bool ?? true }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await operation()
        }
    }

    func flush() async { await tail?.value }

    func load(force: Bool = false) {
        guard !loading, force || !loaded else { return }
        loading = true
        enqueue { [self] in
            defer { loading = false; updateWarning() }
            do {
                let listing = try await disk.load()
                var index = Dictionary(uniqueKeysWithValues: listing.items.map { ($0.id, $0) })
                for (id, snapshot) in failed { index[id] = SavedDialogue(snapshot) }
                conversations = index.values.filter { $0.id != active }.sorted { $0.started > $1.started }
                unreadable = listing.unreadable.subtracting(index.keys).filter { $0 != active }
                loaded = true
                loadFailed = false
            } catch { loadFailed = true }
        }
    }

    func begin(_ id: UUID) {
        active = id
        current = enabled ? id : nil
        lastCheckpoint = nil
    }

    /// The list shows only completed conversations. A protected checkpoint
    /// can still be recovered on next launch after an unexpected termination.
    func observe(_ minutes: MeetingMinutes, force: Bool = false) {
        guard current == minutes.id, !minutes.lines.isEmpty else { return }
        guard enabled else { disableCurrent(); return }
        if active == minutes.id {
            let now = ProcessInfo.processInfo.systemUptime
            if !force, let lastCheckpoint, now - lastCheckpoint < 8 { return }
            lastCheckpoint = now
        }
        schedule(minutes)
    }

    func finish(_ minutes: MeetingMinutes) {
        guard active == minutes.id else { return }
        active = nil
        guard !minutes.lines.isEmpty else { current = nil; return }
        observe(minutes, force: true)
    }

    /// Disabling history never deletes a previously completed conversation.
    /// Explicitly turning it back on starts saving with the next session.
    func disableCurrent() {
        guard let id = current else { return }
        current = nil
        guard active == id else { return }
        tickets[id] = nil
        failed[id] = nil
        enqueue { [self] in
            let removed = await disk.remove([id])
            if !removed.contains(id) { unreadable.insert(id) }
            updateWarning()
        }
    }

    private func schedule(_ minutes: MeetingMinutes) {
        let id = minutes.id
        let ticket = UUID()
        tickets[id] = ticket
        enqueue { [self] in
            guard tickets[id] == ticket else { return }
            let snapshot: SavedDialogue?
            do {
                snapshot = try await disk.write(minutes)
                guard tickets[id] == ticket else { return }
                failed[id] = nil
                unreadable.remove(id)
            } catch {
                guard tickets[id] == ticket else { return }
                failed[id] = minutes
                snapshot = SavedDialogue(minutes)
            }
            tickets[id] = nil
            if let snapshot, id != active {
                if let index = conversations.firstIndex(where: { $0.id == id }) {
                    conversations[index] = snapshot
                } else {
                    conversations.insert(snapshot, at: 0)
                    conversations.sort { $0.started > $1.started }
                }
            }
            updateWarning()
        }
    }

    func retry() {
        for item in failed.values where tickets[item.id] == nil { schedule(item) }
        if loadFailed || !unreadable.isEmpty { load(force: true) }
    }

    func remove(_ selection: Set<UUID>) async -> Set<UUID> {
        guard !deleting else { return [] }
        let targets = ids.intersection(selection).filter { $0 != active }
        guard !targets.isEmpty else { return [] }
        deleting = true
        defer { deleting = false }
        return await withCheckedContinuation { continuation in
            enqueue { [self] in
                let removed = await disk.remove(targets)
                // Invalidate a translation, edit or retry queued during deletion.
                for id in removed {
                    if current == id { current = nil }
                    tickets[id] = nil
                    failed[id] = nil
                    unreadable.remove(id)
                }
                conversations.removeAll { removed.contains($0.id) }
                deleteFailed = removed != targets
                updateWarning()
                continuation.resume(returning: removed)
            }
        }
    }

    private func updateWarning() {
        if deleteFailed { warning = "部分对话未删除，请解锁后重试。" }
        else if !failed.isEmpty { warning = "部分对话尚未写入本机，请解锁后重试。" }
        else if loadFailed || !unreadable.isEmpty { warning = "部分对话暂时无法读取，请解锁后重试。" }
        else { warning = "" }
    }
}
