import Foundation

/// A snapshot taken when a committed segment reaches the front of the
/// translation queue. No text is dropped to meet a target response time.
struct ListeningSchedule: Equatable, Sendable {
    enum Pace: Equatable, Sendable { case regular, fast, behind }
    let pace: Pace
    private let speed: InterpretationSpeed

    init(segment: SpeechSegment, now: TimeInterval, pending: Int, queuedAudio: TimeInterval,
         simultaneous: Bool, strategy: SimultaneousPlayback, speed: InterpretationSpeed = .balanced) {
        self.speed = simultaneous ? speed : .balanced
        guard simultaneous, strategy != .complete else { pace = .regular; return }
        let age = now - segment.committedAtUptime
        if pending >= 2 || (age.isFinite && age >= 2.0) || queuedAudio >= 4 {
            pace = .behind
            return
        }
        let fast = Self.isRapid(segment.text, language: segment.sourceLanguage, duration: segment.end - segment.start)
        pace = fast || pending > 0 || age >= 0.9 || queuedAudio >= 2 ? .fast : .regular
    }

    static func isRapid(_ text: String, language: AppLanguage?, duration: Double) -> Bool {
        guard duration.isFinite, duration >= 0.8, let language else { return false }
        if language == .chinese || language == .japanese {
            let count = text.filter(\.isLetter).count
            return count >= 7 && Double(count) / duration >= 6
        }
        let words = text.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isLetter) }.count
        return words >= 5 && Double(words) / duration >= 3.2
    }

    /// These are soft deadlines only. The service worker checks that a
    /// fallback is usable, and still enforces the original absolute deadline.
    func adjust(_ budget: TranslationLatencyBudget) -> TranslationLatencyBudget {
        let first: TimeInterval
        let stall: TimeInterval
        switch pace {
        case .regular: first = budget.first; stall = budget.stall
        case .fast: first = min(2.4, budget.first); stall = min(2.8, budget.stall)
        case .behind: first = min(1.4, budget.first); stall = min(1.8, budget.stall)
        }
        let factor = speed.softDeadlineFactor
        return .init(first: min(first * factor, budget.total), stall: min(stall * factor, budget.total),
                     total: budget.total)
    }

    /// Freeze the translation delay contribution per job so prefetching
    /// and playback calculate the same speech rate on an unchanged queue.
    static func voiceRate(job: SpeechJob, base: Float, following: TimeInterval, adaptive: Bool,
                          simultaneous: Bool, strategy: SimultaneousPlayback) -> Float {
        let canAccelerate = adaptive && (!simultaneous || strategy != .complete)
        var load = following
        if simultaneous && strategy == .catchUp, job.captionID != nil {
            let delay = job.queuedAtUptime - job.committedAtUptime
            if delay.isFinite { load = max(load, min(6, delay)) }
        }
        return SpeechPacing.rate(base: base, queuedSeconds: load, adaptive: canAccelerate,
                                 sourcePace: job.sourcePace)
    }

    static func keepListening(after error: Error, simultaneous: Bool, remote: Bool, automaticLanguage: Bool) -> Bool {
        guard !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return false }
        // This policy applies only to the translation of one phrase, never
        // to microphone, permission, recognition or playback failures.
        // A rejected or malformed answer is not a reason to stop capturing.
        return remote || simultaneous || automaticLanguage
    }
}

extension SegmentQueue {
    /// For ongoing interpretation, keep the transcript when the provider
    /// can't keep up. The ordinary pop/append API remains lossless.
    mutating func appendWhileListening(_ segment: SpeechSegment, omitted: (UUID, PipelineError) -> Void) throws {
        while true {
            do { try append(segment); return }
            catch PipelineError.backlog {
                guard let first = items.first else { throw PipelineError.backlog }
                remove(ids: [first.id])
                omitted(first.id, .backlog)
            } catch PipelineError.oversizedSegment {
                omitted(segment.id, .oversizedSegment)
                return
            }
        }
    }

    mutating func nextWhileListening(now: Date = Date(), expired: (UUID) -> Void) throws -> SpeechSegment? {
        while true {
            do { return try pop(now: now) }
            catch PipelineError.staleSegment {
                guard let first = items.first else { return nil }
                remove(ids: [first.id])
                expired(first.id)
            }
        }
    }
}
