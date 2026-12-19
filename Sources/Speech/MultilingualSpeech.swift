import AVFAudio
import FluidAudio

/// Both modes use the model's acoustic language tag for each utterance.
/// Audio never leaves the device for identification or transcription.
actor MultilingualSpeech {
    private enum Backend { case senseVoice(SenseVoiceManager), whisper(WhisperSpeech) }
    private let backend: Backend
    init(manager: SenseVoiceManager) { backend = .senseVoice(manager) }
    init(whisper: WhisperSpeech) { backend = .whisper(whisper) }

    func recognize(_ samples: [Float], embedding: [Float]? = nil, mixed: Bool = false,
                   dialogue: DialogueSpeechEvidence? = nil) async throws -> GroupUtterance? {
        try Task.checkCancellation()
        let manager: SenseVoiceManager
        switch backend {
        case .whisper(let engine):
            guard let hypothesis = try await engine.recognize(samples, dialogue: dialogue) else { return nil }
            return GroupUtterance(text: hypothesis.text, source: hypothesis.source, embedding: embedding, mixed: mixed)
        case .senseVoice(let senseVoice): manager = senseVoice
        }
        let result = try await manager.transcribeDetailed(audio: samples)
        try Task.checkCancellation()
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, result.language != "nospeech" else { return nil }
        let scored = result.scores.language.first
        if let dialogue {
            let noSpeech = result.scores.language.first { $0.tag == "nospeech" }?.probability ?? 0
            guard dialogue.acceptsSenseVoice(event: result.event?.tag, probability: Float(result.event?.probability ?? 0),
                                             noSpeech: Float(noSpeech)) else { return nil }
        }
        if scored?.tag == "nospeech", (scored?.probability ?? 0) >= 0.60 { return nil }
        if let event = result.event, event.probability >= 0.9,
           ["BGM", "Laughter", "Applause", "Cough", "Sneeze", "Breath"].contains(event.tag) { return nil }
        let tag = result.language == scored?.tag ? scored?.tag : nil
        let probability = Float(scored?.probability ?? 0)
        let language = dialogue?.acceptsLanguage(probability) == false ? nil :
            SpokenLanguage.identify(tag: tag, probability: probability)
        return GroupUtterance(text: text, source: language, embedding: embedding, mixed: mixed)
    }

    func listen(to fifo: BufferedMicrophoneAudio, fast: Bool, simultaneous: Bool,
                speed: InterpretationSpeed = .balanced, farField: Bool = false, accentAssist: Bool = false,
                quality: ListeningQuality = .standard, noiseMode: ListeningNoise = .standard, pace: ListeningPace? = nil,
                canSplit: @escaping SpeechPreviewWorker.CanSplit = { false },
                onWindow: @escaping SpeechPreviewWorker.OnWindow = { _ in },
                receive: @escaping SpeechPreviewWorker.Receive) async throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            throw PipelineError.message("无法建立多语种识别音频格式。")
        }
        let converter = PCMConverter(to: format)
        var reader = fifo.makeReader()
        let timing: InterpretationSpeed = simultaneous ? speed : .balanced
        var windower = UtteranceWindower(fast: fast, farField: farField, simultaneous: simultaneous,
                                         speed: timing, automaticListening: true,
                                         quality: quality, noiseMode: noiseMode, pace: pace)
        let worker: SpeechPreviewWorker?
        if case .whisper(let engine) = backend {
            worker = SpeechPreviewWorker(speed: timing, pace: pace, decodeLive: { clip, hint, context, final in
                guard let evidence = clip.liveEvidence else { return nil }
                if !final, fifo.detectedNoise(.init(text: "", isFinal: false, start: clip.start, end: clip.end)) {
                    return nil
                }
                let options = WhisperSpeech.LiveOptions(evidence: evidence, continuation: simultaneous ? context : nil,
                                                       accentAssist: accentAssist,
                                                       captureLag: { max(0, fifo.capturedSeconds - clip.end) },
                                                       speed: quality.recognition, canSplit: canSplit)
                guard let result = try await engine.recognize(clip.samples, alignWords: !final,
                                                              previewLanguage: hint, live: options),
                      evidence.acceptsLiveText(result.text, language: result.source) else { return nil }
                return result
            }, captured: { fifo.capturedSeconds }, canSplit: canSplit, onWindow: onWindow, receive: { update, language in
                // A silent final must retract an earlier speculative caption.
                if simultaneous || !update.text.isEmpty { receive(update, language) }
            })
        } else { worker = nil }
        func deliver(_ clips: [TimedSpeechClip], partial: TimedSpeechClip?) async throws {
            if let worker {
                try await worker.ingest(clips, partial: partial, windowLimit: windower.maximumSeconds)
                return
            }
            for clip in clips {
                try Task.checkCancellation()
                guard let evidence = clip.liveEvidence else { continue }
                await onWindow(true)
                let candidate = try await recognize(clip.samples, dialogue: evidence)
                let result = candidate.flatMap {
                    evidence.acceptsLiveText($0.text, language: $0.source) ? $0 : nil
                }
                try Task.checkCancellation()
                if result == nil { await onWindow(false) }
                guard result != nil || simultaneous else { continue }
                let update = RecognitionUpdate(text: result?.text ?? "", isFinal: true, start: clip.start, end: clip.end,
                                               capturedSeconds: fifo.capturedSeconds)
                await receive(update, result?.source)
            }
        }
        func ingest(_ pcm: AVAudioPCMBuffer) async throws {
            guard let channel = pcm.floatChannelData?[0] else { throw PipelineError.message("无法读取识别音频。") }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength)))
            let clips = windower.appendTimed(samples)
            try await deliver(clips, partial: simultaneous ? windower.partialClip : nil)
        }
        do {
            while let pcm = try await reader.next() {
                try Task.checkCancellation()
                if let converted = try converter.convert(pcm) { try await ingest(converted) }
            }
            for pcm in try converter.finish() { try await ingest(pcm) }
            if let last = windower.finishTimed() { try await deliver([last], partial: nil) }
            try await worker?.finish()
        } catch {
            await worker?.cancel()
            throw error
        }
    }
}
