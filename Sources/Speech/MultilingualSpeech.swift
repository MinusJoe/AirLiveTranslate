import AVFAudio
import FluidAudio

/// Both modes use the model's acoustic language tag for each utterance.
/// Audio never leaves the device for identification or transcription.
actor MultilingualSpeech {
    private enum Backend { case senseVoice(SenseVoiceManager), whisper(WhisperSpeech) }
    private let backend: Backend
    init(manager: SenseVoiceManager) { backend = .senseVoice(manager) }
    init(whisper: WhisperSpeech) { backend = .whisper(whisper) }

    func recognize(_ samples: [Float], embedding: [Float]? = nil, mixed: Bool = false) async throws -> GroupUtterance? {
        try Task.checkCancellation()
        let manager: SenseVoiceManager
        switch backend {
        case .whisper(let engine):
            guard let hypothesis = try await engine.recognize(samples) else { return nil }
            return GroupUtterance(text: hypothesis.text, source: hypothesis.source, embedding: embedding, mixed: mixed)
        case .senseVoice(let senseVoice): manager = senseVoice
        }
        let result = try await manager.transcribeDetailed(audio: samples)
        try Task.checkCancellation()
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, result.language != "nospeech" else { return nil }
        let scored = result.scores.language.first
        if scored?.tag == "nospeech", (scored?.probability ?? 0) >= 0.60 { return nil }
        if let event = result.event, event.probability >= 0.9,
           ["BGM", "Laughter", "Applause", "Cough", "Sneeze", "Breath"].contains(event.tag) { return nil }
        let tag = result.language == scored?.tag ? scored?.tag : nil
        let language = SpokenLanguage.identify(tag: tag, probability: Float(scored?.probability ?? 0))
        return GroupUtterance(text: text, source: language, embedding: embedding, mixed: mixed)
    }

    func listen(to fifo: BufferedMicrophoneAudio, fast: Bool, simultaneous: Bool,
                receive: @escaping @MainActor (RecognitionUpdate, AppLanguage?) -> Void) async throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            throw PipelineError.message("无法建立多语种识别音频格式。")
        }
        let converter = PCMConverter(to: format)
        var reader = fifo.makeReader()
        var windower = UtteranceWindower(fast: fast)
        var cadence = SpeechPreviewCadence()
        func deliver(_ clip: TimedSpeechClip, final: Bool = true) async throws {
            let result: WhisperTranscript?
            switch backend {
            case .whisper(let engine): result = try await engine.recognize(clip.samples, alignWords: !final)
            case .senseVoice:
                result = try await recognize(clip.samples).map { WhisperTranscript(text: $0.text, source: $0.source, boundaries: []) }
            }
            try Task.checkCancellation()
            guard result != nil || (simultaneous && final) else { return }
            let times = (result?.boundaries ?? []).map { TextAudioBoundary(characterOffset: $0.characterOffset, audioEnd: clip.start + $0.audioEnd) }
            let update = RecognitionUpdate(text: result?.text ?? "", isFinal: final, start: clip.start, end: clip.end,
                                           boundaries: times, capturedSeconds: fifo.capturedSeconds)
            await receive(update, result?.source)
        }
        func ingest(_ pcm: AVAudioPCMBuffer) async throws {
            guard let channel = pcm.floatChannelData?[0] else { throw PipelineError.message("无法读取识别音频。") }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength)))
            for clip in windower.appendTimed(samples) { try await deliver(clip) }
            if simultaneous, let preview = windower.partialClip,
               cadence.shouldDecode(preview, capturedThrough: fifo.capturedSeconds, windowLimit: windower.maximumSeconds) {
                let began = ProcessInfo.processInfo.systemUptime
                do { try await deliver(preview, final: false) }
                catch { try Task.checkCancellation() } // A failed optional alignment still gets a normal final pass.
                cadence.observeCost(ProcessInfo.processInfo.systemUptime - began)
            }
        }
        while let pcm = try await reader.next() {
            try Task.checkCancellation()
            if let converted = try converter.convert(pcm) { try await ingest(converted) }
        }
        for pcm in try converter.finish() { try await ingest(pcm) }
        if let last = windower.finishTimed() { try await deliver(last) }
    }
}
