import Foundation

/// An immutable policy travels with each 16 kHz clip. The three labels match
/// listening, but the thresholds and the stored selection are conversation-only.
struct DialogueRecognition: Equatable, Sendable {
    let speed: InterpretationSpeed
    static let key = "dialogue.recognitionSpeed"

    var hint: String {
        switch speed {
        case .fast: "更快接话，适合安静环境。"
        case .balanced: "兼顾短句和降噪，适合日常对话。"
        case .accurate: "加强杂音过滤，极短的回答可能被忽略。"
        }
    }

    // Frame counts are in 20 ms units. Keep enough lead-in for quiet consonants.
    var window: (seconds: Int, pause: Int, voiced: Int, run: Int) {
        switch speed {
        case .fast: (4, 12, 6, 3)
        case .balanced: (5, 17, 8, 4)
        case .accurate: (7, 23, 10, 6)
        }
    }

    var minimumSpeech: Float {
        Float(window.voiced) * 0.020
    }

    // The diarizer counts ~16.9 ms frames and requires strictly more
    // active frames than this floor. Its duration check still applies.
    var minimumActiveFrames: Float {
        switch speed {
        case .fast: 7
        case .balanced: 9
        case .accurate: 10
        }
    }

    /// Clamp the model's padded output to the actual audio, merging overlaps
    /// so that two speakers talking together do not double the evidence.
    func evidence(in intervals: [(start: Double, end: Double)], sampleCount: Int) -> DialogueSpeechEvidence? {
        let duration = Double(sampleCount) / 16_000
        guard duration > 0 else { return nil }
        var last = 0.0
        var spoken = 0.0
        let valid = intervals.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
        for span in valid.sorted(by: { $0.start < $1.start }) {
            let start = max(last, span.start)
            let end = min(duration, span.end)
            guard end > start else { continue }
            spoken += end - start
            last = end
        }
        // Do not decode an entire noisy window based on one tiny patch of speech.
        let share: Double
        switch speed {
        case .fast: share = 0.08
        case .balanced: share = 0.15
        case .accurate: share = 0.23
        }
        guard spoken + 0.0001 >= max(Double(minimumSpeech), duration * share) else { return nil }
        return DialogueSpeechEvidence(speed: speed, seconds: spoken)
    }
}

/// A menu change affects the next utterance. Only a scalar crosses the audio
/// boundary, with no restart, buffer drain or per-frame hop to the main actor.
final class DialogueRecognitionControl: @unchecked Sendable {
    private let lock = NSLock()
    private var value: InterpretationSpeed

    init(_ speed: InterpretationSpeed) { value = speed }

    var speed: InterpretationSpeed {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// This runs only for potential speech frames above the existing mic or
/// headset level threshold. It rejects DC, rumble, broadband hiss and sharp
/// impulses. There is no extra gain and no filtering of the PCM sent to ASR.
struct DialogueFrameGate {
    private var run = 0
    private var longest = 0
    private var lowest: Float = .greatestFiniteMagnitude
    private var highest: Float = 0
    private var shaped = 0
    private var tonalFrames = 0
    private var aperiodicFrames = 0
    private var periodicFrames = 0
    private var periodicLow: Float = .greatestFiniteMagnitude
    private var periodicHigh: Float = 0
    private var shapedPeriodic = 0
    private var slopeLow: Float = .greatestFiniteMagnitude
    private var slopeHigh: Float = 0
    private var hasDecay = false
    private var previousPeriodic = false
    private var hasPair = false

    mutating func observe(_ frame: [Float], candidate: Bool, rms: Float) -> Bool {
        guard candidate, rms.isFinite, rms > 0, let first = frame.first else {
            run = 0; tonalFrames = 0; previousPeriodic = false
            return false
        }
        var peak: Float = 0
        var changes = 0
        var last = first
        var difference: Float = 0
        for value in frame {
            if (last < 0) != (value < 0) { changes += 1 }
            let step = value - last
            difference += step * step
            peak = max(peak, abs(value))
            last = value
        }
        let slope = difference / (rms * rms * Float(frame.count))
        guard changes >= 2, changes < frame.count * 2 / 5, slope.isFinite,
              (0.0009...1.45).contains(slope), peak < 11 * rms else { run = 0; previousPeriodic = false; return false }
        // A continuous tone must not keep a real utterance open until the
        // hard limit. Allow a few low-crest frames inside a voiced syllable.
        tonalFrames = peak <= rms * 1.51 ? tonalFrames + 1 : 0
        let periodic = Self.hasPeriod(frame)
        aperiodicFrames = periodic ? 0 : aperiodicFrames + 1
        // Allow up to 80 ms of consonants. Wind should count toward the
        // quiet tail once it no longer follows a voiced syllable.
        guard tonalFrames < 4, aperiodicFrames <= 4 else {
            run = 0; previousPeriodic = false
            return false
        }
        if periodic {
            periodicFrames += 1
            hasDecay = hasDecay || rms < periodicHigh * 0.92
            periodicLow = min(periodicLow, rms)
            periodicHigh = max(periodicHigh, rms)
            slopeLow = min(slopeLow, slope)
            slopeHigh = max(slopeHigh, slope)
            if peak > rms * 1.6 { shapedPeriodic += 1 }
            hasPair = hasPair || previousPeriodic
        }
        previousPeriodic = periodic
        run += 1
        longest = max(longest, run)
        highest = max(highest, rms)
        lowest = min(lowest, rms)
        if peak > rms * 1.6 { shaped += 1 }
        return true
    }

    /// Normalized short-time autocorrelation on a pre-emphasized copy.
    /// Test lags of 2.5–13 ms without delaying the next frame or changing
    /// the audio passed to the speaker and transcription models.
    private static func hasPeriod(_ frame: [Float]) -> Bool {
        guard frame.count == 320 else { return false }
        var filtered = frame
        for i in 1..<frame.count { filtered[i] = frame[i] - 0.8 * frame[i - 1] }
        filtered[0] = 0
        for lag in stride(from: 40, through: 208, by: 4) {
            var cross: Float = 0
            var energy: Float = 0
            for i in lag..<filtered.count {
                let a = filtered[i]
                let b = filtered[i - lag]
                cross += a * b
                energy += a * a + b * b
            }
            if energy > 0 && 2 * cross >= 0.48 * energy { return true }
        }
        return false
    }

    // A fixed sound amplified by the headset gain ramp gets louder without
    // changing shape. A syllable can also change shape before its level falls.
    private var hasModulation: Bool { hasDecay || slopeHigh > slopeLow * 1.30 }

    /// Live recognition has no downstream diarizer. Require changing energy
    /// on periodic frames themselves, not just a transient beside a steady hum.
    /// These counters only increase in strength within a window, so any
    /// published preview will also have a final to confirm or revoke it.
    func liveEvidence(speed: InterpretationSpeed, voiced: Int, continuation: Bool,
                      quality: ListeningQuality? = nil) -> DialogueSpeechEvidence? {
        let policy = DialogueRecognition(speed: speed)
        let tail = continuation && voiced < policy.window.voiced
        let required = tail ? 3 : policy.window.voiced
        let minRun = tail ? 3 : policy.window.run
        let variation: Float
        switch speed {
        case .fast: variation = 1.15
        case .balanced: variation = 1.18
        case .accurate: variation = 1.24
        }
        guard voiced >= required, longest >= minRun, hasPair,
              periodicFrames >= max(3, required / 2), shapedPeriodic >= (tail ? 1 : 2),
              periodicHigh > periodicLow * variation, hasModulation || tail else { return nil }
        return DialogueSpeechEvidence(speed: quality?.recognition ?? speed, seconds: Double(voiced) * 0.020)
    }

    func accepts(_ policy: DialogueRecognition, voiced: Int) -> Bool {
        guard voiced >= policy.window.voiced, longest >= policy.window.run,
              periodicFrames >= 3, hasPair, hasModulation else { return false }
        // A steady tone can easily exceed a volume threshold for several seconds.
        switch policy.speed {
        case .fast: return highest > lowest * 1.08 && shaped >= 1
        case .balanced: return highest > lowest * 1.14 && shaped >= 2
        case .accurate: return highest > lowest * 1.24 && shaped >= 4
        }
    }
}

struct DialogueSpeechEvidence: Sendable {
    let speed: InterpretationSpeed
    let seconds: Double

    private var short: Bool { seconds < 0.62 }
    var languageFloor: Float {
        switch speed {
        case .fast: short ? 0.69 : 0.60
        case .balanced: short ? 0.80 : 0.68
        case .accurate: short ? 0.90 : 0.78
        }
    }

    var allowsUncertainOriginal: Bool { speed == .fast && seconds >= 1.2 }

    func acceptsLanguage(_ probability: Float) -> Bool {
        probability.isFinite && (languageFloor...1).contains(probability)
    }

    func acceptsWhisper(average: Float, noSpeech: Float, compression: Float) -> Bool {
        guard average.isFinite, noSpeech.isFinite, compression.isFinite, (0...1).contains(noSpeech) else { return false }
        // The pinned WhisperKit decoder may leave noSpeech at zero. It must
        // never be the only test for background sounds.
        switch speed {
        case .fast: return average >= (short ? -0.95 : -1.15) && noSpeech < 0.72 && compression < 2.8
        case .balanced: return average >= (short ? -0.75 : -1.0) && noSpeech < 0.60 && compression < 2.5
        case .accurate: return average >= (short ? -0.60 : -0.85) && noSpeech < 0.48 && compression < 2.3
        }
    }

    func acceptsSenseVoice(event: String?, probability: Float, noSpeech: Float) -> Bool {
        guard probability.isFinite, noSpeech.isFinite, (0...1).contains(probability), (0...1).contains(noSpeech) else { return false }
        let limit: Float
        switch speed {
        case .fast: limit = 0.70
        case .balanced: limit = 0.52
        case .accurate: limit = 0.40
        }
        guard noSpeech < limit else { return false }
        switch event {
        case "Speech", "Speech_Noise": return true
        case nil, "Event_UNK": return !short || speed == .fast
        default: return probability < limit && !short
        }
    }

    /// Even Fast mode must not feed a language guess to the live interpreter.
    func acceptsLiveText(_ text: String, language: AppLanguage?) -> Bool {
        language != nil && acceptsText(text, language: language)
    }

    func acceptsText(_ text: String, language: AppLanguage?) -> Bool {
        let symbols = text.filter { $0.isLetter || $0.isNumber }
        guard !symbols.isEmpty else { return false }
        // Only fast mode may retain a longer, unlabelled original for manual
        // correction. Never let an uncertain fragment steer a conversation.
        if language == nil && (!allowsUncertainOriginal || symbols.count < 4) { return false }
        let compact = language == .chinese || language == .japanese || language == .korean
        let maximum = (compact ? 5 : 10) + Int(seconds * (compact ? 13 : 29))
        return symbols.count <= maximum
    }
}
