import Foundation

enum DialogueDevice: String, CaseIterable {
    case phone = "仅用手机"
    case headphones = "使用耳机"
}

enum DialoguePlayback: Equatable {
    case phoneSpeaker(AppLanguage)
    case earpiece(AppLanguage)
}

enum VoiceParty: Equatable, Sendable {
    case wearer, languageSide(AppLanguage), guest(Int), unidentified

    var isLanguageSide: Bool {
        if case .languageSide = self { return true }
        return false
    }

    var label: String {
        switch self {
        case .wearer: return "我"
        case .languageSide(let language): return language.localizedName + "发言"
        case .guest(let index): return "对方 " + String(UnicodeScalar(65 + index)!)
        case .unidentified: return "说话人待确认"
        }
    }

    static let assignable: [VoiceParty] = [.wearer] + (0..<8).map { .guest($0) }
}

struct VoiceGallery {
    private var guests: [Int: [Float]] = [:]
    private var labelOnly: [UUID: Int] = [:]
    static let dimension = 256
    var recognizedGuests: Set<Int> { Set(guests.keys) }

    /// A correction only names that utterance. Keep its number out of the
    /// allocator without manufacturing a reference voice from the correction.
    mutating func reserveManualLabel(_ party: VoiceParty, for entry: UUID) {
        // Correcting the same row twice must not exhaust all eight numbers.
        labelOnly[entry] = nil
        guard case .guest(let index) = party, (0..<8).contains(index), guests[index] == nil else { return }
        labelOnly[entry] = index
    }

    static func unit(_ v: [Float]) -> [Float]? {
        guard v.count == dimension, v.allSatisfy(\.isFinite) else { return nil }
        let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
        guard norm.isFinite, norm > 0.0001 else { return nil }
        return v.map { $0 / norm }
    }

    static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }

    mutating func identify(_ embedding: [Float]?, owner: [[Float]], language: AppLanguage?,
                           pendingLabels: [VoiceParty] = [], home: AppLanguage = .chinese, allowNewGuest: Bool = true) -> VoiceParty {
        // Without enrollment the selected language only determines direction.
        if owner.isEmpty, language == home { return .languageSide(home) }
        guard let embedding, let vector = Self.unit(embedding) else { return .unidentified }
        let rankings = guests.map { ($0.key, Self.similarity(vector, $0.value)) }.sorted { $0.1 > $1.1 }
        let best = rankings.first?.1 ?? -1
        if let score = owner.map({ Self.similarity(vector, $0) }).max() {
            if score >= 0.64, score - best >= 0.10 { return .wearer }
            if score > 0.38, best - score < 0.12 { return .unidentified }
        }
        if let first = rankings.first, best >= 0.58, best - (rankings.dropFirst().first?.1 ?? -1) >= 0.09 {
            return .guest(first.0)
        }
        // A remote correction may still be awaiting its translation while
        // another participant speaks. Also exclude those pending numbers.
        guard allowNewGuest, best < 0.34, let free = (0..<8).first(where: {
            guests[$0] == nil && !labelOnly.values.contains($0) && !pendingLabels.contains(.guest($0))
        }) else { return .unidentified }
        guests[free] = vector
        return .guest(free)
    }
}

struct GroupUtterance: Sendable {
    let text: String
    let source: AppLanguage?
    let embedding: [Float]?
    let mixed: Bool
    // Present only for the unsplit, non-overlapping utterance delivered to the coordinator.
    var reviewSamples: [Float]? = nil
}

enum SpokenLanguage {
    static func previewHint(tag: String, logProbability: Float?) -> String? {
        guard let score = logProbability, score >= log(Float(0.90)),
              whisper(tag: tag, logProbability: score) != nil else { return nil }
        // Whisper's tags can differ from the system locale codes (e.g. zh vs zh-Hans).
        return tag
    }

    static func whisper(tag: String, logProbability: Float?) -> AppLanguage? {
        guard let score = logProbability, score.isFinite, score <= 0, score >= log(Float(0.60)) else { return nil }
        return AppLanguage(rawValue: tag)
    }

    static func identify(tag: String?, probability: Float) -> AppLanguage? {
        guard probability.isFinite, probability >= 0.60, probability <= 1 else { return nil }
        switch tag {
        case "en": return .english
        case "ja": return .japanese
        case "ko": return .korean
        case "zh": return .chinese
        default: return nil
        }
    }

    static func originalOnlyReason(source: AppLanguage?, target: AppLanguage) -> String? {
        guard let source else { return "语种未确定" }
        return source == target ? "与目标语言相同" : nil
    }
}

struct TimedSpeechClip: Sendable {
    let samples: [Float]
    let endFrame: Int64
    var dialogue: DialogueRecognition? = nil
    var liveEvidence: DialogueSpeechEvidence? = nil
    var windowLimit: Int? = nil
    var start: Double { Double(endFrame - Int64(samples.count)) / 16_000 }
    var end: Double { Double(endFrame) / 16_000 }
}

struct GroupDirection {
    let home: AppLanguage
    let target: AppLanguage
    let partnerLanguage: AppLanguage
    let nextReplyLanguage: AppLanguage
    let isOutgoingReply: Bool
    let automaticHeadphones: Bool

    init(source: AppLanguage, partner: AppLanguage, party: VoiceParty, enrolled: Bool, mixed: Bool,
         device: DialogueDevice = .headphones, automatic: Bool = false, home: AppLanguage = .chinese) {
        self.home = home
        let outgoing = party == .wearer || party.isLanguageSide || (party == .unidentified && source == home)
        let foreignGuest = automatic && !outgoing && source != home
        partnerLanguage = foreignGuest ? source : partner
        nextReplyLanguage = foreignGuest && !mixed && (!enrolled || party != .unidentified) ? source : partner
        target = outgoing ? partnerLanguage : home
        isOutgoingReply = outgoing && !mixed
        // A poor embedding in an enrolled conversation might actually be the wearer.
        automaticHeadphones = device == .headphones && !outgoing && source == partnerLanguage && !mixed
            && (party != .unidentified || !enrolled)
    }
}

/// Short acoustic windows with a leading buffer and a quiet tail, at 16 kHz.
struct UtteranceWindower {
    private let frameSize = 320
    private var remainder: [Float] = []
    private var lead: [[Float]] = []
    private var audio: [Float] = []
    private var quietFrames = 0
    private var voicedFrames = 0
    private var noise: Float = 0.001
    let enrollment: Bool
    private let fast: Bool
    private let farField: Bool
    private let simultaneous: Bool
    private let speed: InterpretationSpeed
    private let quality: ListeningQuality?
    private let noiseMode: ListeningNoise?
    private let pace: ListeningPace?
    private var windowSpeed: InterpretationSpeed
    private var gate = HeadsetGate()
    private let dialogueControl: DialogueRecognitionControl?
    private let automaticListening: Bool
    private var activeDialogue: DialogueRecognition?
    private var frameGate = DialogueFrameGate()
    private var followsHardCut = false
    private var processedFrames: Int64 = 0

    init(enrollment: Bool = false, fast: Bool = false, farField: Bool = false, simultaneous: Bool = false,
         speed: InterpretationSpeed = .balanced, dialogue: DialogueRecognitionControl? = nil,
         automaticListening: Bool = false, quality: ListeningQuality? = nil,
         noiseMode: ListeningNoise? = nil, pace: ListeningPace? = nil) {
        self.enrollment = enrollment
        self.fast = fast
        self.farField = !enrollment && farField
        self.simultaneous = !enrollment && simultaneous
        self.speed = speed
        self.quality = quality
        self.noiseMode = noiseMode
        self.pace = pace
        self.windowSpeed = quality?.recognition ?? speed
        self.dialogueControl = enrollment || simultaneous ? nil : dialogue
        self.automaticListening = automaticListening && !enrollment && dialogue == nil
    }

    var maximumSeconds: Int {
        if let activeDialogue { return activeDialogue.window.seconds }
        if simultaneous { return windowSpeed.window.limitSeconds }
        return enrollment ? 9 : fast ? 4 : 7
    }

    private var quietLimit: Int {
        if let activeDialogue { return activeDialogue.window.pause }
        guard simultaneous else { return enrollment ? 50 : fast ? 15 : 23 }
        let plan = windowSpeed.window
        return audio.count >= (plan.limitSeconds - 1) * 16_000 ? plan.breathFrames : plan.quietFrames
    }

    var partialClip: TimedSpeechClip? {
        guard !enrollment, voicedFrames >= 9, quietFrames == 0 else { return nil }
        if automaticListening { return liveClip(allowShortTail: false) }
        return TimedSpeechClip(samples: audio, endFrame: processedFrames)
    }

    private func liveClip(allowShortTail: Bool) -> TimedSpeechClip? {
        guard let evidence = frameGate.liveEvidence(speed: noiseMode?.gate ?? speed, voiced: voicedFrames,
                                                    continuation: allowShortTail && followsHardCut,
                                                    quality: quality) else { return nil }
        return TimedSpeechClip(samples: audio, endFrame: processedFrames, liveEvidence: evidence,
                               windowLimit: maximumSeconds)
    }

    mutating func append(_ samples: [Float]) -> [[Float]] {
        appendTimed(samples).map(\.samples)
    }

    mutating func appendTimed(_ samples: [Float]) -> [TimedSpeechClip] {
        remainder.append(contentsOf: samples)
        var result: [TimedSpeechClip] = []
        var offset = 0
        while offset + frameSize <= remainder.count {
            let frame = Array(remainder[offset..<offset + frameSize])
            offset += frameSize
            processedFrames += Int64(frameSize)
            let rms = sqrt(frame.reduce(0) { $0 + $1 * $1 } / Float(frameSize))
            let checkingSpeech = automaticListening || dialogueControl != nil
            let candidate = farField ? gate.accepts(frame, rms: rms, checkingSpeech: checkingSpeech)
                                     : rms > max(0.0025, noise * 2.6)
            let voiced: Bool
            if checkingSpeech {
                voiced = frameGate.observe(frame, candidate: candidate, rms: rms)
                if voiced && audio.isEmpty, let dialogueControl {
                    activeDialogue = DialogueRecognition(speed: dialogueControl.speed)
                }
            } else {
                voiced = candidate
            }
            if audio.isEmpty && !voiced {
                followsHardCut = false
                // Do not learn loud frames rejected for shape as the quiet floor.
                if !candidate && rms.isFinite { noise = 0.96 * noise + 0.04 * min(rms, 0.018) }
                lead.append(frame)
                if lead.count > 8 { lead.removeFirst() }
                continue
            }
            if audio.isEmpty {
                // Freeze segmentation until the end of this utterance. Never
                // reduce the decoder's acceptance thresholds to catch up.
                if automaticListening, simultaneous, let quality {
                    let ahead = pace?.accelerated(at: Double(processedFrames) / 16_000) == true
                    windowSpeed = ahead ? (quality == .high ? .balanced : .fast) : quality.recognition
                }
                audio = lead.flatMap { $0 }; lead.removeAll(keepingCapacity: true)
            }
            audio.append(contentsOf: frame)
            if voiced { voicedFrames += 1; quietFrames = 0 } else { quietFrames += 1 }
            // Prefer a real breath just before the cap over cutting mid-word.
            if quietFrames >= quietLimit || audio.count >= maximumSeconds * 16_000 {
                if let clip = take() { result.append(clip) }
            }
        }
        remainder.removeFirst(offset)
        return result
    }

    mutating func finish() -> [Float]? {
        finishTimed()?.samples
    }

    mutating func finishTimed() -> TimedSpeechClip? {
        processedFrames += Int64(remainder.count)
        if !audio.isEmpty { audio.append(contentsOf: remainder) }
        remainder.removeAll()
        return take()
    }

    private mutating func take() -> TimedSpeechClip? {
        let live = automaticListening ? liveClip(allowShortTail: true) : nil
        let continuous = simultaneous && quietFrames == 0 && audio.count >= maximumSeconds * 16_000 &&
            (!automaticListening || live != nil)
        defer {
            followsHardCut = continuous
            audio = []; quietFrames = 0; voicedFrames = 0
            activeDialogue = nil
            frameGate = DialogueFrameGate()
        }
        if let activeDialogue {
            guard frameGate.accepts(activeDialogue, voiced: voicedFrames) else { return nil }
            return TimedSpeechClip(samples: audio, endFrame: processedFrames, dialogue: activeDialogue)
        }
        if automaticListening { return live }
        // Preserve the last syllable when a forced cut lands just before a
        // pause. A fresh onset after any gap still needs the full noise gate.
        let minimum = followsHardCut ? 1 : (enrollment ? 135 : (farField || simultaneous ? 6 : 9))
        guard voicedFrames >= minimum else { return nil }
        return TimedSpeechClip(samples: audio, endFrame: processedFrames)
    }
}
