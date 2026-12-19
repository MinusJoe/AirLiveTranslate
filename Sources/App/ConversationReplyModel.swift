import AVFAudio
import SwiftUI
import Translation

@MainActor
final class ConversationReplyModel: ObservableObject {
    enum Phase { case idle, translating, playing }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var original = ""
    @Published private(set) var translated = ""
    @Published private(set) var message = ""
    private(set) var language: AppLanguage = .english
    private let audio = AudioController()
    private var work: Task<Void, Never>?
    private var generation = UUID()
    private var translator: TextTranslationRoute?
    private var speakingRate: Float = 0.5
    private var onStopped: (@MainActor () -> Void)?
    private var onPlayed: (@MainActor () -> Void)?
    func speakCorrection(_ text: String, from: AppLanguage, language: AppLanguage, rate: Float, profile: TranslationProfile? = nil,
                         onStopped: @escaping @MainActor () -> Void, onPlayed: @escaping @MainActor () -> Void) {
        guard phase == .idle, language != from else { onStopped(); return }
        cancel()
        let token = generation
        self.language = language
        self.speakingRate = rate
        self.onStopped = onStopped
        self.onPlayed = onPlayed
        original = text
        translated = ""
        phase = .translating
        message = "正在翻译更正内容…"
        work = Task {
            do { try await translateAndPlayCorrection(text, from: from, token: token, profile: profile) }
            catch { stop(with: error.localizedDescription, token: token) }
        }
    }

    private func translateAndPlayCorrection(_ text: String, from: AppLanguage, token: UUID, profile: TranslationProfile?) async throws {
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        original = text
        phase = .translating
        message = "正在翻译更正内容…"
        let session = try TextTranslationRoute(from: from, to: language, connection: profile?.connection, use: .dialogue,
                                               instructions: profile?.instructions ?? "",
                                               automaticFallback: profile?.automaticFallback ?? false)
        translator = session
        let response = try await session.translate(text)
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        let result = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw PipelineError.message("没有返回译文，请再试一次。") }
        translated = result
        let introduction: String
        switch language {
        case .japanese: introduction = "すみません、訂正します。"
        case .korean: introduction = "죄송합니다. 정정하겠습니다. "
        case .english: introduction = "Sorry, let me correct that. "
        case .chinese: introduction = "更正一下。"
        default: introduction = ""
        }
        try await playOutLoud(result, introduction: introduction, token: token)
    }

    func speakPrompt(original: String, translated: String, language: AppLanguage,
                     rate: Float, onStopped: @escaping @MainActor () -> Void = {},
                     onFirstAudio: (@MainActor () -> Void)? = nil,
                     onPlayed: @escaping @MainActor () -> Void) {
        guard phase == .idle, !translated.isEmpty else { onStopped(); return }
        cancel()
        let token = generation
        self.original = original
        self.translated = translated
        self.language = language
        speakingRate = rate
        self.onStopped = onStopped
        self.onPlayed = onPlayed
        phase = .playing
        work = Task {
            do { try await playOutLoud(translated, token: token, onFirstAudio: onFirstAudio) }
            catch { stop(with: error.localizedDescription, token: token) }
        }
    }

    private func playOutLoud(_ text: String, introduction: String = "", token: UUID,
                             onFirstAudio: (@MainActor () -> Void)? = nil) async throws {
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        guard text.count <= ReplayPolicy.maximumCaptionCharacters else {
            throw PipelineError.message("译文超过单次播报上限，请缩短这句话后重试。")
        }
        phase = .playing
        message = "正在用手机扬声器播放…"
        try await audio.configurePartnerSpeaker { [weak self] reason in self?.stop(with: reason, token: token) }
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        let complete = introduction + text
        let parts = complete.count <= ReplayPolicy.maximumCaptionCharacters ? [complete] : [introduction, text]
        for part in parts {
            try Task.checkCancellation()
            guard generation == token else { throw CancellationError() }
            try await audio.speak(part, language: language, rate: speakingRate, onFirstBufferScheduled: onFirstAudio)
        }
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        try audio.releasePartnerSpeaker()
        let completed = onPlayed
        work = nil
        cancel()
        completed?()
    }

    func cancel() {
        generation = UUID()
        onStopped = nil
        onPlayed = nil
        work?.cancel()
        work = nil
        translator?.cancel()
        translator = nil
        audio.stop()
        phase = .idle
        message = ""
    }

    private func stop(with reason: String, token: UUID) {
        guard token == generation else { return }
        let stopped = onStopped
        cancel()
        message = reason
        stopped?()
    }
}
