import Foundation
import WhisperKit

/// Multilingual Base weights and tokenizer stay in the application's model cache.
actor WhisperSpeech {
    enum PreparationPhase: Sendable {
        case weights, loading
        var label: String {
            switch self {
            case .weights: return "下载 Whisper Base"
            case .loading: return "准备分词器与本机模型"
            }
        }
    }

    private let engine: WhisperKit
    private var inFlight: Task<TimedHypothesis?, Error>?
    private var generation = UUID()
    private init(engine: WhisperKit) { self.engine = engine }

    private static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AirLive/Whisper", isDirectory: true)
    }
    private static var locationFile: URL { root.appendingPathComponent("base-location.txt") }

    private static func cachedFolder() -> URL? {
        guard let relative = try? String(contentsOf: locationFile, encoding: .utf8),
              !relative.isEmpty, !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { return nil }
        let folder = root.appendingPathComponent(relative)
        let components = ["MelSpectrogram", "AudioEncoder", "TextDecoder"]
        guard components.allSatisfy({ FileManager.default.fileExists(atPath: folder.appendingPathComponent($0 + ".mlmodelc/coremldata.bin").path) }) else { return nil }
        return folder
    }

    static func hasLocalAssets() -> Bool {
        guard let folder = cachedFolder() else { return false }
        let tokenizer = "models/openai/whisper-base/tokenizer.json"
        return [root.appendingPathComponent(tokenizer), folder.appendingPathComponent("tokenizer.json"),
                folder.appendingPathComponent(tokenizer), root.appendingPathComponent("tokenizer.json")].contains {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    static func load(recheckWeights: Bool, progress: @escaping @Sendable (PreparationPhase, Double?) -> Void) async throws -> WhisperSpeech {
        let folder: URL
        if !recheckWeights, let cached = cachedFolder() { folder = cached }
        else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            progress(.weights, nil)
            folder = try await WhisperKit.download(variant: "openai_whisper-base", downloadBase: root) { update in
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

    func recognize(_ samples: [Float], alignWords: Bool = false, previewLanguage: String? = nil) async throws -> TimedHypothesis? {
        // Route changes can cancel an in-flight clip and immediately start the next FIFO.
        // WhisperKit uses shared decoder buffers, so wait for the old call to actually exit.
        let previous = inFlight
        let token = UUID()
        generation = token
        let task = Task<TimedHypothesis?, Error> {
            _ = try? await previous?.value
            try Task.checkCancellation()
            let tag: String
            let source: AppLanguage?
            var nextHint: String?
            if alignWords, let previewLanguage, let known = AppLanguage(rawValue: previewLanguage) {
                tag = previewLanguage
                source = known
            } else {
                // Every final and the first preview of each window get fresh language evidence.
                let detected = try await engine.detectLangauge(audioArray: samples)
                tag = detected.language
                let score = detected.langProbs[tag]
                source = SpokenLanguage.whisper(tag: tag, logProbability: score)
                if alignWords { nextHint = SpokenLanguage.previewHint(tag: tag, logProbability: score) }
            }
            try Task.checkCancellation()
            let timed = alignWords && engine.textDecoder.supportsWordTimestamps
            let options = DecodingOptions(language: tag, temperatureFallbackCount: alignWords ? 0 : 1,
                                          detectLanguage: false, skipSpecialTokens: true, wordTimestamps: timed,
                                          concurrentWorkerCount: 1)
            let results: [TranscriptionResult] = try await engine.transcribe(audioArray: samples, decodeOptions: options)
            try Task.checkCancellation()
            let segments = results.flatMap(\.segments)
                .filter { !($0.noSpeechProb >= 0.6 && $0.avgLogprob < -1) }
            let text = segments.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let words = timed ? segments.flatMap { $0.words ?? [] }.map { TimedWord(text: $0.word, end: Double($0.end)) } : []
            let boundaries = alignedWordEnds(text: text, words: words, duration: Double(samples.count) / 16_000)
            return TimedHypothesis(text: text, source: source, boundaries: boundaries, nextLanguageHint: nextHint)
        }
        inFlight = task
        defer { if generation == token { inFlight = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
