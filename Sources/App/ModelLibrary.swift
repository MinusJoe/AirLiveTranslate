import Foundation
import Combine
import FluidAudio
import Translation

enum ModelResource: Hashable, Sendable {
    case multilingual, worldSpeech, speakers, speech(SpeechVariant), translation(AppLanguage, AppLanguage)

    var verificationKey: String? {
        switch self {
        case .worldSpeech: return "models.verified.whisperkit-1.1.1-base"
        case .multilingual: return "models.verified.sensevoice-small-fp16-v1"
        case .speakers: return "models.verified.pyannote-wespeaker-v2"
        case .speech, .translation: return nil
        }
    }
    var title: String {
        switch self {
        case .multilingual: return "SenseVoice Small · FP16"
        case .worldSpeech: return "Whisper Base · 多语种"
        case .speakers: return "Pyannote 分段 + WeSpeaker v2"
        case .speech(let variant): return "Apple 语音识别 · " + variant.name
        case .translation(let from, let to): return "Apple 翻译 · \(from.name) → \(to.name)"
        }
    }

    static func live(variant: SpeechVariant, target: AppLanguage, localTranslation: Bool, automatic: Bool = false) -> [Self] {
        if automatic { return [.worldSpeech] }
        return [.speech(variant)] + (localTranslation ? [.translation(variant.language, target)] : [])
    }

    static func dialogue(partner: AppLanguage, enrollment: Bool, localTranslation: Bool, automatic: Bool = false) -> [Self] {
        if enrollment { return [.speakers] }
        let pairs: [Self] = localTranslation && !automatic ? [.translation(.chinese, partner), .translation(partner, .chinese)] : []
        let engine: Self = automatic || !AppLanguage.eastAsianModelLanguages.contains(partner) ? .worldSpeech : .multilingual
        return pairs + [.speakers, engine]
    }
}

enum ModelResourceState: Equatable, Sendable {
    case checking, missing, cached, installed, unavailable(String), preparing(String, Double?), failed(String)

    static func activity(for update: DownloadProgress) -> (label: String, fraction: Double?) {
        switch update.phase {
        case .listing: return ("正在检查模型文件", nil)
        case .downloading(let completed, let total):
            // FluidAudio reports 0/0 when it finds the files locally.
            if total == 0 { return ("已找到本地文件，正在加载", nil) }
            if completed >= total { return ("文件传输完成 · 正在准备模型", update.fractionCompleted) }
            return ("正在下载文件 \(completed)/\(total)", update.fractionCompleted)
        case .compiling(let name):
            return (name.isEmpty ? "正在完成加载" : "文件已就绪 · 编译与加载 \(name)", update.fractionCompleted)
        @unknown default: return ("正在准备", nil)
        }
    }

    func updated(label: String, fraction: Double?) -> Self {
        guard case .preparing(_, let old) = self else { return self }
        guard let fraction, fraction.isFinite else { return old == nil ? .preparing(label, nil) : self }
        let value = floor(min(1, max(0, fraction)) * 100) / 100
        guard value >= (old ?? 0) else { return self }
        return .preparing(label, value)
    }
}

/// Manual predownloads and normal session startup join the same underlying job.
@MainActor
final class SharedModelLoad<Value: Sendable> {
    private var active: Task<Value, Error>?
    func run(_ operation: @escaping @MainActor () async throws -> Value) async throws -> Value {
        if let active { return try await active.value }
        let task = Task {
            defer { self.active = nil }
            return try await operation()
        }
        active = task
        return try await task.value
    }
}

@MainActor
final class ModelLibrary: ObservableObject {
    static func translationLanguages() async -> [AppLanguage] {
        let locales = await LanguageAvailability().supportedLanguages
        let languages = Set(locales.compactMap { $0.languageCode?.identifier }.compactMap(AppLanguage.init(rawValue:)))
        return AppLanguage.allCases.filter { languages.contains($0) }
    }
    @Published private(set) var states: [ModelResource: ModelResourceState] = [:]
    @Published private(set) var translationRequest: TranslationSession.Configuration?
    private var manualPair: ModelResource?
    private var manualStarted = false
    private var versions: [ModelResource: UUID] = [:]
    private let speakerLoad = SharedModelLoad<DiarizerModels>()
    private let recognizerLoad = SharedModelLoad<SenseVoiceManager>()
    private let worldLoad = SharedModelLoad<WhisperSpeech>()
    private weak var worldRecognizer: WhisperSpeech?
    private weak var loadedRecognizer: SenseVoiceManager?
    private var speechLoads: [SpeechVariant: SharedModelLoad<Void>] = [:]
    private var pairLoads: [ModelResource: SharedModelLoad<Void>] = [:]

    private func begin(_ kind: ModelResource, label: String) -> UUID {
        let id = UUID()
        versions[kind] = id
        states[kind] = .preparing(label, nil)
        return id
    }

    private func progress(_ kind: ModelResource, id: UUID, label: String, fraction: Double?) {
        guard versions[kind] == id, let current = states[kind] else { return }
        let next = current.updated(label: label, fraction: fraction)
        if current != next { states[kind] = next }
    }

    private func finish(_ kind: ModelResource, _ id: UUID, error: Error? = nil) {
        guard versions[kind] == id else { return }
        versions[kind] = UUID()
        if let key = kind.verificationKey { UserDefaults.standard.set(error == nil, forKey: key) }
        states[kind] = error.map { .failed($0.localizedDescription) } ?? .installed
    }

    private func failure(_ kind: ModelResource, _ id: UUID, _ error: Error) -> Error {
        finish(kind, id, error: error)
        if error is CancellationError { return error }
        return PipelineError.message("\(kind.title)：\(error.localizedDescription)")
    }

    private func handler(_ kind: ModelResource, _ id: UUID) -> ProgressHandler {
        { [weak self] update in
            let activity = ModelResourceState.activity(for: update)
            Task { @MainActor in self?.progress(kind, id: id, label: activity.label, fraction: activity.fraction) }
        }
    }

    private func beginLoading(_ kind: ModelResource) -> UUID {
        let local = states[kind] == .cached || states[kind] == .installed
        return begin(kind, label: local ? "正在加载本地文件" : "正在检查模型文件")
    }

    func loadSpeakers() async throws -> DiarizerModels {
        try await speakerLoad.run {
            let id = self.beginLoading(.speakers)
            do {
                let models = try await DiarizerModels.downloadIfNeeded(progressHandler: self.handler(.speakers, id))
                self.finish(.speakers, id)
                return models
            } catch { throw self.failure(.speakers, id, error) }
        }
    }

    func loadMultilingual() async throws -> SenseVoiceManager {
        if let loadedRecognizer, states[.multilingual] == .cached || states[.multilingual] == .installed {
            states[.multilingual] = .installed
            return loadedRecognizer
        }
        return try await recognizerLoad.run {
            let id = self.beginLoading(.multilingual)
            do {
                let manager = try await SenseVoiceManager.load(progressHandler: self.handler(.multilingual, id))
                self.loadedRecognizer = manager
                self.finish(.multilingual, id)
                return manager
            } catch { throw self.failure(.multilingual, id, error) }
        }
    }

    func loadWorldSpeech() async throws -> WhisperSpeech {
        if let worldRecognizer, states[.worldSpeech] == .installed || states[.worldSpeech] == .cached {
            states[.worldSpeech] = .installed
            return worldRecognizer
        }
        return try await worldLoad.run {
            let retry: Bool
            if case .failed = self.states[.worldSpeech] { retry = true } else { retry = false }
            let id = self.beginLoading(.worldSpeech)
            do {
                let model = try await WhisperSpeech.load(recheckWeights: retry) { [weak self] phase, fraction in
                    Task { @MainActor in
                        guard let self, self.versions[.worldSpeech] == id else { return }
                        switch phase {
                        case .loading:
                            self.states[.worldSpeech] = .preparing(phase.label, nil)
                        case .weights:
                            if self.states[.worldSpeech] == .preparing(WhisperSpeech.PreparationPhase.loading.label, nil) { return }
                            self.progress(.worldSpeech, id: id, label: phase.label, fraction: fraction)
                        }
                    }
                }
                self.worldRecognizer = model
                self.finish(.worldSpeech, id)
                return model
            } catch { throw self.failure(.worldSpeech, id, error) }
        }
    }

    func installSpeech(_ variant: SpeechVariant) async throws {
        let slot = speechLoads[variant] ?? SharedModelLoad<Void>()
        speechLoads[variant] = slot
        try await slot.run {
            let kind = ModelResource.speech(variant)
            let id = self.begin(kind, label: "正在检查系统资源")
            do {
                if !(await SpeechRecognizer.hasInstalledAssets(for: variant)) {
                    try await SpeechRecognizer.installAssets(for: variant) { [weak self] fraction in
                        self?.progress(kind, id: id, label: "系统下载与安装", fraction: fraction)
                    }
                }
                guard await SpeechRecognizer.hasInstalledAssets(for: variant) else {
                    throw PipelineError.message("系统尚未安装这个语音模型。")
                }
                self.finish(kind, id)
            } catch { throw self.failure(kind, id, error) }
        }
    }

    func prepareTranslation(_ session: TranslationSession, from: AppLanguage, to: AppLanguage) async throws {
        let kind = ModelResource.translation(from, to)
        let slot = pairLoads[kind] ?? SharedModelLoad<Void>()
        pairLoads[kind] = slot
        try await slot.run {
            let id = self.begin(kind, label: "正在检查系统翻译包")
            do {
                let available = LanguageAvailability()
                let source = Locale.Language(identifier: from.rawValue), target = Locale.Language(identifier: to.rawValue)
                try await Self.ensureTranslationInstalled(status: {
                    await available.status(from: source, to: target)
                }, install: {
                    self.progress(kind, id: id, label: "等待系统确认或安装", fraction: nil)
                    try await session.prepareTranslation()
                })
                self.finish(kind, id)
            } catch { throw self.failure(kind, id, error) }
        }
        try Task.checkCancellation()
    }

    static func ensureTranslationInstalled(status: () async -> LanguageAvailability.Status,
                                           install: () async throws -> Void) async throws {
        let current = await status()
        try Task.checkCancellation()
        switch current {
        case .installed: return
        case .supported: try await install()
        default: throw PipelineError.message("系统不支持这个语言对。")
        }
        try Task.checkCancellation()
        guard await status() == .installed else { throw PipelineError.message("系统尚未完成安装。") }
    }

    func request(_ kind: ModelResource) {
        if case .preparing = states[kind] { return }
        switch kind {
        case .worldSpeech: Task { _ = try? await loadWorldSpeech() }
        case .multilingual: Task { _ = try? await loadMultilingual() }
        case .speakers: Task { _ = try? await loadSpeakers() }
        case .speech(let variant): Task { try? await installSpeech(variant) }
        case .translation(let from, let to):
            guard manualPair == nil else { return }
            manualPair = kind
            _ = begin(kind, label: "等待系统确认")
            manualStarted = false
            translationRequest = .init(source: .init(identifier: from.rawValue), target: .init(identifier: to.rawValue))
        }
    }

    func installRequestedPair(_ session: TranslationSession) async {
        guard case .translation(let from, let to) = manualPair, !manualStarted,
              session.sourceLanguage?.languageCode == Locale.Language(identifier: from.rawValue).languageCode,
              session.targetLanguage?.languageCode == Locale.Language(identifier: to.rawValue).languageCode else { return }
        manualStarted = true
        defer { manualPair = nil; translationRequest = nil }
        do { try await prepareTranslation(session, from: from, to: to) } catch { /* state contains the error */ }
    }

    func refresh(_ kinds: [ModelResource]) async {
        for kind in kinds {
            if case .preparing = states[kind] { continue }
            let version = versions[kind]
            let status: ModelResourceState
            switch kind {
            case .speech(let variant):
                if await SpeechRecognizer.hasInstalledAssets(for: variant) { status = .installed }
                else if await SpeechRecognizer.availableVariants(for: variant.language).contains(variant) { status = .missing }
                else { status = .unavailable("系统不支持此识别地区") }
            case .translation(let from, let to):
                switch await LanguageAvailability().status(from: .init(identifier: from.rawValue), to: .init(identifier: to.rawValue)) {
                case .installed: status = .installed
                case .supported: status = .missing
                default: status = .unavailable("系统不支持这个语言对")
                }
            case .multilingual, .worldSpeech, .speakers:
                let cached = await Task.detached(priority: .utility) { Self.cached(kind) }.value
                let verified = kind.verificationKey.map { UserDefaults.standard.bool(forKey: $0) } ?? false
                status = cached ? (verified ? .installed : .cached) : .missing
            }
            guard !Task.isCancelled else { return }
            if versions[kind] == version {
                if status == .missing, let key = kind.verificationKey {
                    UserDefaults.standard.removeObject(forKey: key)
                }
                if case .failed = states[kind], status == .missing || status == .cached { continue }
                if states[kind] == .installed && status == .cached { continue }
                states[kind] = status
            }
        }
    }

    /// Check only resources used by this session. These probes do not install anything.
    func checkForStartup(_ kinds: [ModelResource], allowUnavailablePairs: Bool = false) async throws {
        await withTaskGroup(of: Void.self) { group in
            for kind in kinds {
                if case .failed = states[kind] { states[kind] = .checking }
                group.addTask { await self.refresh([kind]) }
            }
        }
        try Task.checkCancellation()
        for kind in kinds {
            if allowUnavailablePairs, case .translation = kind { continue }
            if case .unavailable(let reason) = states[kind] { throw PipelineError.message("\(kind.title)：\(reason)") }
        }
    }

    func waitingForOtherPair(_ kind: ModelResource) -> Bool {
        if case .translation = kind, let manualPair { return manualPair != kind }
        return false
    }

    nonisolated private static func cached(_ kind: ModelResource) -> Bool {
        if kind == .worldSpeech { return WhisperSpeech.hasLocalAssets() }
        if kind == .multilingual {
            return SenseVoiceModels.modelsExist(at: MLModelConfigurationUtils.defaultModelsDirectory(for: .senseVoiceSmall))
        }
        let fm = FileManager.default
        let root = DiarizerModels.defaultModelsDirectory()
        return DiarizerModels.requiredModelNames.allSatisfy { name in
            let dir = root.appendingPathComponent(name)
            guard fm.fileExists(atPath: dir.appendingPathComponent("coremldata.bin").path),
                  let contents = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return false }
            return !contents.contains { ($0 as? URL)?.pathExtension == "partial" }
        }
    }
}
