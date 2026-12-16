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
    @Published private(set) var analyzing: UUID?
    @Published private(set) var analysisError: (id: UUID, text: String)?
    private var analysisTask: Task<Void, Never>?
    private var analysisToken = UUID()
    private let defaults: UserDefaults
    private let disk: DialogueHistoryFiles
    private var tail: Task<Void, Never>?
    private var tickets: [UUID: UUID] = [:]
    private var failed: [UUID: MeetingMinutes] = [:]
    private var current: UUID?
    @Published private(set) var active: UUID?
    private var baseline: SavedDialogue?
    func saves(_ id: UUID) -> Bool { enabled && current == id && active == id }

    func available(_ record: SavedDialogue) -> Bool {
        !deleting && record.id != active && tickets[record.id] == nil && conversations.contains(record)
    }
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

    func begin(_ id: UUID, resuming: SavedDialogue? = nil) {
        if analyzing == id { cancelAnalysis() }
        baseline = resuming
        if resuming != nil { conversations.removeAll { $0.id == id } }
        active = id
        current = enabled ? id : nil
        lastCheckpoint = nil
    }

    /// The list shows only completed conversations. A protected checkpoint
    /// can still be recovered on next launch after an unexpected termination.
    func observe(_ minutes: MeetingMinutes, force: Bool = false) {
        guard current == minutes.id else { return }
        guard enabled else { disableCurrent(); return }
        if minutes.lines.isEmpty {
            if minutes.structureRevision > 0 { schedule(minutes) }
            return
        }
        if active == minutes.id {
            let now = ProcessInfo.processInfo.systemUptime
            if !force, let lastCheckpoint, now - lastCheckpoint < 8 { return }
            lastCheckpoint = now
        }
        schedule(minutes)
    }

    func finish(_ minutes: MeetingMinutes) {
        guard active == minutes.id else { return }
        if !enabled { disableCurrent() }
        active = nil
        defer { baseline = nil }
        if current == nil, let baseline, !conversations.contains(where: { $0.id == baseline.id }) {
            conversations.append(baseline)
            conversations.sort { $0.started > $1.started }
        }
        guard !minutes.lines.isEmpty || minutes.structureRevision > 0 else { current = nil; return }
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
        if let baseline {
            enqueue { [self] in
                let prior = MeetingMinutes(resuming: baseline)
                do { try await disk.saveRecord(baseline) } catch { failed[id] = prior }
                updateWarning()
            }
            return
        }
        enqueue { [self] in
            let removed = await disk.remove([id])
            if !removed.contains(id) { unreadable.insert(id) }
            updateWarning()
        }
    }

    private func schedule(_ minutes: MeetingMinutes) {
        let id = minutes.id
        let ticket = UUID()
        let prior = baseline ?? conversations.first(where: { $0.id == id })
        tickets[id] = ticket
        enqueue { [self] in
            guard tickets[id] == ticket else { return }
            let snapshot: SavedDialogue?
            do {
                if minutes.lines.isEmpty || minutes.lines.allSatisfy(\.replacedInReading) {
                    let removed = await disk.remove([id])
                    guard removed.contains(id) else { throw CocoaError(.fileWriteUnknown) }
                    snapshot = nil
                } else {
                    if let prior, prior.facts != nil, var next = SavedDialogue(minutes),
                       DialogueAIInput(prior) == DialogueAIInput(next) {
                        next.facts = prior.facts
                        next.factsModel = prior.factsModel
                        try await disk.saveRecord(next)
                        snapshot = next
                    } else { snapshot = try await disk.write(minutes) }
                }
                guard tickets[id] == ticket else { return }
                failed[id] = nil
                unreadable.remove(id)
            } catch {
                guard tickets[id] == ticket else { return }
                failed[id] = minutes
                snapshot = SavedDialogue(minutes)
            }
            tickets[id] = nil
            if snapshot == nil && failed[id] == nil { conversations.removeAll { $0.id == id } }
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

    func replace(_ old: SavedDialogue, with minutes: MeetingMinutes) async -> Bool {
        guard old.id == minutes.id, available(old), let next = SavedDialogue(minutes) else { return false }
        cancelIfAnalyzing(old.id)
        deleting = true
        defer { deleting = false }
        return await withCheckedContinuation { completion in
            enqueue { [self] in
                guard conversations.contains(old), tickets[old.id] == nil, active != old.id else {
                    completion.resume(returning: false)
                    return
                }
                do {
                    try await disk.saveRecord(next)
                    failed[old.id] = nil
                    if let index = conversations.firstIndex(where: { $0.id == old.id }) {
                        conversations[index] = next
                    }
                    updateWarning()
                    completion.resume(returning: true)
                } catch { completion.resume(returning: false) }
            }
        }
    }

    func cancelIfAnalyzing(_ id: UUID) {
        if analyzing == id { cancelAnalysis() }
    }

    func cancelAnalysis() {
        analysisToken = UUID()
        analysisTask?.cancel()
        analysisTask = nil
        analyzing = nil
    }

    func extract(_ record: SavedDialogue, service: MeetingConnection, preferences: MeetingModelPreferences) {
        guard available(record), preferences.dialogueAssistant == service, analyzing == nil else { return }
        let input = DialogueAIInput(record)
        let token = UUID()
        analysisToken = token
        analyzing = record.id
        analysisError = nil
        analysisTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if analysisToken == token { analyzing = nil; analysisTask = nil }
            }
            @MainActor func current() -> Bool {
                !Task.isCancelled && self.analysisToken == token && preferences.dialogueAssistant == service &&
                    self.conversations.contains(where: { $0.id == record.id && DialogueAIInput($0) == input })
            }
            do {
                var facts = [DialogueFact]()
                for chunk in try input.chunks() {
                    guard current() else { return }
                    let raw = try await ConfiguredAssistant.complete(connection: service, instructions: DialogueAIInput.factPrompt,
                                                                    input: chunk.encoded())
                    guard current() else { return }
                    let result = try ConfiguredAssistant.decode(FactResponse.self, from: raw)
                    facts.append(contentsOf: chunk.verified(result))
                }
                guard current() else { return }
                guard !facts.isEmpty else { throw PipelineError.message("未找到可核对的关键信息。") }
                let verified = facts
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    self.enqueue { [self] in
                        guard self.analysisToken == token, preferences.dialogueAssistant == service,
                              let index = self.conversations.firstIndex(where: { $0.id == record.id }),
                              DialogueAIInput(self.conversations[index]) == input else {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        var updated = self.conversations[index]
                        updated.facts = verified
                        updated.factsModel = service.model
                        do {
                            try await self.disk.saveRecord(updated)
                            if let i = self.conversations.firstIndex(where: { $0.id == record.id }), self.active != record.id {
                                self.conversations[i] = updated
                            }
                            continuation.resume()
                        } catch { continuation.resume(throwing: error) }
                    }
                }
            } catch {
                if analysisToken == token && !Task.isCancelled {
                    analysisError = (record.id, (error as? PipelineError)?.localizedDescription ?? "提取失败，请重试。")
                }
            }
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
        if let analyzing, targets.contains(analyzing) { cancelAnalysis() }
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
