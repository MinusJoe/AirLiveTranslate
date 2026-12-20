import AVFAudio
import FluidAudio

/// One microphone FIFO, one ordered consumer. Neither audio nor speaker vectors
/// are sent to model hosting services.
actor GroupSpeechAnalyzer {
    private var asr: MultilingualSpeech?
    private var speakerModels: DiarizerModels?

    func prepare(enrollment: Bool, wide: Bool, library: ModelLibrary) async throws {
        if speakerModels == nil { speakerModels = try await library.loadSpeakers() }
        try Task.checkCancellation()
        if !enrollment, asr == nil {
            if wide {
                let engine = try await library.loadWorldSpeech()
                asr = MultilingualSpeech(whisper: engine)
            } else {
                let manager = try await library.loadMultilingual()
                asr = MultilingualSpeech(manager: manager)
            }
        }
        try Task.checkCancellation()
    }

    func consume(_ fifo: BufferedMicrophoneAudio, enrollment: Bool, recognition: DialogueRecognitionControl, farField: Bool = false,
                 automaticLanguage: Bool = false,
                 receive: @escaping @MainActor (GroupUtterance) async throws -> Void,
                 register: @escaping @MainActor ([Float]) throws -> Void) async throws {
        guard let speakerModels, let fmt = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
        else { throw PipelineError.message("声纹模型尚未就绪。") }
        let converter = PCMConverter(to: fmt)
        var reader = fifo.makeReader()
        var windows = UtteranceWindower(enrollment: enrollment, farField: farField, dialogue: recognition)
        let canSplit: @Sendable () -> Bool = { automaticLanguage && !enrollment && fifo.queuedSeconds <= 0.45 }
        var frames = 0
        func ingest(_ pcm: AVAudioPCMBuffer) async throws -> Bool {
            guard let data = pcm.floatChannelData?[0] else { throw PipelineError.message("无法读取对话音频。") }
            frames += Int(pcm.frameLength)
            for clip in windows.appendTimed(Array(UnsafeBufferPointer(start: data, count: Int(pcm.frameLength)))) {
                try Task.checkCancellation()
                if try await analyze(clip, speakerModels: speakerModels, enrollment: enrollment,
                                     canSplit: canSplit, receive: receive, register: register) {
                    return true
                }
            }
            if enrollment && frames > 18 * 16_000 {
                throw PipelineError.message("没有收到足够清晰的独立人声。请在安静处连续说约五秒再试。")
            }
            return false
        }
        while let pcm = try await reader.next() {
            try Task.checkCancellation()
            if let converted = try converter.convert(pcm), try await ingest(converted) { return }
        }
        for pcm in try converter.finish() {
            if try await ingest(pcm) { return }
        }
        if let last = windows.finishTimed() {
            _ = try await analyze(last, speakerModels: speakerModels, enrollment: enrollment,
                                  canSplit: canSplit, receive: receive, register: register)
        }
    }

    private func analyze(_ clip: TimedSpeechClip, speakerModels: DiarizerModels, enrollment: Bool,
                         canSplit: @Sendable () -> Bool,
                         receive: @MainActor (GroupUtterance) async throws -> Void,
                         register: @MainActor ([Float]) throws -> Void) async throws -> Bool {
        let audio = clip.samples
        var config = DiarizerConfig(minSpeechDuration: 0.35)
        if !enrollment, let policy = clip.dialogue {
            config.minSpeechDuration = policy.minimumSpeech
            config.minActiveFramesCount = policy.minimumActiveFrames
        }
        let diarizer = DiarizerManager(config: config)
        diarizer.initialize(models: speakerModels)
        let intervals = try diarizer.performCompleteDiarization(audio).segments
            .filter { $0.startTimeSeconds.isFinite && $0.endTimeSeconds.isFinite && $0.endTimeSeconds > $0.startTimeSeconds }
            .sorted { $0.startTimeSeconds < $1.startTimeSeconds }
        try Task.checkCancellation()
        let ids = Set(intervals.map(\.speakerId))
        if enrollment {
            guard ids.count == 1, intervals.reduce(0.0, { $0 + Double($1.durationSeconds) }) >= 2.5,
                  let best = intervals.max(by: { $0.durationSeconds < $1.durationSeconds }),
                  let embedding = VoiceGallery.unit(best.embedding) else {
                throw PipelineError.message("登记需要一人独自说话至少三秒。请避开旁人声音后重试。")
            }
            try await register(embedding)
            return true
        }
        // No speaker is not a single speaker. Do not decode a noise-only
        // window or let it create a guest, switch languages, or reach a provider.
        guard let policy = clip.dialogue, !intervals.isEmpty else { return false }
        // Preserve the whole utterance for a single speaker, including unaligned
        // leading/trailing words. Never assign overlapping words to a known voice.
        let overlap = DialogueSpeakerOverlap.detected(intervals.map {
            (speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        })
        if ids.count == 1 || overlap {
            let spans = intervals.map { (start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds)) }
            guard let evidence = policy.evidence(in: spans, sampleCount: audio.count) else { return false }
            let best = intervals.max { $0.durationSeconds < $1.durationSeconds }
            let vector = !overlap && (best?.durationSeconds ?? 0) >= 0.85 ? best?.embedding : nil
            try await transcribe(audio, evidence: evidence, embedding: vector, mixed: overlap, canSplit: canSplit, receive: receive)
        } else {
            // Partition at speaker transitions. Pad to the midpoint of gaps so no
            // audio between two diarizer boundaries is lost or transcribed twice.
            var start = 0
            var runStart = 0
            for (index, part) in intervals.enumerated() {
                if index + 1 < intervals.count && intervals[index + 1].speakerId == part.speakerId { continue }
                // A short trailing syllable must not discard the longer speaker
                // sample immediately preceding it in the same turn.
                let run = intervals[runStart...index]
                let best = run.max { $0.durationSeconds < $1.durationSeconds } ?? part
                let lastEnd = run.reduce(part.endTimeSeconds) { max($0, $1.endTimeSeconds) }
                runStart = index + 1
                let end = index + 1 == intervals.count ? audio.count :
                    min(audio.count, max(start, Int((lastEnd + intervals[index + 1].startTimeSeconds) * 8000)))
                let offset = Double(start) / 16_000
                let spans = run.map { (start: Double($0.startTimeSeconds) - offset, end: Double($0.endTimeSeconds) - offset) }
                if let evidence = policy.evidence(in: spans, sampleCount: end - start) {
                    try await transcribe(Array(audio[start..<end]), evidence: evidence,
                                         embedding: best.durationSeconds >= 0.85 ? best.embedding : nil,
                                         mixed: false, canSplit: canSplit, receive: receive)
                }
                start = end
            }
        }
        return false
    }

    private func transcribe(_ audio: [Float], evidence: DialogueSpeechEvidence, embedding: [Float]?, mixed: Bool,
                            canSplit: @Sendable () -> Bool,
                            receive: @MainActor (GroupUtterance) async throws -> Void) async throws {
        guard let asr else { throw PipelineError.message("多语种识别模型尚未就绪。") }
        guard let line = try await asr.recognize(audio, embedding: embedding, mixed: mixed, dialogue: evidence),
              evidence.acceptsText(line.text, language: line.source) else { return }
        try Task.checkCancellation()
        if !mixed, canSplit(), let change = SpeechLanguageSwitch.detect(line.text, acoustic: line.source) {
            for part in change.dialogueParts(of: line) {
                try Task.checkCancellation()
                try await receive(part)
            }
        } else {
            var captured = line
            if !mixed { captured.reviewSamples = audio }
            try await receive(captured)
        }
    }
}
