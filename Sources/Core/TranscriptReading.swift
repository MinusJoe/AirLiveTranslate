import Foundation

enum TranscriptLayout: String, CaseIterable {
    case article, cards
    static let preferenceKey = "transcript.readingLayout"
    var title: String { self == .article ? "连读" : "逐条" }
}

/// Presentation only. Each paragraph retains its ordered source rows for inspection and playback.
struct ReadingParagraph<Row: Identifiable>: Identifiable {
    let id: Row.ID
    let speaker: String?
    let note: String?
    private(set) var text: String
    private(set) var rows: [Row]

    static func group(_ rows: [Row], line: (Row) -> ReadingLine?) -> [Self] {
        var result: [Self] = []
        var previous: ReadingLine?
        for row in rows {
            guard let next = line(row), !next.text.isEmpty else { continue }
            if let previous, let last = result.indices.last, previous.flowsInto(next),
               result[last].rows.count < 6, result[last].text.count + next.text.count <= 360 {
                result[last].text += previous.separator(before: next) + next.text
                result[last].rows.append(row)
            } else {
                result.append(Self(id: row.id, speaker: next.speaker, note: next.note, text: next.text, rows: [row]))
            }
            previous = next
        }
        return result
    }
}

struct ReadingLine {
    let text: String
    let speaker: String?
    let source: AppLanguage?
    let target: AppLanguage?
    let bodyLanguage: AppLanguage?
    let time: Date?
    let note: String?
    let separate: Bool

    init?(original: String, translated: String, speaker: String?, source: AppLanguage?, target: AppLanguage?,
          time: Date?, note: String? = nil, separate: Bool = false, home: AppLanguage = .chinese) {
        let translation = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        let useOriginal = translation.isEmpty || (speaker != nil && source == home)
        text = useOriginal ? original.trimmingCharacters(in: .whitespacesAndNewlines) : translation
        guard !text.isEmpty else { return nil }
        self.speaker = speaker
        self.source = source
        self.target = target
        self.bodyLanguage = useOriginal ? source : target
        self.time = time
        self.note = note ?? (translation.isEmpty ? "原文" : nil)
        self.separate = separate
    }

    init?(caption: Caption) {
        guard caption.status != .superseded else { return nil }
        let note: String?
        if caption.visiblePartial != nil { note = caption.partialLabel }
        else if caption.status == .originalOnly { note = caption.note ?? "原文" }
        else if caption.isProvisional { note = caption.translated.isEmpty ? "暂定原文 · 可能修订" : "暂译 · 可能修订" }
        else if caption.status == .unconfirmed { note = "未定稿" }
        else if caption.status == .corrected { note = "更正" }
        else if caption.status == .briefed { note = caption.note ?? "AI 精简播报" }
        else if caption.note?.hasPrefix("语境复核") == true { note = caption.note }
        else if caption.translated.isEmpty && [.waiting, .translating].contains(caption.status) { note = "待译原文" }
        else { note = nil }
        self.init(original: caption.original, translated: caption.visiblePartial ?? caption.translated, speaker: nil,
                  source: caption.detectedLanguage ?? caption.sourceLanguage, target: caption.targetLanguage,
                  time: caption.speechTime, note: note,
                  separate: caption.visiblePartial != nil || caption.isProvisional || caption.status == .unconfirmed)
    }

    init?(entry: DialogueEntry, time: Date?) {
        guard entry.supersededBy == nil else { return nil }
        self.init(original: entry.original, translated: entry.translated, speaker: entry.readingSpeaker,
                  source: entry.sourceLanguage, target: entry.translatedLanguage, time: time,
                  note: entry.translationPending ? "翻译中" : nil,
                  separate: entry.translationPending || entry.separateReadingTurn, home: entry.homeLanguage)
    }

    init?(record: MeetingLine) {
        guard !record.replacedInReading else { return nil }
        self.init(original: record.original, translated: record.translated, speaker: record.participant,
                  source: record.sourceLanguage, target: record.targetLanguage, time: record.time,
                  separate: record.separateReadingTurn, home: record.homeLanguage)
    }

    fileprivate func flowsInto(_ next: Self) -> Bool {
        guard !separate, !next.separate, speaker == next.speaker, source == next.source, target == next.target,
              bodyLanguage == next.bodyLanguage, note == next.note else { return false }
        if let time, let nextTime = next.time, !(0...12).contains(nextTime.timeIntervalSince(time)) { return false }
        return true
    }

    fileprivate func separator(before next: Self) -> String {
        guard let end = text.last, let start = next.text.first else { return "" }
        if ",.!?;:、。，！？；：)]}」』”’".contains(start) || "([{「『“‘".contains(end) { return "" }
        if bodyLanguage == .chinese || bodyLanguage == .japanese {
            let latinBoundary = end.isASCII && start.isASCII && (start.isLetter || start.isNumber)
                && (end.isLetter || end.isNumber || ".!?".contains(end))
            return latinBoundary ? " " : ""
        }
        return " "
    }
}

extension DialogueEntry {
    var readingSpeaker: String {
        let person = participantLabel ?? (speaker == .me ? "我" : "对方")
        if case .correction = kind { return person + " · 更正" }
        return kind == .typed ? person + " · 填写" : person
    }

    var separateReadingTurn: Bool {
        if isProvisional || (overlapping && !manuallyAssigned) || party == .unidentified || party?.isLanguageSide == true { return true }
        switch kind {
        case .heard: return party == nil
        case .typed, .correction: return true
        default: return false
        }
    }
}
