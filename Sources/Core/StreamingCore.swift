import Foundation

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
    var reviewed = false

    var silenced: Self {
        Self(text: "", isFinal: isFinal, start: start, end: end, capturedSeconds: capturedSeconds)
    }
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

/// Map hypotheses back to the original String indices. Ignore presentation
/// changes while retaining numbers, decimal separators, signs and contractions.
private enum PrefixAlignment {
    private static let words = try! NSRegularExpression(
        pattern: #"\p{N}+(?:[.,:，．：٫٬]\p{N}+)*|[\p{Latin}\p{Greek}\p{Cyrillic}\p{M}]+|[^\s.,;，。；、]"#
    )

    private struct Word {
        let key: String
        let start: String.Index
    }

    private static func tokens(_ text: String) -> [Word] {
        words.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return Word(key: text[range].lowercased(), start: range.lowerBound)
        }
    }

    static func matchingEnd(of prefix: String, in text: String) -> String.Index? {
        // Usual growing hypotheses need no tokenization. A boundary check keeps
        // "12" from matching the beginning of "120" or "12.50".
        if text.hasPrefix(prefix) {
            let end = text.index(text.startIndex, offsetBy: prefix.count)
            if end == text.endIndex || text[end].isWhitespace { return end }
        }
        let old = tokens(prefix)
        let current = tokens(text)
        guard !old.isEmpty, current.starts(with: old, by: { $0.key == $1.key }) else { return nil }
        if current.count == old.count { return text.endIndex }
        let following = current[old.count]
        if let terminal = prefix.last, ".!?。！？".contains(terminal) {
            let observed = text[..<following.start].last(where: { ".!?。！？".contains($0) })
            guard observed == terminal else { return nil }
        }
        guard !["?", "？", "!", "！", "'", "’", "%", "％"].contains(following.key) else { return nil }
        return following.start
    }

    /// Find the still-unspoken tail from the last matching hypothesis. Repeated
    /// or very short fragments do not identify a safe cut in a corrected final.
    static func tailStart(oldTail: String, in text: String) -> String.Index? {
        let anchor = Array(tokens(oldTail).prefix(4))
        guard anchor.count >= 2, anchor.map(\.key).joined().filter(\.isLetter).count >= 4 else { return nil }
        let current = tokens(text)
        let matches = current.indices.filter { index in
            current[index...].starts(with: anchor, by: { $0.key == $1.key })
        }
        guard matches.count == 1, let index = matches.first, index > 0 else { return nil }
        return current[index].start
    }
}

/// Stable sentences and independently translatable clauses may be speculative.
/// Final text is authoritative. A changed speculative prefix becomes an explicit subtitle correction.
struct StreamingCommitter {
    let lowLatencyEnabled: Bool
    let simultaneous: Bool
    let language: AppLanguage
    private let speed: InterpretationSpeed
    private var pace: ListeningPace?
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
    private var recentPreviews: [RecognitionUpdate] = []
    private var priorPartial: RecognitionUpdate? { recentPreviews.last }
    var pendingIDs: [UUID] { committedIDs }

    init(timing: ListeningTiming, language: AppLanguage, speed: InterpretationSpeed, pace: ListeningPace? = nil) {
        let early = timing == .clause
        self.init(lowLatencyEnabled: early, language: language, simultaneous: early, speed: speed)
        self.pace = pace
    }

    init(lowLatencyEnabled: Bool = true, language: AppLanguage = .english, simultaneous: Bool = false,
         speed: InterpretationSpeed = .balanced, stabilitySeconds: TimeInterval = 0.45, confirmations: Int = 3) {
        self.lowLatencyEnabled = lowLatencyEnabled || simultaneous
        self.simultaneous = simultaneous
        self.language = language
        self.speed = simultaneous ? speed : .balanced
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
        if !committedPrefix.isEmpty && !revisionSeen {
            if simultaneous, let end = PrefixAlignment.matchingEnd(of: committedPrefix, in: update.text) {
                committedPrefix = String(update.text[..<end])
            } else if simultaneous || !update.text.hasPrefix(committedPrefix) {
                batch.revisedIDs = committedIDs
                revisionSeen = true
            }
        }

        if update.isFinal {
            if simultaneous, !revisionSeen, !committedIDs.isEmpty, update.end <= committedThrough,
               update.text.dropFirst(committedPrefix.count).contains(where: { !$0.isWhitespace && !$0.isPunctuation }) {
                // A final may contract its audio range. Preserve the authoritative
                // suffix as a correction rather than inventing a timestamp or losing it.
                batch.revisedIDs = committedIDs
                revisionSeen = true
            }
            if simultaneous, revisionSeen, let split = correctedSegments(update, now: now) {
                batch.segments = split
            } else {
                let full = committedPrefix.isEmpty || revisionSeen
                let text = full ? update.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    : ClauseBoundary.fragment(String(update.text.dropFirst(committedPrefix.count)))
                let start = revisionSeen ? update.start : max(update.start, committedThrough)
                if update.end > start, text.contains(where: { !$0.isWhitespace && !$0.isPunctuation }) {
                    batch.segments = [CommittedSegment(
                        segment: SpeechSegment(text: text, start: start, end: update.end, committedAtUptime: now),
                        isProvisional: false, subtitleOnly: revisionSeen, replacesIDs: revisionSeen ? committedIDs : [])]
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
        let observations = recentPreviews
        let evidence = (pace?.response(speed, at: update.end) ?? speed).evidence
        if simultaneous {
            if let last = recentPreviews.last, last.end == update.end { recentPreviews.removeLast() }
            if let last = recentPreviews.last, last.end > update.end { recentPreviews.removeAll() }
            recentPreviews.append(update)
            // Apple may report several revisions within a single second.
            // Keep enough history for the additional accuracy check.
            if recentPreviews.count > (speed == .accurate ? 12 : 4) { recentPreviews.removeFirst() }
        }
        func previousCompletePrefix(at offset: Int) -> Double? {
            guard simultaneous, let earlier, update.end > earlier.end else { return nil }
            let prefix = String(characters[..<offset])
            let timed = reliableEnd(at: offset, text: characters, boundaries: update.boundaries)
            var upperBound: Double?
            // The next clause can take several passes to become recognizable.
            // Require every intervening pass to agree. With missing word times
            // the first clip that already contained this prefix is an upper
            // bound; never interpolate from the number of characters.
            for observation in observations.reversed() {
                guard observation.end > max(update.start, committedThrough),
                      let cut = PrefixAlignment.matchingEnd(of: prefix, in: observation.text) else { break }
                let oldPunctuation = observation.text[..<cut].last(where: { ".!?。！？".contains($0) })
                let newPunctuation = characters[offset...].first(where: { ".!?。！？".contains($0) })
                if let oldPunctuation,
                   (newPunctuation != nil && newPunctuation != oldPunctuation
                    || newPunctuation == nil && ".!?。！？".contains(oldPunctuation) && oldPunctuation != ".") { break }
                if let timed {
                    // Prefer the two word timestamps when available. A partial
                    // that ended exactly here still provides independent evidence.
                    let offset = observation.text.distance(from: observation.text.startIndex, to: cut)
                    if let previous = reliableEnd(at: offset, text: Array(observation.text),
                                                  boundaries: observation.boundaries),
                       abs(previous - timed) > evidence.alignmentTolerance { break }
                    if observation.text[cut...].contains(where: { !$0.isWhitespace }) { continue }
                }
                if update.end - observation.end >= evidence.clauseTail { upperBound = observation.end }
            }
            return upperBound
        }
        let committedCount = committedPrefix.count
        guard committedCount <= characters.count else { return batch }
        batch.draft = ClauseBoundary.fragment(String(characters.dropFirst(committedCount)))
        func canEstimateBoundary(_ offset: Int) -> Bool {
            guard simultaneous, speed != .accurate, let earlier,
                  update.end - earlier.end >= max(evidence.advance, speed.preview.secondGap),
                  PrefixAlignment.matchingEnd(of: String(characters[..<offset]), in: earlier.text) != nil else { return false }
            let phrase = String(characters[committedCount..<offset])
            let bare = phrase.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            guard (bare.filter(\.isLetter).count >= 6 || ClauseBoundary.isShortStandalone(phrase, language: language)),
                  !WhisperLivePolicy.sensitive(bare),
                  !ClauseBoundary.needsMoreContext(bare, language: language) else { return false }
            return true
        }
        func rollingBoundary(_ offset: Int) -> Bool {
            guard simultaneous, speed != .accurate, let earlier,
                  update.end - earlier.end >= max(evidence.advance, speed.preview.secondGap),
                  offset > committedCount + 6 else { return false }
            let prior = Array(earlier.text)
            guard offset <= prior.count, offset <= characters.count,
                  String(prior.prefix(offset)) == String(characters.prefix(offset)) else { return false }
            let phrase = String(characters[committedCount..<offset]).trimmingCharacters(in: .whitespacesAndNewlines)
            let bare = phrase.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            let tail = characters[offset..<characters.count]
            guard bare.filter(\.isLetter).count >= 12,
                  tail.filter(\.isLetter).count >= 3,
                  !WhisperLivePolicy.sensitive(bare),
                  !ClauseBoundary.needsMoreContext(bare, language: language) else { return false }
            return true
        }
        let sentence = sentenceBoundary(in: characters, after: committedCount) { offset in
            guard simultaneous else { return true }
            guard let time = reliableEnd(at: offset, text: characters, boundaries: update.boundaries)
                    ?? previousCompletePrefix(at: offset) else {
                return canEstimateBoundary(offset) || rollingBoundary(offset)
            }
            let short = ClauseBoundary.isShortStandalone(
                String(characters[committedCount..<offset]), language: language)
            let requiredTail = short ? min(evidence.sentenceTail, evidence.clauseTail) : evidence.sentenceTail
            return time > max(update.start, committedThrough) && update.end - time >= requiredTail
        }
        let rollingOffset: Int? = {
            guard simultaneous, speed != .accurate, let earlier,
                  update.end - earlier.end >= evidence.advance else { return nil }
            let prior = Array(earlier.text)
            let stableLimit = min(prior.count, characters.count)
            guard stableLimit > committedCount + 6,
                  String(prior.prefix(stableLimit)) == String(characters.prefix(stableLimit)) else { return nil }
            let stable = String(characters.prefix(stableLimit))
            let connectors = [" and ", " but ", " so ", " then ", " however ",
                              " meanwhile ", " therefore "]
            let cuts = connectors.compactMap { connector -> Int? in
                guard let range = stable.range(of: connector, options: .caseInsensitive) else { return nil }
                return stable.distance(from: stable.startIndex, to: range.lowerBound)
            }
            return cuts.max()
        }()
        var candidates = ClauseBoundary.candidates(in: characters, after: committedCount, language: language, simultaneous: simultaneous)
        if simultaneous, language == .english, candidates.isEmpty, sentence == nil,
           characters.count - committedCount <= 384,
           let cut = pace?.semanticAdvisor.candidate(String(characters.dropFirst(committedCount))) {
            candidates.append(committedCount + cut)
        }
        if sentence == nil, let rollingOffset, rollingBoundary(rollingOffset) {
            candidates.append(rollingOffset)
        }
        let clause = candidates.first { offset in
            if simultaneous, let earlier,
               PrefixAlignment.matchingEnd(of: String(characters[..<offset]), in: earlier.text) == nil {
                return false
            }
            guard offset < (sentence ?? Int.max),
                  let time = reliableEnd(at: offset, text: characters, boundaries: update.boundaries) ?? previousCompletePrefix(at: offset)
            else { return rollingBoundary(offset) }
            return time > max(update.start, committedThrough) && update.end - time >= evidence.clauseTail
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
        let measuredAudioEnd = reliableEnd(at: boundary, text: characters, boundaries: update.boundaries) ?? precedingEnd
        let estimatedAudioEnd = measuredAudioEnd == nil && (canEstimateBoundary(boundary) || rollingBoundary(boundary))
            ? update.end - (rollingBoundary(boundary) ? evidence.clauseTail : evidence.sentenceTail) : nil
        let isEstimated = measuredAudioEnd == nil && estimatedAudioEnd != nil
        let shortBoundary = ClauseBoundary.isShortStandalone(
            String(characters[committedCount..<boundary]), language: language)
        let requiredTail = shortBoundary ? min(evidence.sentenceTail, evidence.clauseTail) : evidence.sentenceTail
        guard let audioEnd = measuredAudioEnd ?? estimatedAudioEnd,
              audioEnd > max(update.start, committedThrough), update.end - audioEnd >= requiredTail else {
            firstTimedObservation = nil
            timedCandidate = nil
            return batch
        }
        // Require advancing audio, not repeated callbacks at a single timestamp.
        var agreed = false
        if simultaneous {
            if isEstimated {
                agreed = true
            } else if let first = timedCandidate, abs(first.audioEnd - audioEnd) <= evidence.alignmentTolerance {
                agreed = update.end - first.inputEnd >= evidence.advance && update.end - audioEnd >= evidence.confirmationTail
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
        let tail = characters[boundary...]
        let endsAtComma = simultaneous && language == .english && clause != nil &&
            tail.contains(where: { ",，".contains($0) }) && tail.allSatisfy { $0.isWhitespace || ",，".contains($0) }
        if simultaneous, (tail.contains(where: \.isLetter) || endsAtComma) {
            if shortBoundary {
                agreed = true
            } else if precedingEnd != nil, let earlier {
                let minimumAdvance = max(evidence.advance, speed.preview.secondGap)
                let reference = precedingEnd ?? earlier.end
                agreed = update.end - reference >= minimumAdvance
            }
            else if !agreed, let earlier, update.end - earlier.end >= evidence.advance,
                    earlier.text.hasPrefix(String(characters[..<boundary])),
                    let firstEnd = reliableEnd(at: boundary, text: Array(earlier.text), boundaries: earlier.boundaries),
                    abs(firstEnd - audioEnd) <= evidence.alignmentTolerance, update.end - audioEnd >= evidence.confirmationTail {
                // The previous pass may have heard this whole prefix before enough
                // of the following clause existed to recognize a semantic break.
                agreed = true
            }
        }
        guard (simultaneous ? agreed : (stable || growingEnglish)) else { return batch }
        if speed == .accurate {
            let full = String(characters[..<boundary])
            let timed = reliableEnd(at: boundary, text: characters, boundaries: update.boundaries)
            guard hasTwoPriorReadings(of: full, in: observations, update: update, timed: timed) else { return batch }
        }
        let segment = SpeechSegment(text: ClauseBoundary.fragment(prefix),
                                    start: max(update.start, committedThrough), end: audioEnd, committedAtUptime: now)
        if simultaneous, language == .english { print("DBG clause", update.text, prefix) }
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

    /// The accuracy setting checks both the timed and untimed shortcuts.
    /// A repeated callback at the same audio position is not another vote.
    private func hasTwoPriorReadings(of prefix: String, in observations: [RecognitionUpdate],
                                     update: RecognitionUpdate, timed: Double?) -> Bool {
        let evidence = speed.evidence
        var lastVote = update.end
        var votes = 0
        for pass in observations.reversed() {
            guard pass.end < update.end, pass.end > max(update.start, committedThrough),
                  abs(pass.start - update.start) <= 0.05,
                  let cut = PrefixAlignment.matchingEnd(of: prefix, in: pass.text) else { return false }
            if let timed {
                let offset = pass.text.distance(from: pass.text.startIndex, to: cut)
                if let previous = reliableEnd(at: offset, text: Array(pass.text), boundaries: pass.boundaries),
                   abs(previous - timed) > evidence.alignmentTolerance { return false }
            }
            guard lastVote - pass.end >= evidence.advance else { continue }
            lastVote = pass.end
            votes += 1
            if votes == 2 { return true }
        }
        return false
    }

    private func correctedSegments(_ update: RecognitionUpdate, now: TimeInterval) -> [CommittedSegment]? {
        guard let priorPartial, priorPartial.text.hasPrefix(committedPrefix),
              abs(priorPartial.start - update.start) <= 0.05,
              update.start < committedThrough, committedThrough < update.end else { return nil }
        let oldTail = String(priorPartial.text.dropFirst(committedPrefix.count))
        guard let cut = PrefixAlignment.tailStart(oldTail: oldTail, in: update.text) else { return nil }
        let corrected = update.text[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(update.text[cut...])
        guard corrected.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let offset = update.text.distance(from: update.text.startIndex, to: cut)
        let end = reliableEnd(at: offset, text: Array(update.text), boundaries: update.boundaries) ?? committedThrough
        guard end > update.start, end < update.end else { return nil }
        return [
            CommittedSegment(segment: SpeechSegment(text: corrected, start: update.start, end: end, committedAtUptime: now),
                             isProvisional: false, subtitleOnly: true, replacesIDs: committedIDs),
            CommittedSegment(segment: SpeechSegment(text: tail, start: end, end: update.end, committedAtUptime: now),
                             isProvisional: false, subtitleOnly: false)
        ]
    }

    private mutating func resetPhrase() {
        recentPreviews.removeAll()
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

    private func sentenceBoundary(in text: [Character], after start: Int, usable: (Int) -> Bool) -> Int? {
        guard start < text.count else { return nil }
        if simultaneous, language == .english {
            let lower = String(text[start...]).lowercased()
            if lower.hasPrefix("if ") || lower.contains(" not") || lower.contains(" yet ") { return nil }
            for index in start..<text.count where text[index] == "." {
                if text[(index + 1)...].first(where: { !$0.isWhitespace })?.isNumber == true { return nil }
            }
        }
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
            let lowerCandidate = candidate.lowercased()
            if simultaneous, language == .english,
               lowerCandidate.hasPrefix("if ") || lowerCandidate.contains(" not") { continue }
            if simultaneous, language == .english,
               lowerCandidate.contains("and a map") { continue }
            if simultaneous, language == .english,
               WhisperLivePolicy.sensitive(String(candidate.dropLast())) {
                let priced = String(candidate).range(of: #"(?i)(?:[$£¥€]\s*\d|\b\d+(?:\.\d+)?\s+(?:dollars?|euros?|pounds?|yen))"#, options: .regularExpression) != nil
                if !priced { continue }
            }
            let following = text[(index + 1)...].drop(while: { $0.isWhitespace })
            let followingText = String(following.prefix(4)).lowercased()
            if simultaneous, language == .english,
               followingText.hasPrefix("yet") || following.first?.isNumber == true { continue }
            let letters = candidate.filter(\.isLetter).count
            let cjk = candidate.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
            let words = candidate.split(whereSeparator: { $0.isWhitespace }).count
            if ClauseBoundary.isShortStandalone(candidate, language: language), usable(index + 1) {
                if simultaneous, language == .english { print("DBG short", String(text), index) }
                return index + 1
            }
            if letters >= 6 && (cjk || words >= 3) && usable(index + 1) {
                if simultaneous, language == .english { print("DBG sentence", String(text), index) }
                return index + 1
            }
        }
        return nil
    }

    private func reliableEnd(at offset: Int, text: [Character], boundaries: [TextAudioBoundary]) -> Double? {
        // Punctuation can have no timing attribute; allow only punctuation/whitespace after a timed run.
        let eligible = boundaries.filter { boundary in
            guard boundary.characterOffset > 0,
                  boundary.characterOffset <= text.count, boundary.audioEnd.isFinite else { return false }
            if boundary.characterOffset > offset {
                // Apple can time a word and its trailing comma as one run.
                // Never borrow timing from the next spoken word.
                return text[offset..<boundary.characterOffset].allSatisfy {
                    $0.isWhitespace || (simultaneous && language == .english && ",，".contains($0))
                }
            }
            return text[boundary.characterOffset..<offset].allSatisfy { $0.isWhitespace || $0.isPunctuation }
        }
        return eligible.max(by: { $0.characterOffset < $1.characterOffset })?.audioEnd
    }
}

struct SpeechJob: Identifiable, Sendable {
    let id: UUID
    let captionID: UUID?
    let language: AppLanguage
    let text: String
    let committedAtUptime: TimeInterval
    let queuedAtUptime: TimeInterval
    let estimatedSeconds: Double
    /// Normalized source speech pace. One is ordinary conversational speed.
    /// This stays internal and never changes captions or status messages.
    let sourcePace: Double?

    init(id: UUID, captionID: UUID?, language: AppLanguage, text: String,
         committedAtUptime: TimeInterval, queuedAtUptime: TimeInterval,
         estimatedSeconds: Double, sourcePace: Double? = nil) {
        self.id = id
        self.captionID = captionID
        self.language = language
        self.text = text
        self.committedAtUptime = committedAtUptime
        self.queuedAtUptime = queuedAtUptime
        self.estimatedSeconds = estimatedSeconds
        self.sourcePace = sourcePace
    }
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
    static func rate(base: Float, queuedSeconds: Double, adaptive: Bool, sourcePace: Double? = nil) -> Float {
        let base = min(0.6, max(0.35, base))
        guard adaptive else { return base }
        let uplift = min(0.12, max(0, queuedSeconds - 2) * 0.012)
        let sourceUplift = sourcePace.map { min(0.08, max(0, $0 - 1) * 0.04) } ?? 0
        return min(0.65, base + Float(uplift) + Float(sourceUplift))
    }

    static func sourcePace(text: String, language: AppLanguage?, duration: Double) -> Double? {
        guard duration.isFinite, duration >= 0.6, let language else { return nil }
        if language == .chinese || language == .japanese || language == .korean {
            let count = text.filter(\.isLetter).count
            guard count > 0 else { return nil }
            return Double(count) / duration / 6
        }
        let words = text.split(whereSeparator: \.isWhitespace)
            .filter { $0.contains(where: \.isLetter) }.count
        guard words > 0 else { return nil }
        return Double(words) / duration / 3.2
    }
}

struct FirstInterpretationTiming: Sendable {
    let id: UUID
    private let audioEnd: TimeInterval
    let captionSeconds: TimeInterval
    private(set) var playbackSeconds: TimeInterval?

    init?(segment: SpeechSegment, translatedAt: TimeInterval) {
        guard let end = segment.audioEndUptime, end.isFinite, translatedAt.isFinite, translatedAt >= end else { return nil }
        id = segment.id
        audioEnd = end
        captionSeconds = translatedAt - end
    }

    mutating func scheduled(id: UUID, at time: TimeInterval) {
        guard self.id == id, playbackSeconds == nil, time.isFinite, time >= audioEnd else { return }
        playbackSeconds = time - audioEnd
    }
}

/// Only timings and opaque in-session IDs. Keep the same source endpoint
/// for recognition, translation and first audio, including early playback.
struct ListeningLatency: Sendable {
    struct Sample: Sendable {
        let id: UUID
        let endpoint: Double
        let commit: Double
        let began: Double
        var firstToken: Double?
        var final: Double?
        var audio: Double?
    }
    private(set) var samples: [Sample] = []
    var latest: Sample? { samples.last { $0.final != nil || $0.audio != nil } }
    mutating func begin(_ segment: SpeechSegment, at time: Double) {
        guard let end = segment.audioEndUptime, end.isFinite, end <= segment.committedAtUptime,
              segment.committedAtUptime <= time, time.isFinite else { return }
        samples.append(Sample(id: segment.id, endpoint: end, commit: segment.committedAtUptime, began: time))
        if samples.count > 60 { samples.removeFirst() }
    }
    enum Event { case token, final, audio }
    mutating func record(_ event: Event, id: UUID, at time: Double) {
        guard let i = samples.lastIndex(where: { $0.id == id }), time.isFinite, time >= samples[i].began else { return }
        switch event {
        case .token: if samples[i].firstToken == nil { samples[i].firstToken = time }
        case .final: samples[i].final = time
        case .audio: if samples[i].audio == nil { samples[i].audio = time }
        }
    }
    mutating func discard(_ ids: Set<UUID>) { samples.removeAll { ids.contains($0.id) } }
    func percentile(_ fraction: Double, audio: Bool) -> Double? {
        let values = samples.compactMap { sample in
            (audio ? sample.audio : sample.final).map { $0 - sample.endpoint }
        }.sorted()
        guard !values.isEmpty, (0...1).contains(fraction) else { return nil }
        return values[max(0, Int(ceil(Double(values.count) * fraction)) - 1)]
    }
}

struct ProcessingMetrics: Sendable {
    var latency = ListeningLatency()
    var streamedLeads = 0
    var modelBreaks = 0
    var rejectedNoise = 0
    var voiceDetector = "基础检测"
    var reviewedWindows = 0
    var heldLanguageChanges = 0
    var incrementalDrafts = 0
    var accelerating = false
    var accentCorrections = 0
    var shortenedForDelay = 0
    var firstModelTextSeconds: Double?
    var streamUpdates = 0
    var synthesisSeconds: Double?
    var prefetchedUtterances = 0
    var automaticPreviews = 0
    var localDraftsShown = 0
    var earlyClauses = 0
    var firstInterpretation: FirstInterpretationTiming?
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
