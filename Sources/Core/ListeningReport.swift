import Foundation

extension MeetingLine {
    var sourceSnapshot: Self {
        var value = self
        value.translated = ""
        return value
    }
}

extension TranslationScene {
    var listeningPrompts: [String] {
        switch self {
        case .automatic: ["需要多少钱？", "什么时候开始？", "在哪里见面？"]
        case .meeting: ["会议决定了什么？", "谁负责跟进？", "截止日期是哪天？"]
        case .classroom: ["今天的重点是什么？", "作业是什么？", "作业什么时候交？"]
        case .transit: ["在哪一站下车？", "在哪一站换乘？", "末班车几点发车？"]
        case .hotel: ["押金是多少？", "房费包含早餐吗？", "最晚几点退房？"]
        case .rental: ["押金是多少？", "租金包含保险吗？", "在哪里还车？"]
        case .dining: ["需要预约吗？", "有服务费吗？", "一共多少钱？"]
        case .airport: ["登机口是哪个？", "几点登机？", "行李在哪里取？"]
        case .shopping: ["打折后多少钱？", "可以退货吗？", "可以退税吗？"]
        case .business: ["会议几点开始？", "谁负责跟进？", "截止日期是哪天？"]
        }
    }
}

/// Explicit citations, never a replacement for either side of a transcript.
struct ListeningReport: Equatable, Sendable {
    struct Change: Identifiable, Equatable, Sendable {
        let revision: SpokenRevision
        let earlier: MeetingLine?
        let current: MeetingLine
        var id: UUID { current.id }
        var sourceSnapshot: Self {
            Self(revision: revision, earlier: earlier?.sourceSnapshot, current: current.sourceSnapshot)
        }
    }

    struct Item: Identifiable, Equatable, Sendable {
        let question: ListeningQuestion
        let line: MeetingLine?
        let quote: String?
        let change: Change?
        let byModel: Bool
        var id: UUID { question.id }
    }

    let session: UUID
    var items: [Item] = []
    var changes: [Change] = []
    var totalChanges = 0
    var answered: Int { items.filter { $0.line != nil }.count }
    var hasContent: Bool { !items.isEmpty || !changes.isEmpty }
    var countLabel: String {
        let count = "\(answered)/\(items.count)"
        if totalChanges == 0 { return count }
        return items.isEmpty ? "改口 \(totalChanges)" : count + " · 改口 \(totalChanges)"
    }
}

struct ListeningEvaluation: Sendable {
    let index: Int
    let current: MeetingLine
    let previous: MeetingLine?

    var eligible: Bool { current.isIncoming && !current.replacedInReading }

    func evaluate(_ questions: [ListeningQuestion]) -> Result {
        evaluate(using: QuestionMatcher.Prepared(questions), scanRevision: true)
    }

    func evaluate(using prepared: QuestionMatcher.Prepared, scanRevision: Bool) -> Result {
        guard eligible else { return Result(row: self, evidence: [], revision: nil) }
        let previousLine = previous.flatMap { $0.isIncoming && !$0.replacedInReading ? $0 : nil }
        let change = scanRevision ? SpokenRevision.detect(previous: previousLine, current: current) : nil
        let matches = prepared.matches(current)
        return Result(row: self, evidence: matches, revision: change)
    }

    struct Result: Sendable {
        let row: ListeningEvaluation
        let evidence: [QuestionEvidence]
        let revision: SpokenRevision?
    }
}

/// A bounded, session-local index. The transcript owns the text, and a hit
/// always points back to the same confirmed line that supplied its quotation.
struct ListeningIndex: Sendable {
    static let maximumQuestions = 5
    private(set) var questions: [ListeningQuestion] = []
    private(set) var rows: [MeetingLine] = []
    private(set) var structureRevision = 0
    private var positions: [UUID: Int] = [:]
    private var rules: [UUID: [Int: QuestionEvidence]] = [:]
    private var modelHits: [UUID: [Int: QuestionEvidence]] = [:]
    private var revisions: [Int: SpokenRevision] = [:]
    private var dismissedChanges: Set<UUID> = []
    private(set) var dismissedHits: [UUID: Set<UUID>] = [:]
    private var lastEdit: UInt64 = 0
    private(set) var session: UUID?
    var hasDismissedItems: Bool { !dismissedChanges.isEmpty || dismissedHits.values.contains { !$0.isEmpty } }

    mutating func save(_ raw: String, replacing id: UUID? = nil) throws {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= ListeningQuestion.maximumCharacters else {
            throw PipelineError.message("请输入 1 到 \(ListeningQuestion.maximumCharacters) 字的问题。")
        }
        func key(_ value: String) -> String {
            value.lowercased().filter { !$0.isWhitespace && !"？?".contains($0) }
        }
        guard !key(text).isEmpty else { throw PipelineError.message("请填写具体问题。") }
        guard !questions.contains(where: { $0.id != id && key($0.text) == key(text) }) else {
            throw PipelineError.message("已经在关注这个问题。")
        }
        if let id {
            guard let position = questions.firstIndex(where: { $0.id == id }) else {
                throw PipelineError.message("这条问题已移除。")
            }
            questions[position] = ListeningQuestion(id: id, text: text)
            rules[id] = nil
            modelHits[id] = nil
            dismissedHits[id] = nil
        } else {
            guard questions.count < Self.maximumQuestions else {
                throw PipelineError.message("每次最多关注 \(Self.maximumQuestions) 个问题。")
            }
            questions.append(ListeningQuestion(text: text))
        }
    }

    mutating func remove(_ id: UUID) {
        questions.removeAll { $0.id == id }
        rules[id] = nil
        modelHits[id] = nil
        dismissedHits[id] = nil
    }

    mutating func dismiss(change id: UUID) { dismissedChanges.insert(id) }
    mutating func dismiss(question id: UUID, line: UUID) { dismissedHits[id, default: []].insert(line) }
    mutating func restoreDismissed() {
        dismissedChanges.removeAll()
        dismissedHits.removeAll()
    }

    /// Only the last edited row and its immediate successor need reevaluating.
    /// Appending a new utterance never causes a full transcript rescan.
    mutating func synchronize(_ minutes: MeetingMinutes, retainingQuestions: Bool = false) -> IndexSet {
        if session != minutes.id || structureRevision != minutes.structureRevision {
            let drafts = session == nil || session == minutes.id || retainingQuestions ? questions : []
            self = Self()
            session = minutes.id
            structureRevision = minutes.structureRevision
            questions = drafts
        }
        var changed = IndexSet()
        let oldCount = rows.count
        if minutes.lines.count > oldCount {
            for i in oldCount..<minutes.lines.count {
                let row = minutes.lines[i]
                positions[row.id] = i
                rows.append(row)
            }
            changed.insert(integersIn: oldCount..<rows.count)
        }
        if minutes.editNumber != lastEdit {
            if minutes.editNumber == (lastEdit &+ 1), let i = minutes.lastEdit, rows.indices.contains(i) {
                changed.insert(i)
                if rows.indices.contains(i + 1) && rows[i].sourceSnapshot != minutes.lines[i].sourceSnapshot {
                    changed.insert(i + 1)
                }
                replace(at: i, with: minutes.lines[i])
            } else {
                for i in 0..<oldCount where rows[i] != minutes.lines[i] {
                    replace(at: i, with: minutes.lines[i])
                }
                changed.insert(integersIn: rows.indices)
            }
            lastEdit = minutes.editNumber
        }
        return changed
    }

    private mutating func replace(at i: Int, with line: MeetingLine) {
        let old = rows[i]
        rows[i] = line
        let changedSource = old.sourceSnapshot != line.sourceSnapshot
        if changedSource {
            dismissedChanges.remove(old.id)
            if let dependent = revisions[i+1], dependent.previousID == old.id {
                dismissedChanges.remove(dependent.id)
                revisions[i+1] = nil
            }
            revisions[i] = nil
            for q in questions { dismissedHits[q.id]?.remove(old.id) }
        }
        for q in questions {
            if let hit = rules[q.id]?[i], changedSource || !line.original.contains(hit.quote) {
                rules[q.id]?[i] = nil
            }
            // A neighbour edit only affects cross-line corrections. Online or
            // delayed translations must not erase a still-valid original quote.
            if let match = modelHits[q.id]?[i],
               changedSource || !line.original.contains(match.quote) {
                modelHits[q.id]?[i] = nil
            }
        }
    }

    func row(at i: Int) -> ListeningEvaluation? {
        guard rows.indices.contains(i) else { return nil }
        return ListeningEvaluation(index: i, current: rows[i], previous: i > 0 ? rows[i-1] : nil)
    }

    mutating func receive(_ result: ListeningEvaluation.Result, scannedRevision: Bool = true) {
        let i = result.row.index
        guard let current = row(at: i), current.current == result.row.current,
              !scannedRevision || current.previous?.sourceSnapshot == result.row.previous?.sourceSnapshot else { return }
        if scannedRevision { revisions[i] = result.revision }
        for match in result.evidence { accept(match, from: current.current, byModel: false) }
    }

    mutating func accept(_ match: QuestionEvidence, from snapshot: MeetingLine, byModel: Bool) {
        guard let index = positions[match.lineID], rows[index].isIncoming, !rows[index].replacedInReading,
              questions.contains(where: { $0.id == match.questionID }),
              !match.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // The semantic pass sees the source only. An arriving translation is
        // harmless, whereas a changed word, speaker, direction or ID isn't.
        var expected = snapshot
        if byModel {
            guard snapshot.original.contains(match.quote) else { return }
            expected.translated = rows[index].translated
        } else if !snapshot.original.contains(match.quote) && !snapshot.translated.contains(match.quote) { return }
        guard rows[index] == expected else { return }
        if byModel { modelHits[match.questionID, default: [:]][index] = match }
        else { rules[match.questionID, default: [:]][index] = match }
    }

    private func change(at i: Int) -> ListeningReport.Change? {
        guard let change = revisions[i], !dismissedChanges.contains(change.id),
              rows.indices.contains(i), rows[i].id == change.id else { return nil }
        let earlier = !change.sameLine && i > 0 ? rows[i-1] : nil
        guard change.sameLine || earlier?.id == change.previousID else { return nil }
        return ListeningReport.Change(revision: change, earlier: earlier, current: rows[i])
    }

    func report() -> ListeningReport {
        var report = ListeningReport(session: session ?? UUID())
        let active = revisions.keys.filter { !dismissedChanges.contains(rows[$0].id) }.sorted(by: >)
        report.totalChanges = active.count
        report.changes = active.prefix(40).compactMap { change(at: $0) }
        report.items = questions.map { question in
            let matches = rules[question.id] ?? [:]
            let semantic = modelHits[question.id] ?? [:]
            let hidden = dismissedHits[question.id] ?? []
            let best = matches.keys.lazy.filter { !hidden.contains(rows[$0].id) }.max()
            let alternative = semantic.keys.lazy.filter { !hidden.contains(rows[$0].id) }.max()
            let i = max(best ?? -1, alternative ?? -1)
            guard i >= 0, let hit = matches[i] ?? semantic[i] else {
                return ListeningReport.Item(question: question, line: nil, quote: nil, change: nil, byModel: false)
            }
            // A single ASR window may contain unrelated sentences (breakfast
            // included, then a deposit correction). Never replace one with the other.
            func linked(_ value: String, _ kind: KeyInformationKind) -> Bool {
                return QuestionMatcher.links(question, quote: hit.quote, value: value,
                                             kind: kind, semantic: matches[i] == nil,
                                             translatedQuote: !rows[i].original.contains(hit.quote))
            }
            var correction = change(at: i).flatMap { item -> ListeningReport.Change? in
                let revision = item.revision
                if revision.sameLine && linked(revision.oldValue, revision.kind) { return item }
                return linked(revision.newValue, revision.kind) ? item : nil
            }
            if let following = change(at: i + 1), following.earlier?.id == hit.lineID,
               linked(following.revision.oldValue, following.revision.kind) {
                correction = following
            }
            return ListeningReport.Item(question: question, line: rows[i], quote: hit.quote,
                                        change: correction, byModel: matches[i] == nil)
        }
        return report
    }
}

/// Frozen at the moment the user opens or ends a meeting. Finishing any
/// outstanding matches belongs to the snapshot, never to a new capture.
struct ListeningSnapshot: Sendable {
    let initial: ListeningReport
    private let unfinished: ListeningIndex?
    private let pending: IndexSet
    var needsScan: Bool { !pending.isEmpty }

    init(index: ListeningIndex, pending: IndexSet) {
        initial = index.report()
        unfinished = pending.isEmpty ? nil : index
        self.pending = pending
    }

    func resolve() async throws -> ListeningReport {
        guard var work = unfinished else { return initial }
        let prepared = QuestionMatcher.Prepared(work.questions)
        for position in pending.reversed() {
            try Task.checkCancellation()
            if let row = work.row(at: position) {
                work.receive(row.evaluate(using: prepared, scanRevision: true))
            }
        }
        try Task.checkCancellation()
        return work.report()
    }
}
