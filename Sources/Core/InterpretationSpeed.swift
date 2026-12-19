import Foundation

enum ListeningQuality: String, CaseIterable, Identifiable, Sendable {
    case standard, high
    var id: Self { self }
    var title: String { self == .high ? "高准确度" : "标准" }
    var recognition: InterpretationSpeed { self == .high ? .accurate : .balanced }
    static let key = "live.recognitionQuality"
    static func restored(_ defaults: UserDefaults) -> Self {
        if let raw = defaults.string(forKey: key), let choice = Self(rawValue: raw) { return choice }
        let migrated: Self = defaults.string(forKey: "live.interpretationSpeed") == "accurate" ? .high : .standard
        defaults.set(migrated.rawValue, forKey: key)
        return migrated
    }
}

enum ListeningNoise: String, CaseIterable, Identifiable, Sendable {
    case off, standard, strong
    static let key = "live.noiseFilter"
    var id: Self { self }
    var title: String {
        switch self { case .off: "关闭"; case .standard: "标准"; case .strong: "加强" }
    }
    // Disabling attenuation keeps basic protection against non-speech.
    var gate: InterpretationSpeed {
        switch self { case .off: .fast; case .standard: .balanced; case .strong: .accurate }
    }
}

/// One instance per capture. Input time, rather than callback frequency,
/// controls hysteresis. Neither the selected model nor its confidence floor changes.
final class ListeningPace: @unchecked Sendable {
    let semanticAdvisor = LocalClauseAdvisor()
    private let lock = NSLock()
    private var fasterUntil = -Double.infinity
    private var lastEnd = -Double.infinity

    func observe(_ update: RecognitionUpdate, language: AppLanguage?, pending: Int, audio: Double) {
        let duration = update.end - update.start
        guard duration.isFinite, duration > 0, update.end.isFinite, !update.text.isEmpty else { return }
        let lag = (update.capturedSeconds ?? update.end) - update.end
        let rushed = ListeningSchedule.isRapid(update.text, language: language, duration: duration)
        lock.withLock {
            guard update.end > lastEnd else { return }
            lastEnd = update.end
            if rushed || pending >= 2 || audio >= 3 || lag >= 0.6 {
                fasterUntil = update.end + 2.5
            }
        }
    }

    func accelerated(at end: Double) -> Bool {
        lock.withLock { end.isFinite && end <= fasterUntil }
    }

    func response(_ selected: InterpretationSpeed, at end: Double) -> InterpretationSpeed {
        selected == .balanced && accelerated(at: end) ? .fast : selected
    }
}

/// The system recognizer must stay attached to the same audio stream.
/// Coalesce only growing, non-final readings, never a correction or boundary.
struct SystemPartialCadence {
    private var prior: RecognitionUpdate?

    mutating func shouldForward(_ update: RecognitionUpdate, accelerated: Bool) -> Bool {
        if update.isFinal { prior = nil; return true }
        if let previous = prior, previous.start == update.start, update.end >= previous.end,
           update.text.hasPrefix(previous.text), !previous.text.isEmpty {
            let lag = (update.capturedSeconds ?? update.end) - update.end
            let interval = lag > 0.6 ? 0.22 : (accelerated ? 0.045 : 0.08)
            let extra = update.text.dropFirst(previous.text.count)
            if update.end - previous.end < interval, !extra.contains(where: \.isPunctuation),
               !WhisperLivePolicy.sensitive(String(extra)) { return false }
        }
        prior = update
        return true
    }
}

/// Timing policy for simultaneous interpretation. None of these values
/// changes the selected voice, playback speed or ordinary listening mode.
enum InterpretationSpeed: String, CaseIterable, Identifiable, Sendable {
    case fast, balanced, accurate

    var id: String { rawValue }
    var responseTitle: String { self == .accurate ? "稳健" : title }
    var title: String {
        switch self {
        case .fast: "极速"
        case .balanced: "均衡"
        case .accurate: "准确"
        }
    }

    /// Throttle speculative local translations of Apple's changing results.
    /// A confirmed phrase never waits for this interval.
    var systemPreviewInterval: Duration {
        switch self {
        case .fast: .milliseconds(130)
        case .balanced: .milliseconds(200)
        case .accurate: .milliseconds(320)
        }
    }

    var preview: (first: Double, secondGap: Double, laterGap: Double) {
        switch self {
        case .fast: (0.54, 0.24, 0.34)
        case .balanced: (0.68, 0.32, 0.42)
        case .accurate: (0.90, 0.46, 0.56)
        }
    }

    /// 20 ms frames. Shorten the silence requirement near the hard limit so
    /// a natural breath is preferred to a forced cut inside the next word.
    var window: (limitSeconds: Int, quietFrames: Int, breathFrames: Int) {
        switch self {
        case .fast: (3, 9, 4)
        case .balanced: (4, 12, 5)
        case .accurate: (5, 18, 8)
        }
    }

    /// All intervals are audio seconds, independent of callback speed.
    struct Evidence {
        let sentenceTail: Double
        let clauseTail: Double
        let confirmationTail: Double
        let advance: Double
        let alignmentTolerance: Double
    }

    var evidence: Evidence {
        switch self {
        case .fast:
            Evidence(sentenceTail: 0.12, clauseTail: 0.22, confirmationTail: 0.18,
                     advance: 0.12, alignmentTolerance: 0.18)
        case .balanced:
            Evidence(sentenceTail: 0.15, clauseTail: 0.30, confirmationTail: 0.25,
                     advance: 0.16, alignmentTolerance: 0.18)
        case .accurate:
            Evidence(sentenceTail: 0.22, clauseTail: 0.42, confirmationTail: 0.36,
                     advance: 0.20, alignmentTolerance: 0.12)
        }
    }

    var refinementBudget: (elapsed: Double, lag: Double) {
        switch self {
        case .fast: (0.24, 0.30)
        case .balanced: (0.38, 0.45)
        case .accurate: (0.55, 0.55)
        }
    }

    var softDeadlineFactor: Double {
        switch self {
        case .fast: 0.6
        case .balanced: 1
        case .accurate: 4.0 / 3.0
        }
    }
}

/// Segmentation is independent of the translation service and speech rate.
enum ListeningTiming: String, CaseIterable, Identifiable {
    case clause, sentence
    var id: Self { self }
    static let key = "live.translationTiming"

    var title: String { self == .clause ? "短句优先" : "整句优先" }
    var hint: String {
        switch self {
        case .clause: "稳定的小句先译先播，定稿后可能修订。"
        case .sentence: "等识别定稿后再翻译，长句可能因停顿或识别时限分段。"
        }
    }

    static func restored(from defaults: UserDefaults) -> Self {
        if let saved = defaults.string(forKey: key).flatMap(Self.init(rawValue:)) { return saved }
        // Only a former regular session could explicitly opt out of early output.
        if defaults.string(forKey: "live.interpretationMode") != "simultaneous",
           defaults.object(forKey: "live.lowLatency") as? Bool == false { return .sentence }
        return .clause
    }
}
