import Foundation
import Combine

/// The two capture owners each have a separate, memory-only notebook.
/// Edits only revisit the affected sentence and its immediate neighbour.
@MainActor
final class ListeningNotebook: ObservableObject, Identifiable {
    @Published private(set) var report = ListeningReport(session: UUID())
    @Published private(set) var matching = false
    @Published private(set) var checking = false
    @Published private(set) var notice = ""
    @Published private(set) var hasDismissedItems = false
    private var index = ListeningIndex()
    private var pending = IndexSet()
    // Unprocessed prefix size by question. Live rows always run first.
    private var backfills: [UUID: Int] = [:]
    private var worker: Task<Void, Never>?
    private var lookup: Task<Void, Never>?
    private var generation = UUID()
    private var queryID = UUID()

    deinit {
        worker?.cancel()
        lookup?.cancel()
    }

    func observe(_ minutes: MeetingMinutes, retainingQuestions: Bool = false) {
        let reset = index.session != minutes.id || index.structureRevision != minutes.structureRevision
        if reset { invalidate() }
        let changed = index.synchronize(minutes, retainingQuestions: retainingQuestions)
        guard reset || !changed.isEmpty else { return }
        pending.formUnion(changed)
        // Remove obsolete suggestions immediately, even if matching is busy.
        if reset || minutes.lastEdit.map({ changed.contains($0) }) == true { publish() }
        process()
    }

    func resume(_ minutes: MeetingMinutes) {
        invalidate()
        index = ListeningIndex()
        observe(minutes)
    }

    func save(_ question: String, replacing id: UUID? = nil) throws {
        try index.save(question, replacing: id)
        invalidate(clearWork: false)
        if !index.rows.isEmpty, let changed = id ?? index.questions.last?.id {
            backfills[changed] = index.rows.count
        }
        publish()
        process()
    }

    func remove(_ id: UUID) {
        index.remove(id)
        backfills[id] = nil
        cancelLookup()
        publish()
    }

    func dismiss(_ item: ListeningReport.Item) {
        guard let line = item.line else { return }
        index.dismiss(question: item.id, line: line.id)
        publish()
    }

    func dismiss(_ change: ListeningReport.Change) {
        index.dismiss(change: change.id)
        publish()
    }

    func restoreDismissed() {
        index.restoreDismissed()
        publish()
    }

    func cancelLookup() {
        queryID = UUID()
        lookup?.cancel()
        lookup = nil
        checking = false
        notice = ""
    }

    private func publish() {
        let snapshot = index.report()
        if report != snapshot { report = snapshot }
        if hasDismissedItems != index.hasDismissedItems { hasDismissedItems = index.hasDismissedItems }
    }

    private func invalidate(clearWork: Bool = true) {
        generation = UUID()
        worker?.cancel()
        worker = nil
        if clearWork {
            pending.removeAll()
            backfills.removeAll()
        }
        if matching { matching = false }
        cancelLookup()
    }

    private func process() {
        guard worker == nil, !pending.isEmpty || !backfills.isEmpty else { return }
        let token = generation
        if !backfills.isEmpty || pending.count > 32 { matching = true }
        worker = Task { [weak self] in
            while !Task.isCancelled, let self, self.generation == token {
                let search = self.pending.isEmpty ? self.backfills.first : nil
                let positions: [Int]
                if let search {
                    positions = Array((max(0, search.value - 32)..<search.value).reversed())
                } else { positions = Array(self.pending.reversed().prefix(32)) }
                let batch = positions.compactMap { self.index.row(at: $0) }
                if batch.isEmpty {
                    self.worker = nil
                    if self.matching { self.matching = false }
                    return
                }
                let questions = self.index.questions.filter { search == nil || $0.id == search?.key }
                let task = Task.detached(priority: .utility) {
                    let prepared = QuestionMatcher.Prepared(questions)
                    var result: [ListeningEvaluation.Result] = []
                    for row in batch {
                        if Task.isCancelled { break }
                        result.append(row.evaluate(using: prepared, scanRevision: search == nil))
                    }
                    return result
                }
                let results = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled, self.generation == token else { return }
                for result in results {
                    let i = result.row.index
                    guard let row = self.index.row(at: i),
                          row.current == result.row.current,
                          search != nil || row.previous?.sourceSnapshot == result.row.previous?.sourceSnapshot else { continue }
                    self.index.receive(result, scannedRevision: search == nil)
                    if search == nil { self.pending.remove(i) }
                }
                if let search, self.backfills[search.key] != nil {
                    let remaining = search.value - batch.count
                    self.backfills[search.key] = remaining > 0 ? remaining : nil
                }
                // Backfills run newest first. Older evidence is useful when
                // ignoring a match but does not change an already visible hit.
                let filled = search.map { request in
                    self.report.items.contains { $0.id == request.key && $0.line != nil }
                } ?? false
                if !filled && results.contains(where: { $0.revision != nil || !$0.evidence.isEmpty }) { self.publish() }
                await Task.yield()
            }
        }
    }

    func snapshot(_ minutes: MeetingMinutes) -> MeetingMinutes {
        guard index.session == minutes.id else { return minutes }
        var stillNeeded = pending
        if let count = backfills.values.max() { stillNeeded.insert(integersIn: 0..<count) }
        return minutes.including(ListeningSnapshot(index: index, pending: stillNeeded))
    }

    func findMore(using connection: MeetingConnection, preferences: MeetingModelPreferences) {
        guard !checking, !matching, connection == preferences.assistant else { return }
        let questions = report.items.filter { $0.line == nil }.map(\.question)
        let lines = index.rows.suffix(24).filter { $0.isIncoming && !$0.replacedInReading }
        guard !questions.isEmpty, !lines.isEmpty else { notice = "暂无可补查的新内容。"; return }
        cancelLookup()
        let token = queryID
        let ignored = index.dismissedHits
        checking = true
        lookup = Task { [weak self] in
            guard preferences.assistant == connection else { self?.cancelLookup(); return }
            let matches = try? await QuestionEvidenceService.supplement(questions: questions, lines: lines, excluding: ignored, connection: connection)
            guard let self, self.queryID == token, !Task.isCancelled else { return }
            self.checking = false
            self.lookup = nil
            let before = self.report.answered
            guard preferences.assistant == connection else { return }
            guard let matches else { self.notice = "在线补查未完成，已保留本机线索。"; return }
            for match in matches {
                guard let line = lines.first(where: { $0.id == match.lineID }) else { continue }
                self.index.accept(match, from: line, byModel: true)
            }
            self.publish()
            let found = self.report.answered - before
            self.notice = found > 0 ? "补查找到 \(found) 条线索。" : "最近的发言里没有找到更多可核对的原句。"
        }
    }
}
