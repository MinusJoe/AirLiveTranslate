import Foundation

struct MeetingLine: Identifiable, Equatable, Sendable {
    let id: UUID
    let time: Date
    var original: String
    var translated = ""
    var participant: String?
    var sourceLanguage: AppLanguage?
    var targetLanguage: AppLanguage?
    var homeLanguage: AppLanguage = .chinese
    var separateReadingTurn = false
    var replacedInReading = false
    // An outgoing prompt should never answer a question about the other party.
    var isIncoming = true
}

enum MeetingFactKind: String, CaseIterable {
    case point = "讨论要点", decision = "会议决定", action = "待办事项"
}

struct MeetingFact {
    let kind: MeetingFactKind
    let text: String
    let source: Int
    let quote: String
}

struct MeetingFindings {
    private var facts: [MeetingFact] = []
    private var seen: Set<String> = []
    private var rejected = false

    mutating func add(_ fact: MeetingFact, from minutes: MeetingMinutes, allowedSources: Set<Int>) {
        let quote = fact.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = fact.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowedSources.contains(fact.source), fact.source > 0, fact.source <= minutes.lines.count,
              !text.isEmpty, !quote.isEmpty, minutes.lines[fact.source - 1].original.contains(quote) else {
            rejected = true
            return
        }
        if seen.insert(fact.kind.rawValue + "\n" + text).inserted { facts.append(fact) }
    }

    var formatted: String {
        var sections = MeetingFactKind.allCases.compactMap { kind -> String? in
            let items = facts.filter { $0.kind == kind }
            guard !items.isEmpty else { return nil }
            return ([kind.rawValue] + items.map { "• \($0.text) [\($0.source)]" }).joined(separator: "\n")
        }
        if sections.isEmpty { sections.append("从这些定稿发言中未提取到可核对的要点。") }
        if rejected { sections.append("部分生成内容未能对应原文引用，已略去。") }
        return sections.joined(separator: "\n\n")
    }
}

struct MeetingMinutes: Identifiable, Sendable {
    let id: UUID
    private(set) var structureRevision = 0
    private(set) var lines: [MeetingLine] = []
    private(set) var omitted = 0
    private(set) var attributionRevision = 0
    private(set) var editNumber: UInt64 = 0
    private(set) var lastEdit: Int?
    // Populated only on a local inspection snapshot. The normal export
    // and model prompts never read the user's questions.
    private(set) var listeningSnapshot: ListeningSnapshot?
    private var positions: [UUID: Int] = [:]
    private var pending: [UUID: MeetingLine] = [:]
    private let limit: Int

    init(limit: Int = 10_000) { id = UUID(); self.limit = limit }

    init(resuming saved: SavedDialogue) {
        id = saved.id
        limit = 10_000
        omitted = saved.omitted
        for turn in saved.turns { confirm(turn.meetingLine) }
    }

    mutating func removeTurn(_ id: UUID) -> MeetingLine? {
        guard let index = positions[id] else { return nil }
        let row = lines.remove(at: index)
        positions[id] = nil
        for i in index..<lines.count { positions[lines[i].id] = i }
        structureRevision += 1
        attributionRevision += 1
        touched(index)
        return row
    }

    mutating func restoreTurn(_ row: MeetingLine, at index: Int) {
        guard positions[row.id] == nil, lines.count < limit else { return }
        let slot = min(lines.count, max(0, index))
        lines.insert(row, at: slot)
        for i in slot..<lines.count { positions[lines[i].id] = i }
        structureRevision += 1
        attributionRevision += 1
        touched(slot)
    }

    private mutating func touched(_ index: Int) {
        editNumber &+= 1
        lastEdit = index
    }

    func including(_ review: ListeningSnapshot) -> MeetingMinutes {
        var snapshot = self
        if review.initial.session == id && (review.initial.hasContent || review.needsScan) {
            snapshot.listeningSnapshot = review
        }
        return snapshot
    }

    mutating func ingest(_ batch: CommitBatch, audioOrigin: Date, source: AppLanguage? = nil, target: AppLanguage? = nil) {
        for id in batch.revisedIDs { pending.removeValue(forKey: id) }
        for id in batch.confirmedIDs {
            if let line = pending.removeValue(forKey: id) { confirm(line) }
        }
        for item in batch.segments {
            let segment = item.segment
            let line = MeetingLine(id: segment.id, time: audioOrigin.addingTimeInterval(segment.start), original: segment.text,
                                   sourceLanguage: source ?? segment.sourceLanguage, targetLanguage: target)
            if item.isProvisional { pending[segment.id] = line }
            else { confirm(line) }
        }
    }

    private mutating func confirm(_ line: MeetingLine) {
        guard positions[line.id] == nil else { return }
        guard lines.count < limit else { omitted += 1; return }
        positions[line.id] = lines.count
        lines.append(line)
    }

    mutating func setTranslation(_ text: String, for id: UUID, replacingOriginalWith correction: String? = nil) {
        if let index = positions[id] {
            if let correction, !correction.isEmpty, lines[index].original != correction {
                lines[index].original = correction
                attributionRevision += 1
            } else if lines[index].translated == text { return }
            lines[index].translated = text
            touched(index)
        }
        else {
            if let correction, !correction.isEmpty { pending[id]?.original = correction }
            pending[id]?.translated = text
        }
    }

    /// Edit the confirmed record in place, preserving speaker and time.
    /// Any cached summary based on the earlier wording is no longer current.
    @discardableResult
    mutating func adopt(_ candidate: CaptionRepairCandidate, for snapshot: RepairLine) -> Bool {
        guard let index = positions[snapshot.id], !lines[index].replacedInReading,
              lines[index].original == snapshot.original, lines[index].translated == snapshot.translated,
              candidate.isChange(from: snapshot) else { return false }
        lines[index].original = candidate.original
        lines[index].translated = candidate.translated
        touched(index)
        attributionRevision += 1
        return true
    }

    /// A delayed result may outlive the scrolling dialogue window. Keep the
    /// archived row in sync without overwriting a correction or reassignment.
    mutating func completeDialogueTranslation(_ job: DialogueTranslationJob, text: String) {
        guard let index = positions[job.id], !lines[index].replacedInReading,
              lines[index].sourceLanguage == job.pair.source, lines[index].targetLanguage == job.pair.target,
              lines[index].translated.isEmpty else { return }
        lines[index].translated = text
        touched(index)
    }

    mutating func recordDialogue(_ row: DialogueEntry, at date: Date = Date()) {
        confirm(MeetingLine(id: row.id, time: date, original: row.original, translated: row.translated, participant: row.readingSpeaker,
                            sourceLanguage: row.sourceLanguage, targetLanguage: row.translatedLanguage, homeLanguage: row.homeLanguage,
                            separateReadingTurn: row.separateReadingTurn,
                            isIncoming: row.speaker == .partner && !row.overlapping))
        if case .correction(_, let oldID) = row.kind, positions[row.id] != nil, let old = positions[oldID] {
            lines[old].replacedInReading = true
            touched(old)
        }
    }

    func index(of id: UUID) -> Int? { positions[id] }
    func time(of id: UUID) -> Date? { positions[id].map { lines[$0].time } }

    mutating func updateAttribution(_ row: DialogueEntry) {
        guard let index = positions[row.id] else { return }
        lines[index].participant = row.readingSpeaker
        lines[index].sourceLanguage = row.sourceLanguage
        lines[index].targetLanguage = row.translatedLanguage
        lines[index].homeLanguage = row.homeLanguage
        lines[index].separateReadingTurn = row.separateReadingTurn
        lines[index].isIncoming = row.speaker == .partner && !row.overlapping
        lines[index].translated = row.translated
        touched(index)
        attributionRevision += 1
    }

    mutating func discardUnconfirmed() { pending.removeAll() }

    func export(summary: String?) -> String {
        let clock = DateFormatter()
        clock.dateStyle = .short
        clock.timeStyle = .medium
        var sections = ["会议纪要"]
        if let summary { sections.append("AI 总结（请核对原文）\n" + summary) }
        if omitted > 0 { sections.append("记录达到上限，另有 \(omitted) 段未收录。") }
        sections.append("会议记录 · 已定稿")
        for (index, line) in lines.enumerated() {
            var text = "[\(index + 1)] \(clock.string(from: line.time))" + (line.participant.map { " · " + $0 } ?? "") + "\n" + line.original
            if !line.translated.isEmpty { text += "\n" + line.translated }
            sections.append(text)
        }
        return sections.joined(separator: "\n\n")
    }

    // Sequential bounded prompts preserve source references, even when a single
    // finalized recognition is longer than the model input budget.
    struct Chunk {
        var text = ""
        var sources: Set<Int> = []
    }
    func summaryChunks(limit: Int = 1600) -> [Chunk] {
        precondition(limit >= 32)
        var chunks: [Chunk] = []
        var current = Chunk()
        var count = 0
        for (index, line) in lines.enumerated() {
            let prefix = "[\(index + 1)] " + (line.participant.map { String($0.prefix(10)) + "：" } ?? "")
            var rest = line.original[...]
            while !rest.isEmpty {
                let piece = rest.prefix(limit - prefix.count)
                let length = prefix.count + piece.count
                if count > 0 && count + 1 + length > limit {
                    chunks.append(current)
                    current = Chunk()
                    count = 0
                }
                if count > 0 { current.text += "\n"; count += 1 }
                current.text += prefix + piece
                current.sources.insert(index + 1)
                count += length
                rest = rest[piece.endIndex...]
            }
        }
        if !current.text.isEmpty { chunks.append(current) }
        return chunks
    }
}
