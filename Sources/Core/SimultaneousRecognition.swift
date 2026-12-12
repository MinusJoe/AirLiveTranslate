import Foundation

/// Ephemeral, local-only text. It never creates a caption or a speech job.
struct LocalPreviewText: Equatable, Sendable {
    let original: String
    let source: AppLanguage
    let target: AppLanguage

    init?(_ text: String, source: AppLanguage?, target: AppLanguage) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let source, source != target, text.count <= 300,
              text.lazy.filter(\.isLetter).prefix(4).count == 4 else { return nil }
        self.original = text
        self.source = source
        self.target = target
    }

    // For coalescing work only. Display and reuse always require exact text.
    func isPrefix(of next: LocalPreviewText) -> Bool {
        guard source == next.source, target == next.target, next.original.hasPrefix(original) else { return false }
        let tail = next.original.dropFirst(original.count)
        guard let first = tail.first else { return true }
        if "'’".contains(first) { return false }
        if original.last?.isNumber == true && (first.isNumber || ".,，．:：%％".contains(first)) { return false }
        return first.isWhitespace || first.isPunctuation || source == .chinese || source == .japanese
    }
}

/// Keep at most one speculative local translation in progress. A newer partial
/// can replace a queued one, but only its exact translation may reach the UI.
@MainActor
final class LocalPreviewTranslator {
    typealias Translate = @MainActor (LocalPreviewText) async throws -> String
    private let translate: Translate
    private let cancelSession: @MainActor () -> Void
    private let display: @MainActor (String) -> Void
    private var latest: LocalPreviewText?
    private var pending: LocalPreviewText?
    private var task: Task<Void, Never>?
    private(set) var visible: LocalPreviewText?

    init(translate: @escaping Translate, cancelSession: @escaping @MainActor () -> Void,
         display: @escaping @MainActor (String) -> Void) {
        self.translate = translate
        self.cancelSession = cancelSession
        self.display = display
    }

    @discardableResult
    func submit(_ input: LocalPreviewText) -> Task<Void, Never>? {
        if visible == input { return nil }
        if visible != nil { visible = nil; display("") }
        if let pending {
            if pending.isPrefix(of: input) {
                latest = input
                return task
            }
            clear()
        }
        latest = input
        pending = input
        task = Task { [weak self, translate] in
            var request = input
            while !Task.isCancelled {
                let result = try? await translate(request)
                guard let self, !Task.isCancelled, let current = self.latest else { return }
                if current != request {
                    request = current
                    self.pending = current
                    continue
                }
                self.pending = nil
                self.task = nil
                if let text = result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    self.visible = current
                    self.display(text)
                }
                return
            }
        }
        return task
    }

    func clear(release: Bool = false) {
        if release || task != nil {
            task?.cancel()
            task = nil
            cancelSession()
        }
        latest = nil
        pending = nil
        if visible != nil { visible = nil; display("") }
    }
}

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
    private var windowStart: Double?
    private var passes = 0

    mutating func shouldDecode(_ clip: TimedSpeechClip, capturedThrough: Double, windowLimit: Int) -> Bool {
        let duration = clip.end - clip.start
        let count = clip.start == windowStart ? passes : 0
        // Reserve a second observation for confirmation. With a one-second
        // first pass, a 2.5x delay would always exceed a four-second window.
        let interval = count == 0 ? 0 : max(0.60, passCost * (count == 1 ? 1.15 : 2.5))
        guard duration >= 1.0, Double(windowLimit) - duration > max(0.25, passCost + 0.08),
              clip.end - lastEnd >= interval,
              capturedThrough - clip.end <= 0.45 else { return false }
        windowStart = clip.start
        passes = count + 1
        lastEnd = clip.end
        return true
    }

    mutating func observeCost(_ seconds: Double) {
        // A slow cold pass shouldn't permanently disable previews in later windows.
        passCost = min(2, max(0, seconds))
    }
}

struct TimedHypothesis: Sendable {
    let text: String
    let source: AppLanguage?
    let boundaries: [TextAudioBoundary]
    let nextLanguageHint: String?

    func update(for clip: TimedSpeechClip, final: Bool) -> RecognitionUpdate {
        let times = boundaries.map { TextAudioBoundary(characterOffset: $0.characterOffset, audioEnd: clip.start + $0.audioEnd) }
        return RecognitionUpdate(text: text, isFinal: final, start: clip.start, end: clip.end, boundaries: times)
    }
}

/// One speculative pass per listener at a time. The FIFO keeps advancing while
/// this worker runs, so an endpoint can cancel an obsolete pass immediately.
actor SpeechPreviewWorker {
    typealias Decode = @Sendable (TimedSpeechClip, String?) async throws -> TimedHypothesis?
    typealias Receive = @MainActor @Sendable (RecognitionUpdate, AppLanguage?) -> Void

    private let decode: Decode
    private let receive: Receive
    private var cadence = SpeechPreviewCadence()
    private var task: Task<Void, Never>?
    private var hint: (start: Double, tag: String)?

    init(decode: @escaping Decode, receive: @escaping Receive) {
        self.decode = decode
        self.receive = receive
    }

    @discardableResult
    func submit(_ clip: TimedSpeechClip, capturedThrough: Double, windowLimit: Int) -> Task<Void, Never>? {
        guard !Task.isCancelled, task == nil,
              cadence.shouldDecode(clip, capturedThrough: capturedThrough, windowLimit: windowLimit) else { return nil }
        // Consume each hint at most once, and only for more audio from the same window.
        let language = hint?.start == clip.start ? hint?.tag : nil
        hint = nil
        task = Task {
            let began = ProcessInfo.processInfo.systemUptime
            let result = try? await decode(clip, language)
            guard !Task.isCancelled else { return }
            cadence.observeCost(ProcessInfo.processInfo.systemUptime - began)
            if let result {
                if language == nil, let tag = result.nextLanguageHint { hint = (clip.start, tag) }
                let update = result.update(for: clip, final: false)
                await MainActor.run { [receive] in
                    if !Task.isCancelled { receive(update, result.source) }
                }
            }
            if !Task.isCancelled { task = nil }
        }
        return task
    }

    func endWindow() {
        task?.cancel()
        task = nil
        hint = nil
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
