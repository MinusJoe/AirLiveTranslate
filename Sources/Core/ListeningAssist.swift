import Foundation

struct AmbientSpeechLevel {
    private var samples: [Float] = []
    private(set) var gain: Float = 1

    mutating func observe(_ db: Float?) {
        guard let db, db.isFinite else { return }
        samples.append(db)
        if samples.count > 24 { samples.removeFirst() }
        guard samples.count >= 8 else { return }
        // Estimate the floor rather than following individual syllables.
        let floor = samples.sorted()[samples.count / 4]
        let target: Float = 0.72 + 0.28 * min(1, max(0, (floor + 56) / 30))
        gain += (target - gain) * (target > gain ? 0.25 : 0.10)
    }
}

struct CaptionAlertFilter {
    private var recent: [UUID] = []
    private var last: TimeInterval = -.infinity

    mutating func accepts(_ line: MeetingLine, names: String, travel: Bool, now: TimeInterval) -> Bool {
        guard line.isIncoming, !line.replacedInReading, !recent.contains(line.id) else { return false }
        let text = line.original + "\n" + line.translated
        let keywords = String(names.prefix(500)).components(separatedBy: CharacterSet(charactersIn: ",，、\n"))
        let matches = keywords.contains {
            let word = $0.trimmingCharacters(in: .whitespaces)
            return !word.isEmpty && text.localizedStandardContains(word)
        }
        let pattern = #"(?i)(?:\bgate\b|登机口|登機口|搭乗口|탑승구|ゲート|porte|puerta)\s*[:#]?\s*[A-Z]?\s*\d{1,4}|\b(?:[01]?\d|2[0-3]):[0-5]\d\b|\d+\s*号登机口"#
        guard matches || (travel && (!ReferenceCurrency.mentions(in: text).isEmpty ||
              text.range(of: pattern, options: .regularExpression) != nil)) else { return false }
        recent.append(line.id)
        if recent.count > 120 { recent.removeFirst() }
        guard now - last >= 3 else { return false }
        last = now
        return true
    }
}
