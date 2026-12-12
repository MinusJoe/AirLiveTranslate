import Foundation

/// Immutable row snapshot for the review sheet. No synthesized or recorded audio.
struct RepairLine: Equatable, Sendable {
    let id: UUID
    let original: String
    let translated: String
    let source: AppLanguage
    let target: AppLanguage
    var revision: Int = 0
    var speaker: VoiceParty?
}

struct RepairSelection: Identifiable, Equatable, Sendable {
    let line: RepairLine
    let tool: TranslationTool
    let previous: String?
    let next: String?
    var id: UUID { line.id }

    init(line: RepairLine, tool: TranslationTool, before: RepairLine? = nil, after: RepairLine? = nil) {
        self.line = line
        self.tool = tool
        func neighbour(_ other: RepairLine?) -> String? {
            guard let other, other.id != line.id, line.source == other.source, line.target == other.target else { return nil }
            return other.original
        }
        previous = neighbour(before)
        next = neighbour(after)
    }

    static func select<Row: Identifiable>(_ rows: [Row], id: UUID, tool: TranslationTool,
                                           extract: (Row) -> RepairLine?) -> Self? where Row.ID == UUID {
        guard let i = rows.firstIndex(where: { $0.id == id }), let selected = extract(rows[i]) else { return nil }
        // Do not leapfrog a provisional, withdrawn, or differently directed row.
        return Self(line: selected, tool: tool,
                    before: i > 0 ? extract(rows[i - 1]) : nil,
                    after: i + 1 < rows.count ? extract(rows[i + 1]) : nil)
    }

    func request(mode: CaptionRepairMode, edited: String, useContext: Bool) -> CaptionRepairRequest {
        CaptionRepairRequest(original: line.original, source: line.source, target: line.target,
                             previous: useContext ? previous : nil, next: useContext ? next : nil,
                             mode: mode, edited: edited)
    }
}

extension Caption {
    var repairLine: RepairLine? {
        guard !isProvisional, status != .unconfirmed, status != .superseded,
              status != .translating, status != .waiting, !original.isEmpty,
              let source = detectedLanguage ?? sourceLanguage, source != targetLanguage else { return nil }
        return RepairLine(id: id, original: original, translated: translated, source: source,
                          target: targetLanguage, revision: repairRevision)
    }

    mutating func adopt(_ candidate: CaptionRepairCandidate, for snapshot: RepairLine) -> Bool {
        guard repairLine == snapshot, candidate.isChange(from: snapshot) else { return false }
        original = candidate.original
        translated = candidate.translated
        personalMatch = nil
        repairRevision += 1
        missingPack = nil
        partialTranslation = ""
        partialIsLocal = false
        status = .corrected
        processingSeconds = nil
        replayStatus = .never
        lastReplayAt = nil
        note = translated.count > ReplayPolicy.maximumCaptionCharacters
            ? "已采用新译文，超过回听长度上限，仅保留字幕。" : "已采用新译文，点按可回听。"
        return true
    }
}

extension DialogueEntry {
    var repairLine: RepairLine? {
        guard !isProvisional, !translationPending, supersededBy == nil, !original.isEmpty,
              let sourceLanguage, let translatedLanguage, sourceLanguage != translatedLanguage else { return nil }
        return RepairLine(id: id, original: original, translated: translated, source: sourceLanguage,
                          target: translatedLanguage, revision: repairRevision, speaker: party)
    }
}

extension CaptionRepairCandidate {
    func isChange(from snapshot: RepairLine) -> Bool {
        !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (original != snapshot.original || translated != snapshot.translated)
    }
}
