import Foundation

enum InterpretationMode: String {
    case live, simultaneous
    var title: String { self == .simultaneous ? "同声传译" : "实时听译" }
}

struct TextAudioBoundary: Equatable, Sendable {
    let characterOffset: Int
    let audioEnd: Double
}

struct RecognitionUpdate: Sendable {
    let text: String
    let isFinal: Bool
    let start: Double
    let end: Double
    var boundaries: [TextAudioBoundary] = []
    var capturedSeconds: Double?
}

struct CommittedSegment: Sendable {
    let segment: SpeechSegment
    let isProvisional: Bool
    let subtitleOnly: Bool
    var replacesIDs: [UUID] = []
}

struct CommitBatch: Sendable {
    var segments: [CommittedSegment] = []
    var revisedIDs: [UUID] = []
    var confirmedIDs: [UUID] = []
    var draft = ""
}

/// Stable sentences and independently translatable clauses may be speculative.
/// Final text is authoritative. A changed speculative prefix becomes an explicit subtitle correction.
struct StreamingCommitter {
    let lowLatencyEnabled: Bool
    let simultaneous: Bool
    let language: AppLanguage
    let stabilitySeconds: TimeInterval
    let confirmations: Int
    private var finalizedThrough: Double = -.infinity
    private var phraseStart: Double?
    private var committedPrefix = ""
    private var committedIDs: [UUID] = []
    private var committedThrough: Double = -.infinity
    private var revisionSeen = false
    private var candidate = ""
    private var candidateSince: TimeInterval = 0
    private var candidateCount = 0
    private var firstTimedObservation: (text: String, audioEnd: Double, inputEnd: Double, uptime: TimeInterval)?
    private var timedCandidate: (audioEnd: Double, inputEnd: Double)?
    private var priorPartial: RecognitionUpdate?
    var pendingIDs: [UUID] { committedIDs }

    init(lowLatencyEnabled: Bool = true, language: AppLanguage = .english, simultaneous: Bool = false,
         stabilitySeconds: TimeInterval = 0.45, confirmations: Int = 3) {
        self.lowLatencyEnabled = lowLatencyEnabled || simultaneous
        self.simultaneous = simultaneous
        self.language = language
        self.stabilitySeconds = stabilitySeconds
        self.confirmations = confirmations
    }

    mutating func process(_ update: RecognitionUpdate, now: TimeInterval) -> CommitBatch {
        var batch = CommitBatch(draft: update.isFinal ? "" : update.text)
        guard update.start.isFinite, update.end.isFinite, now.isFinite,
              update.end > update.start, update.end > finalizedThrough,
              update.start >= finalizedThrough - 0.001 else { return CommitBatch() }
        if let phraseStart, abs(phraseStart - update.start) > 0.05 {
            if update.start >= committedThrough - 0.001 || committedIDs.isEmpty {
                // A changed phrase boundary is not proof that an earlier speculative result was final.
                // Revoke it explicitly instead of leaving an unconfirmed spoken caption behind.
                batch.revisedIDs = committedIDs
                resetPhrase()
            } else if !revisionSeen {
                batch.revisedIDs = committedIDs
                revisionSeen = true
            }
        }
        if phraseStart == nil { phraseStart = update.start }
        if !committedPrefix.isEmpty && !update.text.hasPrefix(committedPrefix) && !revisionSeen {
            batch.revisedIDs = committedIDs
            revisionSeen = true
        }

        if update.isFinal {
            if simultaneous, !revisionSeen, !committedIDs.isEmpty, update.end <= committedThrough,
               update.text.dropFirst(committedPrefix.count).contains(where: { !$0.isWhitespace && !$0.isPunctuation }) {
                // A final may contract its audio range. Preserve the authoritative
                // suffix as a correction rather than inventing a timestamp or losing it.
                batch.revisedIDs = committedIDs
                revisionSeen = true
            }
            let finalText = revisionSeen ? update.text : String(update.text.dropFirst(committedPrefix.count))
            let text = committedPrefix.isEmpty || revisionSeen
                ? finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                : ClauseBoundary.fragment(finalText)
            if text.contains(where: { !$0.isWhitespace && !$0.isPunctuation }) {
                let start = revisionSeen ? update.start : max(update.start, committedThrough)
                if update.end > start {
                    batch.segments.append(CommittedSegment(
                        segment: SpeechSegment(text: text, start: start, end: update.end, committedAtUptime: now),
                        isProvisional: false, subtitleOnly: revisionSeen,
                        replacesIDs: revisionSeen ? committedIDs : []))
                }
            }
            if !revisionSeen { batch.confirmedIDs = committedIDs }
            finalizedThrough = max(finalizedThrough, update.end)
            resetPhrase()
            return batch
        }

        guard lowLatencyEnabled, !revisionSeen else { return batch }
        let characters = Array(update.text)
        let earlier = priorPartial
        if simultaneous { priorPartial = update }
        func previousCompletePrefix(at offset: Int) -> Double? {
            guard simultaneous, let earlier, update.end - earlier.end >= 0.30 else { return nil }
            // A growing statement may lose a trailing period, but a question
            // becoming a statement is a meaningful revision.
            let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;。；，、"))
            guard String(characters[..<offset]).trimmingCharacters(in: trim) == earlier.text.trimmingCharacters(in: trim) else { return nil }
            // The whole earlier hypothesis was already audible at this instant.
            // This is an upper bound, not an interpolated word time.
            return earlier.end
        }
        let committedCount = committedPrefix.count
        guard committedCount <= characters.count else { return batch }
        batch.draft = ClauseBoundary.fragment(String(characters.dropFirst(committedCount)))
        let sentence = sentenceBoundary(in: characters, after: committedCount)
        let candidates = ClauseBoundary.candidates(in: characters, after: committedCount, language: language, simultaneous: simultaneous)
        let clause = candidates.first { offset in
            guard offset < (sentence ?? Int.max),
                  let time = reliableEnd(at: offset, text: characters, boundaries: update.boundaries) ?? previousCompletePrefix(at: offset)
            else { return false }
            return time > max(update.start, committedThrough) && update.end - time >= 0.30
        }
        guard let boundary = clause ?? sentence else {
            candidate = ""
            candidateCount = 0
            firstTimedObservation = nil
            timedCandidate = nil
            return batch
        }
        let prefix = String(characters[committedCount..<boundary])
        if prefix != candidate || now < candidateSince {
            candidate = prefix
            candidateSince = now
            candidateCount = 1
            firstTimedObservation = nil
            timedCandidate = nil
        } else {
            candidateCount += 1
        }
        let precedingEnd = previousCompletePrefix(at: boundary)
        guard let audioEnd = reliableEnd(at: boundary, text: characters, boundaries: update.boundaries) ?? precedingEnd,
              audioEnd > max(update.start, committedThrough), update.end - audioEnd >= 0.15 else {
            firstTimedObservation = nil
            timedCandidate = nil
            return batch
        }
        // Two hypotheses for the same phrase must agree on its audio endpoint and
        // contain additional speech. Duplicate callbacks alone cannot advance it.
        var agreed = false
        if simultaneous {
            if let first = timedCandidate, abs(first.audioEnd - audioEnd) <= 0.18 {
                agreed = update.end - first.inputEnd >= 0.16 && update.end - audioEnd >= 0.25
                    && characters[boundary...].contains(where: \.isLetter)
            } else { timedCandidate = (audioEnd, update.end) }
        }
        let stable = candidateCount >= confirmations && now - candidateSince >= stabilitySeconds
        var growingEnglish = false
        if !simultaneous, language == .english, characters[boundary...].contains(where: \.isLetter) {
            if let first = firstTimedObservation,
               abs(first.audioEnd - audioEnd) <= 0.05, update.text.hasPrefix(first.text),
               update.end >= first.inputEnd {
                let extensionText = update.text.dropFirst(first.text.count)
                growingEnglish = now - first.uptime >= 0.20 && update.end - first.inputEnd >= 0.18
                    && update.end - audioEnd >= 0.30 && extensionText.contains(where: \.isLetter)
            } else {
                firstTimedObservation = (update.text, audioEnd, update.end, now)
            }
        } else {
            firstTimedObservation = nil
        }
        if simultaneous, characters[boundary...].contains(where: \.isLetter) {
            if precedingEnd != nil { agreed = true }
            else if !agreed, let earlier, update.end - earlier.end >= 0.16,
                    earlier.text.hasPrefix(String(characters[..<boundary])),
                    let firstEnd = reliableEnd(at: boundary, text: Array(earlier.text), boundaries: earlier.boundaries),
                    abs(firstEnd - audioEnd) <= 0.18, update.end - audioEnd >= 0.25 {
                // The previous pass may have heard this whole prefix before enough
                // of the following clause existed to recognize a semantic break.
                agreed = true
            }
        }
        guard (simultaneous ? agreed : (stable || growingEnglish)) else { return batch }
        let segment = SpeechSegment(text: ClauseBoundary.fragment(prefix),
                                    start: max(update.start, committedThrough), end: audioEnd, committedAtUptime: now)
        batch.segments.append(CommittedSegment(segment: segment, isProvisional: true, subtitleOnly: false))
        committedIDs.append(segment.id)
        committedPrefix = String(characters.prefix(boundary))
        committedThrough = audioEnd
        candidate = ""
        candidateCount = 0
        firstTimedObservation = nil
        timedCandidate = nil
        batch.draft = ClauseBoundary.fragment(String(characters.dropFirst(boundary)))
        return batch
    }

    private mutating func resetPhrase() {
        priorPartial = nil
        phraseStart = nil
        committedPrefix = ""
        committedIDs.removeAll()
        committedThrough = -.infinity
        revisionSeen = false
        candidate = ""
        candidateCount = 0
        firstTimedObservation = nil
        timedCandidate = nil
    }

    private func sentenceBoundary(in text: [Character], after start: Int) -> Int? {
        guard start < text.count else { return nil }
        let abbreviations: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc", "e.g", "i.e"]
        for index in start..<text.count where ".!?。！？".contains(text[index]) {
            if text[index] == "." {
                if index + 1 < text.count && !text[index + 1].isWhitespace { continue }
                if simultaneous, index > start, text[index - 1].isNumber,
                   text[(index + 1)...].first(where: { !$0.isWhitespace })?.isNumber == true { continue }
                let preceding = String(text[start..<index]).split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
                let word = preceding.lowercased().trimmingCharacters(in: .punctuationCharacters)
                if abbreviations.contains(word) || word.count == 1 || word.contains(".") { continue }
            }
            let candidate = String(text[start...index])
            if simultaneous && ClauseBoundary.needsMoreContext(String(candidate.dropLast()), language: language) { continue }
            let letters = candidate.filter(\.isLetter).count
            let cjk = candidate.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
            let words = candidate.split(whereSeparator: { $0.isWhitespace }).count
            if language == .english, words <= 2,
               ["yes", "thank you", "of course", "i agree", "that's right", "that’s right"].contains(
                candidate.dropLast().trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) { return index + 1 }
            if letters >= 6 && (cjk || words >= 3) { return index + 1 }
        }
        return nil
    }

    private func reliableEnd(at offset: Int, text: [Character], boundaries: [TextAudioBoundary]) -> Double? {
        // Punctuation can have no timing attribute; allow only punctuation/whitespace after a timed run.
        let eligible = boundaries.filter { boundary in
            guard boundary.characterOffset > 0,
                  boundary.characterOffset <= text.count, boundary.audioEnd.isFinite else { return false }
            if boundary.characterOffset > offset {
                // Timed words may include following whitespace. Never borrow timing from the next word.
                return text[offset..<boundary.characterOffset].allSatisfy(\.isWhitespace)
            }
            return text[boundary.characterOffset..<offset].allSatisfy { $0.isWhitespace || $0.isPunctuation }
        }
        return eligible.max(by: { $0.characterOffset < $1.characterOffset })?.audioEnd
    }
}

struct SpeechJob: Identifiable, Sendable {
    let id: UUID
    let captionID: UUID?
    let text: String
    let committedAtUptime: TimeInterval
    let queuedAtUptime: TimeInterval
    let estimatedSeconds: Double
}

struct SpeechPlaybackQueue {
    private(set) var items: [SpeechJob] = []
    let capacity: Int
    let durationLimit: Double
    init(capacity: Int = 16, durationLimit: Double = 12) {
        self.capacity = max(1, capacity)
        self.durationLimit = max(1, durationLimit)
    }
    var estimatedDuration: Double {
        items.reduce(0) { $0 + ($1.captionID == nil ? min(durationLimit, $1.estimatedSeconds) : $1.estimatedSeconds) }
    }
    mutating func append(_ job: SpeechJob) -> [SpeechJob] {
        guard job.text.count <= ReplayPolicy.maximumCaptionCharacters,
              job.estimatedSeconds.isFinite, job.estimatedSeconds > 0 else { return [job] }
        if job.captionID == nil {
            // One urgent correction notice is enough; never let ordinary translations evict it.
            guard !items.contains(where: { $0.captionID == nil }) else { return [] }
            items.insert(job, at: 0)
        } else {
            items.append(job)
        }
        var omitted: [SpeechJob] = []
        // Budget the wait until the last queued item can START. Its own speaking
        // time doesn't delay it. The playback worker separately checks actual age.
        while items.count > capacity || items.dropLast().reduce(0, { $0 + $1.estimatedSeconds }) > durationLimit {
            guard let index = items.firstIndex(where: { $0.captionID != nil }) else { break }
            omitted.append(items.remove(at: index))
        }
        return omitted
    }
    mutating func pop() -> SpeechJob? { items.isEmpty ? nil : items.removeFirst() }
    mutating func remove(captionIDs: Set<UUID>) -> [SpeechJob] {
        let removed = items.filter { $0.captionID.map(captionIDs.contains) == true }
        items.removeAll { $0.captionID.map(captionIDs.contains) == true }
        return removed
    }
    mutating func removeAll() -> [SpeechJob] {
        let removed = items
        items.removeAll()
        return removed
    }
}

enum SpeechPacing {
    static func estimatedDuration(text: String, language: AppLanguage) -> Double {
        if ![AppLanguage.chinese, .japanese, .korean].contains(language) && !["th", "lo", "my", "km", "bo"].contains(language.rawValue) {
            return max(0.6, Double(text.split(whereSeparator: { $0.isWhitespace }).count) / 2.8)
        }
        return max(0.6, Double(text.filter { !$0.isWhitespace && !$0.isPunctuation }.count) / 5)
    }
    static func rate(base: Float, queuedSeconds: Double, adaptive: Bool) -> Float {
        let base = min(0.6, max(0.35, base))
        guard adaptive else { return base }
        let uplift = min(0.12, max(0, queuedSeconds - 2) * 0.012)
        return min(0.65, base + Float(uplift))
    }
}

struct ProcessingMetrics: Sendable {
    var recognitionLagSeconds: Double?
    var commitLagSeconds: Double?
    var translationSeconds: Double?
    var playbackQueueSeconds: Double?
    var firstBufferScheduledSeconds: Double?
}

enum CaptionRetention {
    static func trim(_ captions: inout [Caption], limit: Int = 200, protecting protectedIDs: Set<UUID>) {
        while captions.count > limit {
            guard let index = captions.firstIndex(where: { !protectedIDs.contains($0.id) }) else { return }
            captions.remove(at: index)
        }
    }
}
