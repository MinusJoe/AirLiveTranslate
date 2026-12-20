import Foundation
import WhisperKit

/// Keep the original Base cache intact. Other sizes have separate tokenizer
/// roots so that a fallback tokenizer from a different vocabulary cannot win.
actor WhisperSpeech {
    enum PreparationPhase: Sendable {
        case weights, loading
        var label: String {
            switch self {
            case .weights: return "下载语音模型"
            case .loading: return "准备分词器与本机模型"
            }
        }
    }

    private let engine: WhisperKit
    private var inFlight: Task<TimedHypothesis?, Error>?
    private var generation = UUID()
    private init(engine: WhisperKit) { self.engine = engine }

    private static func root(for preset: WhisperPreset) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AirLive/Whisper", isDirectory: true)
        return preset == .base ? base : base.appendingPathComponent(preset.rawValue, isDirectory: true)
    }

    private static func cachedFolder(_ preset: WhisperPreset) -> URL? {
        let root = root(for: preset)
        let locationFile = root.appendingPathComponent(preset.rawValue + "-location.txt")
        guard let relative = try? String(contentsOf: locationFile, encoding: .utf8),
              !relative.isEmpty, !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { return nil }
        let folder = root.appendingPathComponent(relative)
        let components = ["MelSpectrogram", "AudioEncoder", "TextDecoder"]
        guard components.allSatisfy({ FileManager.default.fileExists(atPath: folder.appendingPathComponent($0 + ".mlmodelc/coremldata.bin").path) }) else { return nil }
        return folder
    }

    static func hasLocalAssets(_ preset: WhisperPreset = .base) -> Bool {
        guard let folder = cachedFolder(preset) else { return false }
        let root = root(for: preset)
        let tokenizer = "models/openai/whisper-\(preset.tokenizer)/tokenizer.json"
        return [root.appendingPathComponent(tokenizer), folder.appendingPathComponent("tokenizer.json"),
                folder.appendingPathComponent(tokenizer), root.appendingPathComponent("tokenizer.json")].contains {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    static func load(preset: WhisperPreset = .base, recheckWeights: Bool,
                     progress: @escaping @Sendable (PreparationPhase, Double?) -> Void) async throws -> WhisperSpeech {
        let root = root(for: preset)
        let locationFile = root.appendingPathComponent(preset.rawValue + "-location.txt")
        let folder: URL
        if !recheckWeights, let cached = cachedFolder(preset) { folder = cached }
        else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            progress(.weights, nil)
            folder = try await WhisperKit.download(variant: preset.identifier, downloadBase: root) { update in
                progress(.weights, update.totalUnitCount > 0 ? update.fractionCompleted : nil)
            }
            let prefix = root.standardizedFileURL.pathComponents
            let path = folder.standardizedFileURL.pathComponents
            guard path.starts(with: prefix), path.count > prefix.count else { throw PipelineError.message("模型缓存目录无效。") }
            try path.dropFirst(prefix.count).joined(separator: "/").write(to: locationFile, atomically: true, encoding: .utf8)
        }
        try Task.checkCancellation()
        progress(.loading, nil)
        let config = WhisperKitConfig(downloadBase: root, modelFolder: folder.path, tokenizerFolder: root,
                                      verbose: false, prewarm: false, load: true, download: false)
        let engine = try await WhisperKit(config)
        return WhisperSpeech(engine: engine)
    }

    struct LiveOptions: Sendable {
        let evidence: DialogueSpeechEvidence
        let continuation: WhisperContinuity?
        let accentAssist: Bool
        let captureLag: @Sendable () -> Double
        var speed: InterpretationSpeed = .balanced
        var canSplit: SpeechPreviewWorker.CanSplit = { false }
    }

    private struct DecodePass {
        let hypothesis: TimedHypothesis
        let average: Float
        let weakest: Float
        let words: [TimedWord]
        let usedFallback: Bool
    }

    private func decode(_ audio: [Float], tag: String, source: AppLanguage?, hint: String?,
                        timed: Bool, live: Bool, fallbacks: Int, temperature: Float = 0,
                        evidence: DialogueSpeechEvidence?) async throws -> DecodePass? {
        try Task.checkCancellation()
        let options = DecodingOptions(language: tag, temperature: temperature, temperatureFallbackCount: fallbacks,
                                      detectLanguage: false, skipSpecialTokens: true, wordTimestamps: timed,
                                      windowClipTime: WhisperLivePolicy.windowClipTime(sampleCount: audio.count, live: live),
                                      concurrentWorkerCount: 1)
        let results: [TranscriptionResult] = try await engine.transcribe(audioArray: audio, decodeOptions: options)
        try Task.checkCancellation()
        let segments = results.flatMap(\.segments)
            .filter { segment in
                if let evidence {
                    return evidence.acceptsWhisper(average: segment.avgLogprob, noSpeech: segment.noSpeechProb,
                                                  compression: segment.compressionRatio)
                }
                return !(segment.noSpeechProb >= 0.6 && segment.avgLogprob < -1)
            }
        let text = segments.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let words = timed ? segments.flatMap { $0.words ?? [] }.map {
            TimedWord(text: $0.word, end: Double($0.end), start: Double($0.start))
        } : []
        // Whisper may already have returned separately timed phrases, even
        // when the model does not expose per-word alignment.
        let ranges = !timed && live && segments.count > 1 ? segments.map {
            TimedWord(text: $0.text, end: Double($0.end), start: Double($0.start))
        } : words
        let boundaries = alignedWordEnds(text: text, words: ranges, duration: Double(audio.count) / 16_000)
        let average = segments.reduce(Float(0)) { $0 + $1.avgLogprob } / Float(segments.count)
        let value = TimedHypothesis(text: text, source: source, boundaries: boundaries,
                                    nextLanguageHint: average >= -0.8 ? hint : nil)
        return DecodePass(hypothesis: value, average: average, weakest: segments.map(\.avgLogprob).min() ?? average, words: words,
                          usedFallback: segments.contains { $0.temperature > 0 })
    }

    func recognize(_ samples: [Float], alignWords: Bool = false, previewLanguage: String? = nil,
                   live: LiveOptions? = nil, dialogue: DialogueSpeechEvidence? = nil,
                   reviewLanguage: AppLanguage? = nil) async throws -> TimedHypothesis? {
        // Route changes can cancel an in-flight clip and immediately start the next FIFO.
        // WhisperKit uses shared decoder buffers, so wait for the old call to actually exit.
        let previous = inFlight
        let token = UUID()
        generation = token
        let task = Task<TimedHypothesis?, Error> {
            _ = try? await previous?.value
            try Task.checkCancellation()
            let started = ProcessInfo.processInfo.systemUptime
            let evidence = live?.evidence ?? dialogue
            let tag: String
            let source: AppLanguage?
            var nextHint: String?
            if let reviewLanguage {
                source = reviewLanguage
                tag = ["zh-Hans": "zh", "fil": "tl", "jv": "jw"][reviewLanguage.rawValue] ?? reviewLanguage.rawValue
            } else if alignWords, let previewLanguage, let known = AppLanguage(rawValue: previewLanguage) {
                tag = previewLanguage
                source = known
            } else {
                // Every final and the first preview of each window get fresh language evidence.
                let detected = try await engine.detectLangauge(audioArray: samples)
                tag = detected.language
                let score = detected.langProbs[tag]
                if let evidence, let score, !evidence.acceptsLanguage(exp(score)) {
                    source = nil
                } else {
                    source = SpokenLanguage.whisper(tag: tag, logProbability: score)
                }
                if source == nil, live != nil || dialogue?.allowsUncertainOriginal == false { return nil }
                if alignWords { nextHint = SpokenLanguage.previewHint(tag: tag, logProbability: score) }
            }
            try Task.checkCancellation()
            let canTime = engine.textDecoder.supportsWordTimestamps
            // Detect the language on current speech alone. Do not let a
            // preceding English clip bias a new speaker's Japanese utterance.
            var attemptedContext = false
            if let live, let context = live.continuation, source == context.language,
               canTime, (samples.count >= 8_000 || !alignWords), live.captureLag() < 0.30 {
                attemptedContext = true
                let candidate = try? await decode(context.samples + samples, tag: tag, source: source, hint: nextHint,
                                                  timed: true, live: true, fallbacks: 0, evidence: evidence)
                try Task.checkCancellation()
                if let candidate, candidate.average >= -0.85,
                   var clean = context.removeBorrowedPrefix(from: candidate.hypothesis, words: candidate.words) {
                    if !alignWords, live.captureLag() <= 0.45 {
                        clean.languageSwitch = SpeechLanguageSwitch.detect(clean.text, acoustic: source)
                    }
                    return clean
                }
                // A speculative pass must yield to the final. Do not ask a
                // busy device to decode twice just to show an optional draft.
                if alignWords && live.captureLag() > 0.35 { return nil }
            }
            let retryEnabled = !alignWords && live?.accentAssist == true && !attemptedContext
            // Keep WhisperKit's usual first-token recovery even with accent
            // assistance. When it already retried, never add a third pass.
            let fallbacks = reviewLanguage != nil ? 2 : (alignWords && live != nil ? 0 : 1)
            // A stop immediately after a forced cut can leave less audio than
            // WhisperKit's end padding. Never pad the published capture clock.
            let ending = live != nil && !alignWords && samples.count < 1_600
                ? samples + [Float](repeating: 0, count: 1_600 - samples.count) : samples
            guard let first = try await decode(ending, tag: tag, source: source, hint: nextHint,
                                               timed: alignWords && canTime, live: live != nil, fallbacks: fallbacks,
                                               evidence: evidence)
            else { return nil }
            if !alignWords, let live, live.captureLag() <= 0.45,
               let change = SpeechLanguageSwitch.detect(first.hypothesis.text, acoustic: source) {
                guard await live.canSplit() else { return first.hypothesis }
                try Task.checkCancellation()
                var result = first.hypothesis
                // Additional alignment is exceptional and shares the optional
                // second-pass budget with accent refinement. Only identical
                // text may donate timestamps to the authoritative reading.
                let duration = Double(samples.count) / 16_000
                if canTime, change.cutTime(boundaries: result.boundaries, duration: duration) == nil,
                   SpeechLanguageSwitch.mayAlign(duration: duration,
                       elapsed: ProcessInfo.processInfo.systemUptime - started, lag: live.captureLag(),
                       alreadyRetried: attemptedContext || first.usedFallback) {
                    let timed = try? await decode(samples, tag: tag, source: source, hint: nil,
                                                  timed: true, live: true, fallbacks: 0, evidence: evidence)
                    try Task.checkCancellation()
                    if let timed, timed.hypothesis.text == result.text { result = timed.hypothesis }
                }
                result.languageSwitch = change
                return result
            }
            // A bounded second reading of uncertain live speech is optional.
            // Failed refinement keeps the original; session cancellation
            // always aborts both passes.
            if retryEnabled, !first.usedFallback, let live,
               WhisperLivePolicy.mayRefine(text: first.hypothesis.text, average: first.average, language: source,
                                            duration: Double(samples.count) / 16_000,
                                            elapsed: ProcessInfo.processInfo.systemUptime - started,
                                            captureLag: live.captureLag(), speed: live.speed, weakest: first.weakest) {
                let retry = try? await decode(samples, tag: tag, source: source, hint: nil,
                                              timed: false, live: true, fallbacks: 0, temperature: 0.20, evidence: evidence)
                try Task.checkCancellation()
                var reviewed = first.hypothesis
                if let retry, retry.weakest >= first.weakest,
                   WhisperLivePolicy.preferRetry(original: first.hypothesis.text, average: first.average,
                                                            retry: retry.hypothesis.text, retryAverage: retry.average) {
                    reviewed = retry.hypothesis
                }
                reviewed.reviewed = true
                return reviewed
            }
            return first.hypothesis
        }
        inFlight = task
        defer { if generation == token { inFlight = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
