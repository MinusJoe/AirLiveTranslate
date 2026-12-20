import Foundation

/// Time-indexed evidence for an independent recognition stream. Missing
/// packets, an incomplete final chunk and ambiguous audio all pass through.
struct SileroEvidence {
    static let seconds = 4096.0 / 16000
    private var scores: [Int: Float] = [:]
    private var newest = -1
    mutating func append(index: Int, probability: Float) {
        guard index >= 0, index > newest, (0...1).contains(probability) else { return }
        if index != newest + 1 { scores.removeAll(keepingCapacity: true) }
        newest = index
        scores[index] = probability
        scores.removeValue(forKey: index - 256)
    }

    func isNoise(start: Double, end: Double, mode: ListeningNoise) -> Bool {
        guard mode != .off, start >= 0, end > start, end < 1e9, end - start >= 0.52,
              end - start <= 30, end <= Double(newest + 1) * Self.seconds + 0.035 else { return false }
        let lower = Int(start / Self.seconds)
        let upper = min(newest, Int(ceil(end / Self.seconds)) - 1)
        guard upper > lower else { return false }
        let floor: Float = mode == .strong ? 0.17 : 0.065
        for index in lower...upper {
            guard let score = scores[index], score < floor else { return false }
        }
        return true
    }
}

/// Butterworth high-pass for low-frequency rumble before estimating weak speech.
/// One instance per channel, retained across buffers. No frame look-ahead.
struct HeadsetHighPass: Sendable {
    private let b: Double
    private let a1: Double
    private let a2: Double
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    private var primed = false

    init(sampleRate: Double, cutoff: Double = 80) {
        // Keep the corner below most speech fundamentals, including low voices.
        let k = tan(Double.pi * cutoff / max(8_000, sampleRate))
        let damping = sqrt(2.0) * k
        b = 1 / (1 + damping + k * k)
        a1 = 2 * (k * k - 1) * b
        a2 = (1 - damping + k * k) * b
    }

    mutating func process(_ value: Float) -> Float {
        guard value.isFinite else { primed = false; return 0 }
        let x = Double(value)
        if !primed {
            // A nonzero starting offset must not create a false speech onset.
            x1 = x; x2 = x; y1 = 0; y2 = 0
            primed = true
            return 0
        }
        let y = b * (x - 2 * x1 + x2) - a1 * y1 - a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = abs(y) < 1e-20 ? 0 : y
        return Float(min(1, max(-1, y1)))
    }
}

/// Measured on one high-passed PCM channel. Matching peak and RMS to
/// the same channel prevents a transient on a quiet channel from qualifying
/// an unrelated steady signal for gain.
struct HeadsetChannelLevel {
    private(set) var energy = 0.0
    private(set) var peak: Float = 0
    private var count = 0
    private var crossings = 0
    private var previous: Float = 0

    mutating func add(_ sample: Float) {
        if count > 0, (previous < 0) != (sample < 0) { crossings += 1 }
        previous = sample
        energy += Double(sample) * Double(sample)
        peak = max(peak, abs(sample))
        count += 1
    }

    var rms: Float { count == 0 ? 0 : Float(sqrt(energy / Double(count))) }
    var crossingFraction: Float { count > 1 ? Float(crossings) / Float(count - 1) : 0 }
    func likelyNoise(seconds: Double) -> Bool {
        guard seconds > 0, rms.isFinite, rms > 0 else { return true }
        return !inSpeechBand(seconds: seconds) || Double(crossings) < seconds * 120 ||
            peak <= rms * 1.5 || peak >= rms * 11
    }
    func inSpeechBand(seconds: Double) -> Bool {
        // The downstream 16 kHz detector requires fewer than 128 sign
        // changes per 20 ms. Apply the equivalent bound at the input rate.
        crossings > 0 && Double(crossings) < seconds * 6_400
    }
}

/// Learn stationary backgrounds from the recognition copy. A change of
/// speech shape or a rise above the floor opens the gate without lookahead.
struct AdaptiveSpeechDetector: Sendable {
    private var floor: Float = 0
    private var reference: Float = 0
    private var crossing: Float = 0
    private var steady = 0.0
    private var hangover = 0.0

    mutating func noise(_ level: HeadsetChannelLevel, seconds: Double, mode: ListeningNoise) -> Bool {
        guard mode != .off, seconds > 0, seconds.isFinite, level.rms.isFinite else { return false }
        let power = level.rms
        let changes = level.crossingFraction
        let same = abs(power - reference) <= max(0.00001, reference * 0.075)
            && abs(changes - crossing) < 0.015
        if same { steady = min(2, steady + seconds) }
        else { steady = 0; reference = power; crossing = changes }
        let stationary = steady >= (mode == .strong ? 0.32 : 0.56)
        let shaped = !level.likelyNoise(seconds: seconds)
        if !shaped || stationary || power < floor {
            // Limit learning from impulses. Forget a loud environment quickly.
            let rate = Float(1 - exp(-seconds / (power < floor ? 0.09 : 0.45)))
            floor += (min(0.025, power) - floor) * rate
        }
        let weak = floor > 0.0001 && power < floor * (mode == .strong ? 1.30 : 1.08)
        if shaped && !stationary && (!weak || (!same && level.peak > power * 1.6)) {
            hangover = 0.08
            return false
        }
        hangover = max(0, hangover - seconds)
        return hangover == 0
    }
}

/// Conservative attenuation on the recognition copy only. Preserve onsets
/// and isolated consonants. A new speech-like frame releases the reduction.
struct ListeningNoiseEnvelope: Sendable {
    let mode: ListeningNoise
    private var duration = 0.0
    private var gain: Float = 1

    init(mode: ListeningNoise) { self.mode = mode }

    mutating func update(noise: Bool, seconds: Double) -> (start: Float, end: Float) {
        guard mode != .off, seconds.isFinite, seconds > 0 else { return (1, 1) }
        let previous = gain
        duration = noise ? min(1, duration + seconds) : 0
        if !noise {
            gain = 1
            return (max(0.85, previous), 1)
        }
        let strong = mode == .strong
        let floor: Float = strong ? 0.18 : 0.52
        let target: Float = duration >= (strong ? 0.10 : 0.16) ? floor : 1
        gain += (target - gain) * Float(1 - exp(-seconds / 0.045))
        return (previous, gain)
    }
}

/// A recognition-only gain, after the raw meter and original-audio recorder.
/// Never invent samples in gaps, and never add more than ~15.6 dB.
struct HeadsetGain: Sendable {
    private var floor: Float = 0.00028
    private(set) var factor: Float = 1

    /// Hardware callbacks vary in size. Keep a pause and the next quiet
    /// syllable from sharing one gain decision. Equal slices avoid a tiny
    /// tail that could reset gain at every buffer boundary.
    static func ranges(frames: Int, sampleRate: Double) -> [Range<Int>] {
        guard frames > 0, sampleRate.isFinite, sampleRate > 0 else { return [] }
        let limit = max(1, Int(sampleRate * 0.020))
        let parts = 1 + (frames - 1) / limit
        return (0..<parts).map { index in
            let lower = index * frames / parts
            let upper = (index + 1) * frames / parts
            return lower..<upper
        }
    }

    mutating func update(rms: Float, peak: Float, seconds: Double, inSpeechBand: Bool = true,
                         allChannelPeak: Float = 0) -> (start: Float, end: Float) {
        guard rms.isFinite, peak.isFinite, rms > 0, peak >= rms, seconds > 0, seconds.isFinite else {
            if rms == 0, seconds.isFinite, seconds > 0, floor > 0.00028 {
                floor += Float(1 - exp(-seconds / 0.12)) * (0.00028 - floor)
            }
            factor = 1
            return (1, 1)
        }
        let low = rms < max(0.00045, floor * (factor > 1 ? 1.35 : 1.65))
        let voiceShape = inSpeechBand && rms >= 0.00045 && peak > rms * 1.6
        // A quiet vowel can last across many buffers. Do not raise the
        // noise estimate towards that vowel until it suppresses itself.
        if (low || rms < 0.003) && (!voiceShape || rms < floor) {
            let fraction = Float(1 - exp(-min(0.25, seconds) / (rms < floor ? 0.12 : 0.8)))
            floor += fraction * (min(rms, 0.003) - floor)
        }
        // Cap both ramp ends. A normal-volume syllable after a quiet
        // utterance must not inherit the quiet utterance's boost.
        let ceiling = max(1, min(6, 0.87 / max(peak, allChannelPeak), 0.021 / rms))
        guard voiceShape, !low else {
            factor = 1
            return (1, 1)
        }
        let initial = min(factor, ceiling)
        let smoothing = Float(1 - exp(-min(seconds, 0.25) / 0.055))
        factor = min(ceiling, initial + (ceiling - initial) * smoothing)
        return (initial, factor)
    }
}

/// An adaptive detector for quieter Bluetooth speech. The entry threshold is
/// higher than the continuation threshold. Only speech-like frames may open a
/// weak window. Normal near-field level speech keeps the existing path.
struct HeadsetGate: Sendable {
    private var background: Float = 0.00042
    private var voiced = false

    mutating func accepts(_ frame: [Float], rms: Float, checkingSpeech: Bool = false) -> Bool {
        guard !frame.isEmpty, rms.isFinite else { voiced = false; return false }
        let threshold = voiced ? max(0.00042, background * 1.35) : max(0.00065, background * 1.95)
        var detected = rms > threshold
        if detected {
            var peak: Float = 0
            var changes = 0
            var last = frame[0]
            for value in frame {
                if (last < 0) != (value < 0) { changes += 1 }
                peak = max(peak, abs(value))
                last = value
            }
            // Gain must not turn high-frequency noise into "voice" simply
            // because its amplified RMS crossed the normal-volume threshold.
            detected = changes > 0 && changes < frame.count * 2 / 5 && (rms >= 0.004 || peak > rms * 1.5)
        }
        // A loud rejected hiss is not an estimate of the speech-band floor.
        // Otherwise the first quiet syllables after it cannot reopen the gate.
        if !detected && (!checkingSpeech || rms <= threshold) {
            let weight: Float = rms < background ? 0.20 : 0.025
            background += (min(rms, 0.012) - background) * weight
        }
        voiced = detected
        return detected
    }
}

struct LiveInputDiagnostics: Sendable {
    private(set) var rawDecibels: Float?
    private(set) var windows = 0
    private(set) var emptyWindows = 0
    private(set) var recognised = 0
    private(set) var lastRecognition: Double?
    private(set) var peak: Float = 0
    private(set) var quietSeconds = 0.0
    private var lastSample: Double?
    private var start: Double?
    private var lastPeak: Double?
    private var receivedSignal = false
    private var previousWindows = 0
    private var previousEmpty = 0

    mutating func window(_ began: Bool) {
        if began { windows += 1 } else { emptyWindows += 1 }
    }

    mutating func received(at time: Double, final: Bool) {
        lastRecognition = time
        if final { recognised += 1 }
        quietSeconds = 0
        receivedSignal = false
        previousWindows = windows
        previousEmpty = emptyWindows
    }

    mutating func measure(_ level: Float, at time: Double, decibels: Float? = nil) {
        guard level.isFinite && time.isFinite else { return }
        rawDecibels = decibels?.isFinite == true ? decibels : nil
        let elapsed = min(0.4, max(0, time - (lastSample ?? time)))
        lastSample = time
        if start == nil { start = time }
        if level > peak || time - (lastPeak ?? -.infinity) > 2 {
            peak = level
            lastPeak = time
        }
        if level >= 0.17 { quietSeconds = 0; receivedSignal = true }
        else { quietSeconds += elapsed }
    }

    func warning(at now: Double, automatic: Bool) -> String? {
        guard let start, now - start >= 5, now - (lastRecognition ?? start) >= 5 else { return nil }
        // Natural pauses after a successful recognition need no warning.
        if quietSeconds >= 4.5 && (lastRecognition == nil || emptyWindows > previousEmpty) {
            return "耳机输入偏低，请检查麦克风模式或切换到 iPhone。"
        }
        if automatic && receivedSignal && emptyWindows > previousEmpty &&
            windows - previousWindows <= emptyWindows - previousEmpty {
            return "已检测到声音，尚未识别出文字。可先固定对方的语言。"
        }
        if automatic && receivedSignal && windows == previousWindows && now - (lastRecognition ?? start) > 7 {
            return "有输入但未检测到连续人声，请检查收音位置。"
        }
        return nil
    }
}

/// This test measures the actual raw signal delivered by iOS. A positive
/// result says nothing about language, transcript accuracy, or speech quality.
struct HeadsetProbe: Equatable {
    private(set) var readings = 0
    private(set) var audibleReadings = 0
    private(set) var longestRun = 0
    private var run = 0
    private(set) var peak: Float = 0
    private(set) var highestDecibels: Float?

    mutating func sample(_ value: Float, decibels: Float? = nil) {
        guard value.isFinite else { return }
        readings += 1
        if let decibels, decibels.isFinite { highestDecibels = max(highestDecibels ?? decibels, decibels) }
        peak = max(peak, min(value, 1))
        if value >= 0.17 {
            audibleReadings += 1
            run += 1
            longestRun = max(longestRun, run)
        } else { run = 0 }
    }

    var result: String {
        if readings == 0 { return "耳机远场已接通，但未收到可计量的音频。请重新连接耳机。" }
        if peak == 0 && highestDecibels == nil { return "远场已开启，但收到的音频全为静音。请确认佩戴和系统麦克风模式。" }
        let maximum = highestDecibels.map { String(format: "%.1f dBFS", $0) } ?? "\(Int((peak * 100).rounded()))%"
        if audibleReadings < 3 {
            return "远场已开启，输入持续偏弱（最高 \(maximum)）。请检查系统麦克风模式，或换用手机麦克风。"
        }
        if longestRun < 5 { return "远场已开启，仅检测到间断信号（最高 \(maximum)）。请用连续讲话复测。" }
        return "远场已开启，检测到音频信号（最高 \(maximum)）。请用「仅耳机远场收音」确认旁人讲话是否清晰。"
    }
}

enum WhisperPreset: String, CaseIterable, Identifiable, Sendable {
    case base, small, turbo
    var id: String { rawValue }
    var label: String {
        switch self {
        case .base: "Whisper Base"
        case .small: "Whisper Small"
        case .turbo: "Whisper Large v3 Turbo"
        }
    }
    var identifier: String {
        switch self {
        case .base: "openai_whisper-base"
        case .small: "openai_whisper-small"
        case .turbo: "openai_whisper-large-v3-v20240930_turbo_632MB"
        }
    }
    var tokenizer: String { self == .turbo ? "large-v3" : rawValue }
}

enum LiveTranslationMode: String, CaseIterable, Identifiable, Sendable {
    case local, provider, hybrid
    var id: String { rawValue }
    var label: String {
        switch self {
        case .local: "本机极速"
        case .provider: "模型流式"
        case .hybrid: "本机预译 + 模型校正"
        }
    }
}
