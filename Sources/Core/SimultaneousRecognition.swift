import Foundation

/// Tracks successive transcriptions of one growing audio window. Only the final
/// observation owns the window; previews never become separate, overlapping finals.
struct AutomaticInterpretationStream {
    private var start: Double?
    private var language: AppLanguage?
    private var committer: StreamingCommitter?
    private var replaced: [UUID] = []
    private var revoked: Set<UUID> = []
    private var finalEnd: Double = -.infinity
    var pendingIDs: [UUID] { (committer?.pendingIDs ?? []) + replaced }

    mutating func process(_ update: RecognitionUpdate, source: AppLanguage?, target: AppLanguage,
                          now: TimeInterval) -> CommitBatch {
        guard update.start.isFinite, update.end.isFinite, update.end > update.start,
              update.start >= finalEnd - 0.0001, update.end > finalEnd else { return CommitBatch() }
        var withdrawn: [UUID] = []
        if start != update.start {
            withdrawn = pendingIDs.filter { !revoked.contains($0) }
            resetWindow()
            start = update.start
        }
        if language != source {
            let old = committer?.pendingIDs ?? []
            replaced.append(contentsOf: old)
            withdrawn += old.filter { revoked.insert($0).inserted }
            language = source
            committer = source.map { StreamingCommitter(language: $0, simultaneous: true) }
        }
        var batch = CommitBatch(draft: update.isFinal ? "" : update.text)
        if source != nil, source != target, replaced.isEmpty, let committed = committer?.process(update, now: now) {
            batch = committed
            batch.revisedIDs = batch.revisedIDs.filter { revoked.insert($0).inserted }
        } else if update.isFinal, !update.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let segment = SpeechSegment(text: update.text, start: update.start, end: update.end, committedAtUptime: now)
            batch.segments = [.init(segment: segment, isProvisional: false, subtitleOnly: !replaced.isEmpty, replacesIDs: replaced)]
        }
        batch.revisedIDs = withdrawn + batch.revisedIDs
        if update.isFinal { finalEnd = update.end; resetWindow() }
        return batch
    }

    private mutating func resetWindow() {
        start = nil
        language = nil
        committer = nil
        replaced = []
        revoked = []
    }
}

/// Skip optional model passes when recognition falls behind capture. Every
/// completed window is still submitted in order regardless of this budget.
struct SpeechPreviewCadence {
    private var lastEnd: Double = -.infinity
    private var passCost = 0.0

    mutating func shouldDecode(_ clip: TimedSpeechClip, capturedThrough: Double, windowLimit: Int) -> Bool {
        let duration = clip.end - clip.start
        guard duration >= 1.25, Double(windowLimit) - duration > max(0.20, passCost),
              clip.end - lastEnd >= max(0.85, passCost * 2.5),
              capturedThrough - clip.end <= 0.45 else { return false }
        lastEnd = clip.end
        return true
    }

    mutating func observeCost(_ seconds: Double) {
        // A slow cold pass shouldn't permanently disable previews in later windows.
        passCost = min(2, max(0, seconds))
    }
}

struct TimedWord {
    let text: String
    let end: Double
}

/// Match times against the exact decoded text. Never guess a word's position if
/// tokenization omitted content or the alignment falls outside this audio clip.
func alignedWordEnds(text: String, words: [TimedWord], duration: Double) -> [TextAudioBoundary] {
    var offset = 0
    var cursor = text.startIndex
    var boundaries: [TextAudioBoundary] = []
    var lastTime = 0.0
    for word in words {
        let token = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty { continue }
        while cursor < text.endIndex && text[cursor].isWhitespace { text.formIndex(after: &cursor); offset += 1 }
        guard let span = text.range(of: token, options: [.anchored, .literal], range: cursor..<text.endIndex),
              word.end.isFinite, word.end >= lastTime, word.end <= duration + 0.02 else { break }
        offset += text.distance(from: cursor, to: span.upperBound)
        cursor = span.upperBound
        lastTime = min(duration, word.end)
        boundaries.append(.init(characterOffset: offset, audioEnd: lastTime))
    }
    return boundaries
}
