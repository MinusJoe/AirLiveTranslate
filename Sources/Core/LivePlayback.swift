import Foundation

enum ReplaySpeed: String, CaseIterable, Identifiable, Sendable {
    case slower = "0.75×", normal = "1×", faster = "1.25×"
    var id: Self { self }
    var multiplier: Float {
        switch self {
        case .slower: return 0.75
        case .normal: return 1
        case .faster: return 1.25
        }
    }
}

enum ListeningReplayMode: String, Sendable {
    case original = "原声"
    case translation = "译音"
    case alternating = "原声与译音"
}

struct ListeningReplayRequest: Identifiable, Sendable {
    let id: UUID
    let mode: ListeningReplayMode
    let epoch: UInt64
    var following = false
}

/// Manual playback borrows one existing private route. A request from an
/// earlier player or a previous engine cannot take over its replacement.
struct LiveReplayLease: Sendable {
    let id = UUID()
    let route: UUID
    let outputUID: String
    let side: OutputSide
    let speed: ReplaySpeed

    func accepts(_ candidate: UUID?, route: UUID, outputUID: String?,
                 selected: OutputSide, output: OutputCapability) -> Bool {
        id == candidate && self.route == route && !self.outputUID.isEmpty && self.outputUID == outputUID
            && selected == side && output.permits(side)
    }
}

/// The microphone reader supplies mono PCM on a serial path. An audio generation
/// gets its own time origin, so route changes can never splice unrelated clips.
/// Only committed caption ranges are addressable. Nothing is persisted to disk.
final class OriginalSpeechArchive: @unchecked Sendable {
    static let sampleRate = 16_000
    static let maximumSeconds = 180
    private let lock = NSLock()
    private let capacity: Int
    private var storage: [Int16] = []
    private var next = 0
    private var origin = 0
    private var generation: UUID?
    private var spans: [UUID: Range<Int>] = [:]

    init(seconds: Int = OriginalSpeechArchive.maximumSeconds) {
        capacity = max(1, min(seconds, Self.maximumSeconds)) * Self.sampleRate
    }

    func begin(generation: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if storage.isEmpty { storage = Array(repeating: 0, count: capacity) }
        self.generation = generation
        origin = next
    }

    func close(generation: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if self.generation == generation { self.generation = nil }
    }

    func accepts(_ generation: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return self.generation == generation
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        generation = nil
        storage = []
        spans = [:]
        origin = 0
        next = 0
    }

    func append(_ input: UnsafeBufferPointer<Float>, generation: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == self.generation, !storage.isEmpty else { return }
        for sample in input {
            let bounded = sample.isFinite ? min(1, max(-1, sample)) : 0
            storage[next % capacity] = Int16(bounded * 32_767)
            next += 1
        }
    }

    func associate(_ id: UUID, start: Double, end: Double, generation: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == self.generation, start.isFinite, end.isFinite, start >= 0, end > start,
              end <= Double(next - origin) / Double(Self.sampleRate) + 0.050 else { return }
        let lower = origin + Int((start * Double(Self.sampleRate)).rounded(.down))
        // The converter can still hold a few trailing frames at a recognition boundary.
        let upper = min(next, origin + Int((end * Double(Self.sampleRate)).rounded(.up)))
        guard lower >= next - capacity, upper > lower else { return }
        spans[id] = lower..<upper
    }

    func retain(_ valid: Set<UUID>) {
        lock.lock()
        defer { lock.unlock() }
        spans = spans.filter { valid.contains($0.key) && $0.value.lowerBound >= next - capacity }
    }

    func contains(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let range = spans[id] else { return false }
        return range.lowerBound >= next - capacity && range.upperBound <= next
    }

    func clip(_ id: UUID) -> [Int16]? {
        lock.lock()
        defer { lock.unlock() }
        guard let range = spans[id], range.lowerBound >= next - capacity,
              range.upperBound <= next, !storage.isEmpty else { return nil }
        let start = range.lowerBound % capacity
        let count = min(range.count, capacity - start)
        var result = Array(storage[start..<(start + count)])
        if count < range.count { result.append(contentsOf: storage.prefix(range.count - count)) }
        return result
    }
}

/// Keep one in-flight utterance and the two latest cumulative provider
/// readings. Only scheduled audio advances the cursor. The translated text,
/// including all earlier clauses, remains available for explicit replay.
struct StreamSpeechLead {
    enum Remainder: Equatable { case full, tail(String), complete, corrected }
    private var previous = ""
    private var latest = ""
    private var sent = ""
    private var offered: String?
    private var target: AppLanguage?
    private(set) var scheduledAt: Double?
    private(set) var interrupted = false
    private(set) var modelBoundary = false
    var isPending: Bool { offered != nil }

    static func presentation(_ value: String, language: AppLanguage) -> String {
        guard value.contains(where: \.isNewline) else { return value }
        let lines = value.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var text = ""
        for line in lines where !line.isEmpty {
            if let last = text.last, let first = line.first,
               (language != .chinese && language != .japanese) || (last.isASCII && first.isASCII) {
                text.append(" ")
            }
            text.append(line)
        }
        return text
    }

    mutating func push(_ partial: String) {
        guard !interrupted else { return }
        let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard latest != text else { return }
        guard text.count <= ReplayPolicy.maximumCaptionCharacters else { interrupt(); return }
        previous = latest
        latest = text
    }

    mutating func observe(_ partial: String, original: String, language: AppLanguage) -> String? {
        push(partial)
        return next(original: original, language: language)
    }

    mutating func next(original: String, language: AppLanguage) -> String? {
        guard offered == nil, !interrupted, !original.isEmpty, latest.hasPrefix(sent),
              !original.contains(where: { "?!？！".contains($0) }) else { return nil }
        let cumulative = latest.hasPrefix(previous) && previous.hasPrefix(sent) && previous.count > sent.count
        if !cumulative {
            guard !previous.isEmpty || !sent.isEmpty else { return nil }
            let body = latest.dropFirst(sent.count)
            guard let punctuation = body.firstIndex(where: { ".!?。！？".contains($0) }),
                  punctuation > body.startIndex else { return nil }
            let end = body.index(after: punctuation)
            let head = String(body[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard sourceAllows(head, original: original, language: language) else { return nil }
            if !previous.isEmpty {
                let old = normalized(previous)
                let new = normalized(head)
                guard old.hasPrefix(new) || new.hasPrefix(old) else { return nil }
            }
            offered = String(latest.prefix(sent.count + body.distance(from: body.startIndex, to: end)))
            target = language
            modelBoundary = false
            return head
        }
        let remaining = latest.dropFirst(sent.count)
        let body = remaining.drop { $0.isWhitespace || ",，;；、".contains($0) }
        let offset = latest.distance(from: latest.startIndex, to: body.startIndex)
        let stable = previous.count - offset
        guard stable >= 6 else { return nil }
        let chars = Array(body.prefix(256))
        var cuts = ClauseBoundary.candidates(in: chars, after: 0, language: language, simultaneous: true)
        let newline = chars.firstIndex(where: \.isNewline)
        if let newline { cuts.append(newline) }
        for i in chars.indices where "。；;".contains(chars[i]) { cuts.append(i + 1) }
        if language == .english,
           let dot = chars.firstIndex(where: { ".!?".contains($0) }),
           chars.dropFirst(dot + 1).first?.isWhitespace == true {
            let short = String(chars.prefix(dot + 1))
            let word = String(chars.prefix(dot)).split(whereSeparator: \.isWhitespace).last
            if ClauseBoundary.isShortStandalone(short, language: .english) || word?.count ?? 0 >= 4 {
                cuts.append(dot + 1)
            }
        }
        for cut in Set(cuts).sorted() where cut > 0 && cut < stable && cut <= 128 {
            let head = String(chars.prefix(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
            let bare = head.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            let short = ClauseBoundary.isShortStandalone(head, language: language)
            guard (bare.filter(\.isLetter).count >= 6 || short), chars.dropFirst(cut).filter(\.isLetter).count >= 3,
                  !head.contains(where: \.isNewline),
                  !SpeechBrief.protected(bare),
                  !ClauseBoundary.needsMoreContext(bare, language: language),
                  sourceAllows(head, original: original, language: language),
                  !head.dropLast().contains(where: { ".…?!。！？".contains($0) }) else { continue }
            if language == .english,
               bare.split(whereSeparator: \.isWhitespace).count < 3,
               !short { continue }
            offered = String(latest.prefix(offset + cut))
            target = language
            modelBoundary = cut == newline || (cut < chars.count && chars[cut].isNewline)
            return head
        }
        return nil
    }

    mutating func scheduled(at time: Double) {
        guard let offered, !interrupted else { return }
        sent = offered
        self.offered = nil
        if scheduledAt == nil { scheduledAt = time }
    }

    mutating func interrupt() { interrupted = true; offered = nil }

    private func matches(_ prefix: String, _ normalized: String) -> Bool {
        guard normalized.hasPrefix(prefix) else { return false }
        if let first = normalized.dropFirst(prefix.count).first, first.isLetter, prefix.last?.isLetter == true,
           first.isASCII || prefix.last?.isASCII == true { return false }
        return true
    }

    private func sourceAllows(_ head: String, original: String, language: AppLanguage) -> Bool {
        guard language == .english,
              original.contains(where: { $0.isASCII && $0.isLetter }),
              head.contains(where: \.isLetter) else { return true }
        return normalized(original).hasPrefix(normalized(head))
    }

    private func normalized(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    func stillMatches(_ value: String) -> Bool {
        matches(offered ?? sent, value.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func reconcile(_ final: String) -> Remainder {
        guard scheduledAt != nil else { return .full }
        let normalized = final.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !interrupted else { return .corrected }
        let rest: String
        if matches(sent, normalized) {
            rest = String(normalized.dropFirst(sent.count))
        } else if let target {
            // Some providers collapse line breaks in their terminal snapshot.
            // Do not relax punctuation, numbers, casing or word boundaries.
            let delivered = Self.presentation(sent, language: target)
            let complete = Self.presentation(normalized, language: target)
            guard matches(delivered, complete) else { return .corrected }
            rest = String(complete.dropFirst(delivered.count))
        } else { return .corrected }
        let tail = ClauseBoundary.fragment(rest)
        return tail.contains(where: { $0.isLetter || $0.isNumber }) ? .tail(tail) : .complete
    }
}

enum SimultaneousPlayback: String, CaseIterable, Identifiable {
    case complete = "完整翻译"
    case catchUp = "智能追赶"
    case concise = "AI 精简同传"

    var id: Self { self }
    var title: String { self == .concise ? "AI 精简播报" : rawValue }
    var queue: SpeechPlaybackQueue {
        switch self {
        case .complete: return SpeechPlaybackQueue(capacity: 80, durationLimit: 90)
        case .catchUp, .concise: return SpeechPlaybackQueue()
        }
    }
    var ageLimit: Double { self == .complete ? 100 : 15 }

    /// Strip isolated hesitation sounds, not interjections that may be an answer.
    /// Only an exact duplicate *whole* statement can be omitted, so repeated
    /// words, questions and meaningful corrections remain untouched.
    static func reducedFillers(_ text: String, backlog: Double) -> String {
        guard backlog >= 2, let expression = hesitation else { return text }
        let reduced = expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard reduced.contains(where: \.isLetter) else { return text }
        guard !SpeechBrief.protected(reduced),
              let cut = reduced.firstIndex(where: { ".。".contains($0) }) else { return reduced }
        let first = reduced[...cut]
        let rest = reduced[reduced.index(after: cut)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard first.filter(\.isLetter).count >= 12, rest == String(first),
              !first.contains(where: { "!?！？".contains($0) }) else { return reduced }
        return String(first)
    }

    private static let hesitation = try? NSRegularExpression(
        pattern: #"(?i)(^|[，,。.!?！？；;]\s*)(?:(?:uh+|um+|erm+|呃+|额+|えーと)[,，]\s*)+"#)

    /// Only the spoken copy is shortened. Avoid rephrasing facts, questions
    /// or negation. Do not wait for a network summary in catch-up mode.
    static func catchUpText(_ text: String, original: String?, backlog: Double) -> String {
        guard backlog.isFinite, backlog >= 2, let original,
              !SpeechBrief.protected(original), !SpeechBrief.protected(text),
              !original.contains(where: { "?!？！".contains($0) }),
              !text.contains(where: { "?!？！".contains($0) }) else { return text }
        let clean = reducedFillers(text, backlog: backlog)
        guard backlog >= 4 else { return clean }
        let shortened = clean.replacingOccurrences(of:
            #"(?i)^(?:(?:you know|as i was saying|what i mean is|in other words|basically|well)[,，]\s*|(?:怎么说呢|这么说吧|也就是说|换句话说|简单来说|总的来说|实际上呢|那么呢)[，,]\s*)+"#,
            with: "", options: .regularExpression)
        guard shortened.filter(\.isLetter).count >= 4 else { return clean }
        return shortened
    }
}

/// The model selects complete source sentences only. No generated words enter
/// the speaker. Keep both sides intact when a protected fact may be at stake.
struct SpeechBrief: Sendable {
    let parts: [String]
    let full: String
    let language: AppLanguage

    private static let guardWords = try? NSRegularExpression(
        pattern: #"(?i)(?:\p{Sc}|\p{N}|[零〇一二三四五六七八九十两兩百千万萬億亿半元円年月日時时点點分秒未别別不没沒非禁无無否]|今天|昨天|明天|必须|必須|如果|除非|可能|之前|之后|週|周|ない|ません|禁止|まで|なら|아니|않|없|금지|못|안\s|내일|오늘|원|시|분|\b(?:no|not|never|none|cannot|without|neither|nor|except|unless|until|if|before|after|only|must|shall|could|would|might|may|should|zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|[a-z]+teen|[a-z]+ty|hundred|thousand|million|billion|half|today|yesterday|tomorrow|morning|tonight|noon|midnight|later|earlier|[a-z]+day|seconds?|minutes?|hours?|days?|weeks?|months?|years?|dollars?|euros?|price|payment|fee|rate|cash|costs?|yen|usd|eur|rmb|cny|gbp|jpy)\b|n['’]t\b)"#)

    fileprivate static func protected(_ text: String) -> Bool {
        guard let guardWords else { return true }
        return guardWords.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            || !KeyInformationHighlighter.highlights(in: text).isEmpty
    }

    init?(original: String, source: AppLanguage?, translation: String, target: AppLanguage) {
        guard let source, AppLanguage.eastAsianModelLanguages.contains(source),
              AppLanguage.eastAsianModelLanguages.contains(target),
              !original.isEmpty, original.count <= 1_800, (16...1_800).contains(translation.count),
              !Self.protected(original), !Self.protected(translation) else { return nil }
        var sentences: [String] = []
        var current = ""
        for character in translation {
            current.append(character)
            if "。！？!?；;\n".contains(character) || character == "." {
                let sentence = current.trimmingCharacters(in: .whitespacesAndNewlines)
                // Abbreviations and tiny fragments are not reliable sentence boundaries.
                guard sentence.filter(\.isLetter).count >= 4 else { return nil }
                sentences.append(sentence)
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            guard tail.filter(\.isLetter).count >= 4 else { return nil }
            sentences.append(tail)
        }
        guard (2...10).contains(sentences.count) else { return nil }
        full = translation
        parts = sentences
        language = target
    }

    func selected(_ oneBased: [Int]) -> String? {
        guard !oneBased.isEmpty, oneBased.count < parts.count,
              oneBased == Array(Set(oneBased)).sorted(),
              oneBased.allSatisfy({ (1...parts.count).contains($0) }) else { return nil }
        let compact = oneBased.map { parts[$0 - 1] }.joined(separator: language == .chinese || language == .japanese ? "" : " ")
        guard compact.count * 4 >= full.count, compact.count < full.count else { return nil }
        return compact
    }
}
