import Foundation

/// Drafts are composed from the existing, cited summary. The source sentence
/// is always shown before the user can put anything in Calendar.
struct MeetingFollowUp: Equatable, Sendable {
    let title: String
    let body: String
    let tasks: [Action]

    struct Action: Identifiable, Equatable, Sendable {
        let id: Int
        let number: Int
        let text: String
        let original: String
        let owner: String?
        let deadline: String?

        init(id: Int, number: Int, text: String, original: String) {
            self.id = id
            self.number = number
            self.text = text
            self.original = original
            owner = Self.extract(#"(?i)(?:由|负责人[是为：:\s]+)([\p{Han}]{2,5}?|[a-z][a-z.'’-]{1,35})(?=负责|跟进|完成|提交|[,，。;；\s]|$)"#, from: original)
                ?? Self.extract(#"(?i)\b(?:assigned to|owned by|owner is)\s+([a-z][a-z.'’-]{1,35})\b"#, from: original)
            deadline = Self.extract(#"(?i)(?:截止(?:日期|时间)?[为是：:\s]*|最晚|不迟于|\bby\s+|\bdue\s+(?:on\s+)?)(?=(?:[0-9０-９]|本周|下周|周[一二三四五六日天]|星期|今[天晚]|明[天早晚]|后天|[一二三四五六七八九十]+[月日点]|(?:today|tomorrow|tonight|noon|midnight|(?:next )?(?:week|month|monday|tuesday|wednesday|thursday|friday|saturday|sunday)|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*)\b))([^,，。.\n;；]{1,32})"#, from: original)
        }

        private static func extract(_ pattern: String, from text: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let hit = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let span = Range(hit.range(at: 1), in: text) else { return nil }
            return String(text[span]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    init(minutes: MeetingMinutes, summary: String) {
        let date = minutes.lines.first?.time.formatted(date: .abbreviated, time: .omitted) ?? ""
        title = "会议跟进 · " + date
        var kind: MeetingFactKind?
        var points = [String]()
        var actions = [Action]()
        for fragment in summary.split(whereSeparator: \.isNewline) {
            let line = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
            if let section = MeetingFactKind(rawValue: line) { kind = section; continue }
            guard let kind, line.hasPrefix("• "), line.hasSuffix("]"),
                  let mark = line.lastIndex(of: "["), let number = Int(line[line.index(after: mark)..<line.index(before: line.endIndex)]),
                  number > 0, number <= minutes.lines.count else { continue }
            let row = minutes.lines[number-1]
            guard !row.replacedInReading else { continue }
            let value = String(line[..<mark].dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            points.append("• " + kind.rawValue + "  " + value)
            if kind == .action {
                actions.append(Action(id: actions.count, number: number, text: value, original: row.original))
            }
        }
        tasks = actions
        let content = points.isEmpty ? "请在这里填写已核对的讨论结果。" : points.joined(separator: "\n")
        body = "大家好，\n\n感谢参加会议。以下是本次讨论的要点和待跟进事项，请核对。\n\n" + content +
            "\n\n如有遗漏，或负责人、时间需要调整，请回复说明。谢谢！"
    }
}
