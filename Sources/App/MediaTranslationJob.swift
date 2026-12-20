import AVFoundation
import Combine
import PhotosUI
import SwiftUI

@MainActor
final class MediaTranslationJob: ObservableObject {
    enum Phase { case importing, recognizing, translating }

    @Published private(set) var asset: MediaTranslationAsset?
    @Published private(set) var player: AVPlayer?
    @Published private(set) var phase: Phase?
    @Published private(set) var progress: Double?
    @Published private(set) var status = ""
    @Published private(set) var warning = ""
    @Published private(set) var missingPair: LiveLanguagePair?
    @Published private(set) var timeline = MediaSubtitleTimeline()
    @Published private(set) var saved = false
    @Published private(set) var finishedReading = false
    @Published private(set) var originalLanguage: AppLanguage?
    @Published private(set) var translationLanguage: AppLanguage?
    @Published var mode: MediaSubtitleMode = .bilingual
    private var generation = UUID()
    private var work: Task<Void, Never>?
    private var reader: MediaTranslationReader?
    private weak var translationWorkspace: TranslationWorkspace?
    private(set) var translatedWith: TranslationProfile?
    private var requestedProfile: TranslationProfile?

    func canResumeTranslation(in workspace: TranslationWorkspace) -> Bool {
        translationLanguage == workspace.target && translatedWith == workspace.profile(for: .media) &&
            timeline.translatedCount < timeline.cues.count
    }

    var busy: Bool { phase != nil }
    func canReuseTranscript(source: AppLanguage?) -> Bool {
        finishedReading && !timeline.cues.isEmpty && source == originalLanguage
    }

    func showError(_ error: Error) {
        if (error as NSError).code != NSUserCancelledError { warning = error.localizedDescription }
    }

    func selectFile(_ url: URL) {
        importFile { try MediaTranslationFile(file: url) }
    }

    func selectMovie(_ item: PhotosPickerItem) {
        importFile {
            guard let movie = try await item.loadTransferable(type: MediaTranslationMovie.self) else {
                throw PipelineError.message("相册视频未导入，请等待原片下载完成后重试。")
            }
            return movie.file
        }
    }

    private func importFile(_ open: @escaping @MainActor () async throws -> MediaTranslationFile) {
        stop()
        releasePlayer()
        warning = ""
        status = "正在读取文件…"
        phase = .importing
        let id = generation
        work = Task { [weak self] in
            guard let self else { return }
            defer { self.done(id) }
            do {
                let file = try await open()
                try self.check(id)
                let candidate = try await MediaTranslationAsset.inspect(file)
                try self.check(id)
                // Only a successful replacement discards a previous transcript.
                self.asset = candidate
                self.timeline = MediaSubtitleTimeline()
                self.originalLanguage = nil
                self.translationLanguage = nil
                self.finishedReading = false
                self.missingPair = nil
                self.saved = false
                self.mode = .bilingual
                self.status = ""
            } catch {
                guard self.generation == id else { return }
                self.status = ""
                if !(error is CancellationError) { self.showError(error) }
            }
        }
    }

    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        guard generation == id else { throw CancellationError() }
    }

    private func done(_ id: UUID) {
        guard generation == id else { return }
        translationWorkspace?.resetContext()
        translationWorkspace = nil
        if let reader { Task { await reader.cancel() } }
        reader = nil
        work = nil
        phase = nil
        progress = nil
    }

    func stop(reason: String? = nil) {
        let interrupted = busy
        generation = UUID()
        work?.cancel()
        work = nil
        translationWorkspace?.resetContext()
        translationWorkspace = nil
        if let reader { Task { await reader.cancel() } }
        reader = nil
        phase = nil
        progress = nil
        if interrupted {
            status = reason ?? (timeline.cues.isEmpty ? "已取消" : "已停止，保留已处理的字幕")
        }
    }

    func yieldToListener() {
        releasePlayer()
        if phase == .recognizing { stop(reason: "听译已启动，文件识别已停止。已完成的字幕仍可导出。") }
    }

    func releasePlayer() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    func preview(listener: TranslationViewModel, at ms: Int64? = nil) {
        guard listener.canConfigure, let asset else { return }
        if player == nil { player = AVPlayer(url: asset.file.url) }
        guard let player else { return }
        if let ms {
            player.seek(to: CMTime(value: ms, timescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero)
        } else if player.currentTime().seconds >= asset.duration - 0.1 {
            player.seek(to: .zero)
        }
        player.play()
    }

    func run(workspace: TranslationWorkspace) {
        guard let asset, !busy else { return }
        let from = workspace.source, to = workspace.target
        let reuse = canReuseTranscript(source: from)
        guard reuse || workspace.listener.canConfigure else {
            warning = "请先暂停听译或结束面对面对话，再使用本机识别模型。"
            return
        }
        releasePlayer()
        generation = UUID()
        let id = generation
        warning = ""
        missingPair = nil
        phase = reuse ? .translating : .recognizing
        status = reuse ? "正在翻译字幕…" : "正在检查 Whisper Base…"
        workspace.resetContext()
        requestedProfile = workspace.profile(for: .media)
        translationWorkspace = workspace
        work = Task { [weak self] in
            guard let self else { return }
            defer { self.done(id) }
            do {
                try self.check(id)
                if reuse {
                    let missingOnly = self.canResumeTranslation(in: workspace)
                    let count = self.timeline.cues.count
                    // Only filling a missing cue is non-destructive. Keep an
                    // existing translation, its language and save flag intact
                    // until the complete replacement has been approved and read.
                    if missingOnly {
                        let skipped = try await MediaSubtitleRepair.fill(self.timeline.cues, translate: { index in
                            try self.check(id)
                            return try await self.translate(index, workspace: workspace, target: to, id: id)
                        }, commit: { index, text in
                            self.timeline.setTranslation(text, at: index)
                            self.saved = false
                            self.progress = Double(self.timeline.translatedCount) / Double(count)
                        })
                        try self.check(id)
                        if let pack = skipped.pack { self.translationFailed(pack) }
                        else if skipped.unidentified { self.warning = "部分片段语种未确定，可指定原文语言后重新识别。" }
                    } else {
                        var staged: [String] = []
                        for index in 0..<count {
                            try self.check(id)
                            let text = try await self.translate(index, workspace: workspace, target: to, id: id)
                            try self.check(id)
                            staged.append(text)
                            self.progress = Double(staged.count) / Double(count)
                        }
                        try self.check(id)
                        guard let replacement = self.timeline.replacingTranslations(with: staged) else {
                            throw PipelineError.message("新字幕不完整，已保留原有译文。")
                        }
                        self.timeline = replacement
                        self.translationLanguage = to
                        self.translatedWith = self.requestedProfile
                        self.saved = false
                    }
                } else {
                    try await self.recognize(asset, workspace: workspace, from: from, to: to, id: id)
                }
                try self.check(id)
                let total = self.timeline.cues.count
                self.status = total == 0 ? "没有识别到可用的讲话" : "已翻译 \(self.timeline.translatedCount) / \(total) 段"
                if total > 0 && self.timeline.translatedCount == total && workspace.saveHistory {
                    self.save(workspace: workspace, completed: true)
                }
            } catch {
                guard self.generation == id else { return }
                self.status = error is CancellationError ? "已取消" : (self.timeline.cues.isEmpty ? "未完成" : "已保留当前字幕")
                if !(error is CancellationError) { self.translationFailed(error) }
            }
        }
    }

    private func recognize(_ asset: MediaTranslationAsset, workspace: TranslationWorkspace,
                           from: AppLanguage?, to: AppLanguage, id: UUID) async throws {
        let library = workspace.listener.modelLibrary
        await library.refresh([.worldSpeech])
        try check(id)
        let state = library.states[.worldSpeech]
        guard state == .installed || state == .cached else {
            throw PipelineError.message("请先在本页准备 Whisper Base，再开始识别。")
        }
        status = "正在加载 Whisper Base…"
        let recognizer = try await library.loadWorldSpeech()
        try check(id)
        let decoder = MediaTranslationReader(file: asset.file)
        reader = decoder
        try await decoder.prepare()
        try check(id)
        timeline = MediaSubtitleTimeline()
        originalLanguage = from
        translationLanguage = to
        translatedWith = requestedProfile
        saved = false
        finishedReading = false
        status = "正在识别并翻译…"
        progress = 0
        // The fixed-language path uses Whisper's language token, not a system locale.
        let language = from.map { ["zh-Hans": "zh", "fil": "tl", "jv": "jw"][$0.rawValue] ?? $0.rawValue }
        var translationAvailable = true
        var unavailableLanguages: Set<AppLanguage> = []
        while true {
            let batch = try await decoder.next()
            try check(id)
            for clip in batch.clips {
                guard workspace.listener.canConfigure else { throw CancellationError() }
                let result = try await recognizer.recognize(clip.samples, alignWords: language != nil, previewLanguage: language)
                try check(id)
                guard let result else { continue }
                let detected = from ?? result.source ?? workspace.detectLanguage(result.text)
                let original = TranslationPreferences.load().corrected(result.text, source: detected)
                guard timeline.append(text: original, source: detected, start: clip.start,
                                      end: min(asset.duration, clip.end)) else { continue }
                if let detected, unavailableLanguages.contains(detected) { continue }
                if translationAvailable {
                    do {
                        let index = timeline.cues.count - 1
                        let value = try await translate(index, workspace: workspace, target: to, id: id)
                        try check(id)
                        timeline.setTranslation(value, at: index)
                    }
                    catch is CancellationError { throw CancellationError() }
                    catch {
                        try check(id)
                        // Preserve remaining local transcriptions without repeatedly
                        // sending requests after a network or authorization failure.
                        translationFailed(error)
                        if let pack = error as? MissingTranslationPack {
                            unavailableLanguages.insert(pack.pair.source)
                        } else if detected != nil {
                            translationAvailable = false
                        }
                        status = translationAvailable ? "继续处理其他语种，完成后可补译" : "继续识别原文，完成后可补译"
                    }
                }
            }
            progress = min(1, max(0, batch.through / asset.duration))
            if batch.complete { break }
        }
        finishedReading = true
    }

    private func translate(_ index: Int, workspace: TranslationWorkspace, target: AppLanguage, id: UUID) async throws -> String {
        let cue = timeline.cues[index]
        guard workspace.source == originalLanguage, workspace.target == target,
              requestedProfile == workspace.profile(for: .media) else { throw CancellationError() }
        let result: String
        if cue.source == target { result = cue.original }
        else { result = try await workspace.translate(cue.original, detected: cue.source, tool: .media) }
        try check(id)
        guard workspace.source == originalLanguage, workspace.target == target else { throw CancellationError() }
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PipelineError.message("没有收到译文，请检查翻译服务。")
        }
        return result
    }

    private func translationFailed(_ error: Error) {
        if let pack = error as? MissingTranslationPack, pack.supported { missingPair = pack.pair }
        warning = error.localizedDescription
    }

    func save(workspace: TranslationWorkspace, completed: Bool = false) {
        guard (!busy || completed), !saved, workspace.saveHistory, let asset, !timeline.cues.isEmpty, translationLanguage == workspace.target,
              originalLanguage == workspace.source else { return }
        let sources = Set(timeline.cues.compactMap(\.source))
        let original = timeline.history(.original)
        let translated = timeline.history(.translated)
        saved = workspace.record(original, translated: translated, kind: asset.isVideo ? .video : .audio,
                                 detected: sources.count == 1 ? sources.first : nil)
        if !saved { warning = workspace.notice }
        else if original.count > 40_000 || translated.count > 40_000 {
            warning = "历史记录只保留前 4 万字，完整字幕可另行导出。"
        }
    }
}

/// Only a same-language, same-profile repair may commit cue by cue. Skip a
/// known missing language pair for this pass, never an authorization failure,
/// provider failure or cancellation. A later pass checks installed packs anew.
@MainActor
enum MediaSubtitleRepair {
    struct Skipped {
        var pack: MissingTranslationPack?
        var unidentified = false
    }

    static func fill(_ cues: [MediaCue], translate: @MainActor (Int) async throws -> String,
                     commit: @MainActor (Int, String) -> Void) async throws -> Skipped {
        var unavailable = Set<AppLanguage>()
        var skipped = Skipped()
        for (index, cue) in cues.enumerated() where cue.translated.isEmpty {
            try Task.checkCancellation()
            guard let source = cue.source else {
                // Auto-detection has already tried the recognizer and the text.
                if cue.original.contains(where: \.isLetter) { skipped.unidentified = true }
                else { commit(index, cue.original) }
                continue
            }
            guard !unavailable.contains(source) else { continue }
            do {
                let text = try await translate(index)
                try Task.checkCancellation()
                commit(index, text)
            } catch let pack as MissingTranslationPack {
                try Task.checkCancellation()
                unavailable.insert(source)
                // Prefer an actionable download over an unsupported pair.
                if skipped.pack?.supported != true { skipped.pack = pack }
            }
        }
        try Task.checkCancellation()
        return skipped
    }
}
