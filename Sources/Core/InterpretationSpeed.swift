import Foundation

/// Timing policy for simultaneous interpretation. None of these values
/// changes the selected voice, playback speed or ordinary listening mode.
enum InterpretationSpeed: String, CaseIterable, Identifiable, Sendable {
    case fast, balanced, accurate

    var id: String { rawValue }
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

/// One picker on the listening page. The original translation profiles stay
/// separate so changing the UI never overwrites a user's selected provider.
enum ListeningStyle: String, CaseIterable, Identifiable {
    case regular, fast, balanced, accurate
    var id: Self { self }

    init(mode: InterpretationMode, speed: InterpretationSpeed) {
        guard mode == .simultaneous else { self = .regular; return }
        switch speed {
        case .fast: self = .fast
        case .balanced: self = .balanced
        case .accurate: self = .accurate
        }
    }

    var speed: InterpretationSpeed? {
        switch self {
        case .regular: nil
        case .fast: .fast
        case .balanced: .balanced
        case .accurate: .accurate
        }
    }

    var title: String { speed.map { $0.title + "同传" } ?? "常规听译" }
    var hint: String {
        switch self {
        case .regular: "常规分句，可单独设置快速响应。"
        case .fast: "更早出字幕和播报，后续可能修订。"
        case .balanced: "边听边译，兼顾速度和完整度。"
        case .accurate: "多听一些再翻译，适合会议。"
        }
    }
}
