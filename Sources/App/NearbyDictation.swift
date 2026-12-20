import Foundation
import Combine

@MainActor
final class NearbyDictation: ObservableObject {
    enum State { case idle, preparing, listening, finishing }
    @Published private(set) var state: State = .idle
    @Published var draft = ""
    @Published private(set) var issue = ""
    private weak var owner: TranslationViewModel?
    private let audio = AudioController()
    private var recognizer: SpeechRecognizer?
    private var work: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var prefix = ""
    private var token = UUID()

    func start(listener: TranslationViewModel, language: AppLanguage) {
        guard state == .idle, listener.reserveNearbyAudio() else { issue = "请先暂停其他收音。"; return }
        owner = listener
        prefix = draft
        issue = ""
        state = .preparing
        let id = UUID()
        token = id
        let next = SpeechRecognizer()
        recognizer = next
        work = Task { [weak self] in
            guard let self else { return }
            do {
                guard await AudioController.requestPermission() else { throw PipelineError.message("请允许麦克风访问。") }
                try Task.checkCancellation()
                let variants = await SpeechRecognizer.availableVariants(for: language)
                var chosen: SpeechVariant?
                for variant in variants {
                    try Task.checkCancellation()
                    if await SpeechRecognizer.hasInstalledAssets(for: variant) { chosen = variant; break }
                }
                try Task.checkCancellation()
                guard let chosen else { throw PipelineError.message("请在模型中心下载该语言的本机语音资源，或直接打字。") }
                try await audio.configurePhoneMicrophone()
                try Task.checkCancellation()
                let fifo = try audio.start(side: .both, onLevel: { _ in }, onRouteFailure: { [weak self] note in
                    if self?.token == id { self?.stop(note) }
                })
                try await next.start(variant: chosen, lowLatency: true, finiteTurn: true, onLocale: { _ in },
                                     audio: fifo, onResult: { [weak self] update in
                    guard let self, token == id else { return }
                    let gap = prefix.isEmpty || language == .chinese || language == .japanese ? "" : " "
                    draft = prefix + gap + update.text
                    if update.isFinal { prefix = draft }
                }, onError: { [weak self] error in
                    if self?.token == id { self?.stop(error.localizedDescription) }
                })
                try Task.checkCancellation()
                state = .listening
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    if self?.token == id { self?.finish() }
                }
            } catch { if token == id { stop(error.localizedDescription) } }
        }
    }

    func finish() {
        guard state == .listening, let recognizer else { return }
        state = .finishing
        timeout?.cancel()
        audio.finishTurnCapture()
        let id = token
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            if self?.token == id { self?.stop("已保留当前文字，请核对。") }
        }
        work = Task {
            do {
                try await recognizer.finishTurn()
                if token == id { stop() }
            } catch { if token == id { stop(error.localizedDescription) } }
        }
    }

    func stop(_ message: String = "") {
        issue = message
        token = UUID()
        timeout?.cancel(); timeout = nil
        work?.cancel(); work = nil
        if owner != nil {
            audio.stop()
            owner?.releaseNearbyAudio()
            owner = nil
        }
        if let recognizer { Task { await recognizer.stop() } }
        recognizer = nil
        prefix = ""
        state = .idle
    }
}
