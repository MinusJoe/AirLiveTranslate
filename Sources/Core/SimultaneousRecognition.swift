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

    // Coalescing is less restrictive than displaying a partial translation.
    func isPrefix(of next: LocalPreviewText) -> Bool {
        guard source == next.source, target == next.target, next.original.hasPrefix(original) else { return false }
        let tail = next.original.dropFirst(original.count)
        guard let first = tail.first else { return true }
        if "'’".contains(first) { return false }
        if original.last?.isNumber == true && (first.isNumber || ".,，．:：%％".contains(first)) { return false }
        return first.isWhitespace || first.isPunctuation || source == .chinese || source == .japanese
    }

    func canRoll(into next: LocalPreviewText) -> Bool {
        guard isPrefix(of: next), original != next.original,
              !ClauseBoundary.needsMoreContext(original, language: source),
              !WhisperLivePolicy.sensitive(next.original) else { return false }
        let extensionText = next.original.dropFirst(original.count)
        return extensionText.count <= 96 && !extensionText.contains(where: { "?!？！".contains($0) })
            && extensionText.range(of: #"(?i)\b(?:but|however|instead|actually|rather|although)\b|但是|不过|然而|けど|しかし|하지만"#,
                                   options: .regularExpression) == nil
    }
}

/// Keep at most one speculative local translation in progress. A newer partial
/// can replace a queued one. The display may retain a safe prefix while
/// it grows, but only an exact source match may be reused on commit.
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
    private var anchors: [(input: LocalPreviewText, translated: String)] = []
    private(set) var isIncremental = false
    var onIncrement: (@MainActor () -> Void)?

    private func increment(_ input: LocalPreviewText) -> (LocalPreviewText, String)? {
        guard !anchors.isEmpty else { return nil }
        let cuts = ClauseBoundary.candidates(in: Array(input.original), after: 0, language: input.source, simultaneous: true)
        guard let anchor = anchors.last(where: { cuts.contains($0.input.original.count) && $0.input.canRoll(into: input) }),
              let suffix = LocalPreviewText(ClauseBoundary.fragment(String(input.original.dropFirst(anchor.input.original.count))),
                                            source: input.source, target: input.target) else { return nil }
        return (suffix, anchor.translated)
    }

    private func show(_ input: LocalPreviewText, result: String, base: String?) {
        visible = input
        isIncremental = base != nil
        if let base {
            onIncrement?()
            let separator = input.target == .chinese || input.target == .japanese ? "　" : " "
            display(base + separator + result)
        } else {
            anchors.append((input, result))
            if anchors.count > 4 { anchors.removeFirst() }
            display(result)
        }
    }

    init(translate: @escaping Translate, cancelSession: @escaping @MainActor () -> Void,
         display: @escaping @MainActor (String) -> Void) {
        self.translate = translate
        self.cancelSession = cancelSession
        self.display = display
    }

    @discardableResult
    func submit(_ input: LocalPreviewText) -> Task<Void, Never>? {
        if visible == input {
            if pending != nil {
                task?.cancel(); task = nil
                cancelSession()
                pending = nil
                latest = input
            }
            return nil
        }
        if let shown = visible, !shown.canRoll(into: input) {
            visible = nil
            anchors.removeAll()
            isIncremental = false
            display("")
        }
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
                let delta = self?.increment(request)
                let result = try? await translate(delta?.0 ?? request)
                guard let self, !Task.isCancelled, let current = self.latest else { return }
                if current != request {
                    if request.canRoll(into: current),
                       let text = result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                        self.show(request, result: text, base: delta?.1)
                    }
                    request = current
                    self.pending = current
                    continue
                }
                self.pending = nil
                self.task = nil
                if let text = result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    self.show(current, result: text, base: delta?.1)
                } else if self.visible != nil {
                    self.visible = nil
                    self.anchors.removeAll()
                    self.isIncremental = false
                    self.display("")
                }
                return
            }
        }
        return task
    }

    func resumeLatestIfNeeded() {
        guard task == nil, let latest, latest != visible else { return }
        submit(latest)
    }

    func clear(release: Bool = false) {
        if release || task != nil {
            task?.cancel()
            task = nil
            cancelSession()
        }
        latest = nil
        anchors.removeAll()
        isIncremental = false
        pending = nil
        if visible != nil { visible = nil; display("") }
    }
}

/// A short-lived language preference for speculative text only. Never
/// relabel a competing language or reject an authoritative final reading.
struct ListeningLanguageLock {
    private(set) var preferred: AppLanguage?
    private var previous: AppLanguage?
    private var lastEnd = -Double.infinity
    private var challenge: (language: AppLanguage, start: Double, end: Double)?

    mutating func accepts(_ update: RecognitionUpdate, language: AppLanguage?) -> Bool {
        if update.start - lastEnd > 8 { self = Self() }
        guard let language, !update.text.isEmpty else {
            if update.isFinal { challenge = nil }
            return true
        }
        if update.isFinal {
            guard update.end > lastEnd else { return true }
            preferred = language == previous ? language : nil
            lastEnd = update.end
            previous = language
            challenge = nil
            return true
        }
        guard let preferred, preferred != language else { challenge = nil; return true }
        if let challenge, challenge.language == language, challenge.start == update.start,
           update.end - challenge.end >= 0.12 { return true }
        if challenge?.language != language || challenge?.start != update.start {
            challenge = (language, update.start, update.end)
        }
        return false
    }
}

/// Tracks successive transcriptions of one growing audio window. Only the final
/// observation owns the window; previews never become separate, overlapping finals.
struct AutomaticInterpretationStream {
    private let speed: InterpretationSpeed
    private let pace: ListeningPace?
    private var start: Double?
    private var language: AppLanguage?
    private var committer: StreamingCommitter?
    private var replaced: [UUID] = []
    private var revoked: Set<UUID> = []
    private var finalEnd: Double = -.infinity
    var pendingIDs: [UUID] { (committer?.pendingIDs ?? []) + replaced }

    init(speed: InterpretationSpeed = .balanced, pace: ListeningPace? = nil) {
        self.speed = speed
        self.pace = pace
    }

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
            committer = source.map { StreamingCommitter(timing: .clause, language: $0, speed: speed, pace: pace) }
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
    private let speed: InterpretationSpeed
    private let pace: ListeningPace?
    private var lastEnd: Double = -.infinity
    private var passCost = 0.0
    private var windowStart: Double?
    private var passes = 0

    init(speed: InterpretationSpeed = .balanced, pace: ListeningPace? = nil) {
        self.speed = speed
        self.pace = pace
    }

    mutating func shouldDecode(_ clip: TimedSpeechClip, capturedThrough: Double, windowLimit: Int) -> Bool {
        let duration = clip.end - clip.start
        if windowStart != clip.start {
            // A cold pass can cost >2 s and leave no room for previews in
            // a 3 s window. Relax once per fully skipped window, never once
            // per callback, so a stale cost cannot lock out future previews.
            if windowStart != nil && passes == 0 { passCost *= 0.6 }
            windowStart = clip.start
            passes = 0
        }
        // These are minimum gaps. All three modes back off on a slow model
        // and reserve enough time for the final hypothesis.
        let timing = (pace?.response(speed, at: clip.end) ?? speed).preview
        let first = min(1.0, max(timing.first, passCost * 0.9))
        let interval = passes == 0 ? 0 : (passes == 1 ? max(timing.secondGap, passCost * 1.15)
                                                        : max(timing.laterGap, passCost * 1.85))
        guard capturedThrough.isFinite, duration + 0.00001 >= first,
              Double(windowLimit) - duration > max(0.25, passCost + 0.08),
              clip.end - lastEnd + 0.00001 >= interval,
              capturedThrough - clip.end <= 0.45 else { return false }
        passes += 1
        lastEnd = clip.end
        return true
    }

    mutating func observeCost(_ seconds: Double) {
        // A slow cold pass shouldn't permanently disable previews in later windows.
        guard seconds.isFinite, seconds >= 0 else { return }
        passCost = min(2, max(passCost * 0.6, seconds))
    }
}

struct TimedHypothesis: Sendable {
    let text: String
    let source: AppLanguage?
    let boundaries: [TextAudioBoundary]
    let nextLanguageHint: String?
    var languageSwitch: SpeechLanguageSwitch?
    var reviewed = false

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
    typealias OnWindow = @MainActor @Sendable (Bool) -> Void
    typealias CanSplit = @MainActor @Sendable () -> Bool
    typealias DecodeLive = @Sendable (TimedSpeechClip, String?, WhisperContinuity?, Bool) async throws -> TimedHypothesis?

    private let decode: DecodeLive
    private let receive: Receive
    private let onWindow: OnWindow
    private let canSplit: CanSplit
    private let captured: @Sendable () -> Double
    private var cadence: SpeechPreviewCadence
    private var task: Task<Void, Never>?
    private var hint: (start: Double, tag: String, checkedAt: Double, remaining: Int)?
    private var lastVerifiedTag: String?
    private var overlap: WhisperContinuity?
    private var finalTask: Task<Void, Error>?
    private var finalizing = false

    init(speed: InterpretationSpeed = .balanced, decode: @escaping Decode, receive: @escaping Receive) {
        self.cadence = SpeechPreviewCadence(speed: speed)
        self.decode = { clip, hint, _, _ in try await decode(clip, hint) }
        self.onWindow = { _ in }
        self.canSplit = { false }
        self.captured = { 0 }
        self.receive = receive
    }

    init(speed: InterpretationSpeed = .balanced, pace: ListeningPace? = nil,
         decodeLive: @escaping DecodeLive, captured: @escaping @Sendable () -> Double,
         canSplit: @escaping CanSplit = { false }, onWindow: @escaping OnWindow, receive: @escaping Receive) {
        self.cadence = SpeechPreviewCadence(speed: speed, pace: pace)
        self.decode = decodeLive
        self.captured = captured
        self.canSplit = canSplit
        self.onWindow = onWindow
        self.receive = receive
    }

    @discardableResult
    func submit(_ clip: TimedSpeechClip, capturedThrough: Double, windowLimit: Int) -> Task<Void, Never>? {
        guard !Task.isCancelled, task == nil, finalTask == nil,
              cadence.shouldDecode(clip, capturedThrough: capturedThrough, windowLimit: windowLimit) else { return nil }
        // A single confident detection buys one preview, two agreeing checks
        // buy at most two. Expiry is measured in audio time, not callbacks.
        if hint?.start != clip.start { lastVerifiedTag = nil }
        let language: String?
        if let lease = hint, lease.start == clip.start, clip.end - lease.checkedAt <= 1.0, lease.remaining > 0 {
            language = lease.tag
            hint?.remaining -= 1
        } else {
            language = nil
            hint = nil
        }
        let context = overlap.flatMap { $0.isAdjacent(to: clip) ? $0 : nil }
        task = Task {
            let began = ProcessInfo.processInfo.systemUptime
            let result = try? await decode(clip, language, context, false)
            guard !Task.isCancelled else { return }
            cadence.observeCost(ProcessInfo.processInfo.systemUptime - began)
            if let result {
                if language == nil, let tag = result.nextLanguageHint, let source = result.source,
                   AppLanguage(rawValue: tag) == source {
                    hint = (clip.start, tag, clip.end, lastVerifiedTag == tag ? 2 : 1)
                    lastVerifiedTag = tag
                } else if language == nil || language.flatMap(AppLanguage.init(rawValue:)) != result.source {
                    lastVerifiedTag = nil
                    hint = nil
                }
                let update = result.update(for: clip, final: false)
                await MainActor.run { [receive] in
                    if !Task.isCancelled { receive(update, result.source) }
                }
            } else {
                hint = nil
                lastVerifiedTag = nil
            }
            if !Task.isCancelled { task = nil }
        }
        return task
    }

    func endWindow() {
        task?.cancel()
        task = nil
        hint = nil
        lastVerifiedTag = nil
    }

    /// Leave the single microphone reader free to convert the next utterance
    /// while one final is decoding. A second endpoint waits for the first,
    /// applying backpressure to the existing bounded FIFO without dropping
    /// windows or spawning an unbounded number of inference tasks.
    func ingest(_ clips: [TimedSpeechClip], partial: TimedSpeechClip?, windowLimit: Int) async throws {
        try Task.checkCancellation()
        if !finalizing { try await drainFinal() }
        for clip in clips {
            endWindow()
            try await drainFinal()
            try Task.checkCancellation()
            let context = overlap.flatMap { $0.isAdjacent(to: clip) ? $0 : nil }
            overlap = nil
            finalizing = true
            finalTask = Task {
                defer { finalizing = false }
                try Task.checkCancellation()
                await MainActor.run { [onWindow] in if !Task.isCancelled { onWindow(true) } }
                try Task.checkCancellation()
                let result = try await decode(clip, nil, context, true)
                try Task.checkCancellation()
                let capturedThrough = captured()
                let split = result.flatMap {
                    $0.languageSwitch?.finals(for: $0, clip: clip, captured: capturedThrough)
                }
                let times = result?.update(for: clip, final: true).boundaries ?? []
                let update = RecognitionUpdate(text: result?.text ?? "", isFinal: true, start: clip.start, end: clip.end,
                                               boundaries: times, capturedSeconds: capturedThrough,
                                               reviewed: result?.reviewed == true)
                let separated = await MainActor.run { [receive, onWindow, canSplit] in
                    guard !Task.isCancelled else { return false }
                    // Check the actual committer immediately before delivery.
                    // An already spoken prefix must reconcile against one
                    // whole-window final, never two competing confirmations.
                    if let split, canSplit() {
                        for part in split { receive(part.update, part.source) }
                        return true
                    }
                    if update.text.isEmpty { onWindow(false) }
                    receive(update, result?.source)
                    return false
                }
                try Task.checkCancellation()
                var tail = result
                if separated, let last = split?.last {
                    tail = TimedHypothesis(text: last.update.text, source: last.source,
                                           boundaries: [], nextLanguageHint: nil)
                }
                overlap = WhisperContinuity(clip, hypothesis: tail, windowLimit: clip.windowLimit ?? windowLimit)
            }
        }
        if let partial, finalTask == nil {
            submit(partial, capturedThrough: captured(), windowLimit: windowLimit)
        }
    }

    private func drainFinal() async throws {
        guard let pending = finalTask else { return }
        defer { finalTask = nil }
        try await withTaskCancellationHandler {
            try await pending.value
        } onCancel: { pending.cancel() }
    }

    func finish() async throws {
        endWindow()
        defer { overlap = nil }
        try await drainFinal()
    }

    func cancel() {
        endWindow()
        finalTask?.cancel()
        finalTask = nil
        overlap = nil
    }
}

struct TimedWord {
    let text: String
    let end: Double
    var start: Double? = nil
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
