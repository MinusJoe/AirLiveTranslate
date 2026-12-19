import Foundation
import Combine
import FluidAudio
import CoreML
import Translation

enum ModelResource: Hashable, Sendable {
    case multilingual, whisper(WhisperPreset), speakers, silero, speech(SpeechVariant), translation(AppLanguage, AppLanguage)
    static let worldSpeech: Self = .whisper(.base)

    static func matchingWhisperPresets(_ search: String, matchesLanguage: Bool) -> [WhisperPreset] {
        if matchesLanguage || LanguageSearch(search).matchesAutomatic { return WhisperPreset.allCases }
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return WhisperPreset.allCases.filter { $0.label.localizedCaseInsensitiveContains(term) }
    }

    var verificationKey: String? {
        switch self {
        case .whisper(let preset): return "models.verified.whisperkit-1.1.1-" + preset.rawValue
        case .multilingual: return "models.verified.sensevoice-small-fp16-v1"
        case .speakers: return "models.verified.pyannote-wespeaker-v2"
        case .silero: return "models.verified.silero-vad-6.2.1"
        case .speech, .translation: return nil
        }
    }
    var title: String {
        switch self {
        case .multilingual: return "SenseVoice Small · FP16"
        case .whisper(let preset): return preset.label + " · 多语种"
        case .speakers: return "Pyannote 分段 + WeSpeaker v2"
        case .silero: return "Silero VAD · v6.2.1"
        case .speech(let variant): return "Apple 语音识别 · " + variant.name
        case .translation(let from, let to): return "Apple 翻译 · \(from.name) → \(to.name)"
        }
    }

    static func live(variant: SpeechVariant, target: AppLanguage, localTranslation: Bool, automatic: Bool = false,
                     preset: WhisperPreset = .base) -> [Self] {
        if automatic { return [.whisper(preset)] }
        return [.speech(variant)] + (localTranslation ? [.translation(variant.language, target)] : [])
    }

    static func dialogueSpeech(partner: AppLanguage, home: AppLanguage, automatic: Bool) -> Self {
        let supported = AppLanguage.eastAsianModelLanguages
        return automatic || !supported.contains(home) || !supported.contains(partner) ? .worldSpeech : .multilingual
    }

    static func dialogue(partner: AppLanguage, enrollment: Bool, localTranslation: Bool, automatic: Bool = false,
                         home: AppLanguage = .chinese) -> [Self] {
        if enrollment { return [.speakers] }
        let pairs: [Self] = localTranslation && !automatic
            ? LiveLanguagePair.dialoguePairs(partner: partner, home: home).map { .translation($0.source, $0.target) } : []
        let engine = dialogueSpeech(partner: partner, home: home, automatic: automatic)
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

/// Whisper models can be large. Join identical requests, but never start a
/// second preset or queue live audio behind an unrelated model download.
@MainActor
final class WhisperLoadSlot<Value: Sendable> {
    private var active: (preset: WhisperPreset, task: Task<Value, Error>)?
    var activePreset: WhisperPreset? { active?.preset }

    func start(_ preset: WhisperPreset, begin: () -> UUID,
               operation: @escaping @MainActor (UUID) async throws -> Value) throws -> Task<Value, Error> {
        if let active {
            guard active.preset == preset else {
                throw PipelineError.message("\(active.preset.label) 正在准备，完成后请重试。")
            }
            return active.task
        }
        // Publish .preparing in the caller's turn, before another startup
        // probe can mistake this request for a missing model.
        let id = begin()
        let task = Task {
            defer { self.active = nil }
            return try await operation(id)
        }
        active = (preset, task)
        return task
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
    private(set) var manualRequestID: UUID?
    private var manualDeadline: Task<Void, Never>?
    private var versions: [ModelResource: UUID] = [:]
    private let speakerLoad = SharedModelLoad<DiarizerModels>()
    private let vadLoad = SharedModelLoad<VadManager>()
    private var vadManager: VadManager?
    private let recognizerLoad = SharedModelLoad<SenseVoiceManager>()
    private let worldLoad = WhisperLoadSlot<WhisperSpeech>()
    private struct WeakRecognizer { weak var model: WhisperSpeech? }
    private var worldRecognizers: [WhisperPreset: WeakRecognizer] = [:]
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

    nonisolated private static var sileroFile: URL {
        MLModelConfigurationUtils.defaultModelsDirectory(for: .vad).appendingPathComponent(ModelNames.VAD.sileroVadFile)
    }

    func loadVoiceDetector(offline: Bool = false) async throws -> VadManager {
        if let vadManager { return vadManager }
        if offline {
            // Bypass the model hub entirely in local-only travel mode.
            let manager = try await Task.detached(priority: .utility) {
                let model = try MLModel(contentsOf: Self.sileroFile, configuration: MLModelConfiguration())
                return VadManager(vadModel: model)
            }.value
            vadManager = manager
            states[.silero] = .installed
            return manager
        }
        return try await vadLoad.run {
            let id = self.beginLoading(.silero)
            do {
                let manager = try await VadManager(progressHandler: self.handler(.silero, id))
                self.vadManager = manager
                self.finish(.silero, id)
                return manager
            } catch { throw self.failure(.silero, id, error) }
        }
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

    func loadWorldSpeech(_ preset: WhisperPreset = .base) async throws -> WhisperSpeech {
        try Task.checkCancellation()
        let task = try worldTask(preset)
        let model = try await task.value
        try Task.checkCancellation()
        return model
    }

    func otherWhisperPreparing(_ kind: ModelResource) -> WhisperPreset? {
        guard case .whisper(let preset) = kind, let active = worldLoad.activePreset, active != preset else { return nil }
        return active
    }

    private func worldTask(_ preset: WhisperPreset) throws -> Task<WhisperSpeech, Error> {
        let kind = ModelResource.whisper(preset)
        if let model = worldRecognizers[preset]?.model, states[kind] == .installed || states[kind] == .cached {
            states[kind] = .installed
            return Task { model }
        }
        let retry: Bool
        if case .failed = states[kind] { retry = true } else { retry = false }
        return try worldLoad.start(preset, begin: { self.beginLoading(kind) }) { id in
            do {
                let model = try await WhisperSpeech.load(preset: preset, recheckWeights: retry) { [weak self] phase, fraction in
                    Task { @MainActor in
                        guard let self, self.versions[kind] == id else { return }
                        switch phase {
                        case .loading:
                            self.states[kind] = .preparing(phase.label, nil)
                        case .weights:
                            if self.states[kind] == .preparing(WhisperSpeech.PreparationPhase.loading.label, nil) { return }
                            self.progress(kind, id: id, label: "下载 " + preset.label, fraction: fraction)
                        }
                    }
                }
                self.worldRecognizers[preset] = WeakRecognizer(model: model)
                self.finish(kind, id)
                return model
            } catch { throw self.failure(kind, id, error) }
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
        case .whisper(let preset): _ = try? worldTask(preset)
        case .multilingual: Task { _ = try? await loadMultilingual() }
        case .speakers: Task { _ = try? await loadSpeakers() }
        case .silero: Task { _ = try? await loadVoiceDetector() }
        case .speech(let variant): Task { try? await installSpeech(variant) }
        case .translation(let from, let to):
            guard manualPair == nil else { return }
            manualPair = kind
            let id = begin(kind, label: "等待系统确认")
            manualRequestID = id
            manualStarted = false
            translationRequest = .init(source: .init(identifier: from.rawValue), target: .init(identifier: to.rawValue))
            manualDeadline?.cancel()
            manualDeadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                self?.cancelPendingPair(id, message: "系统未开始安装，请返回前台重试。")
            }
        }
    }

    func cancelPendingPair(_ requestID: UUID, message: String = "已取消等待系统安装。") {
        guard !manualStarted, manualRequestID == requestID, let kind = manualPair else { return }
        manualDeadline?.cancel()
        manualDeadline = nil
        manualRequestID = nil
        manualPair = nil
        translationRequest = nil
        if versions[kind] == requestID { finish(kind, requestID, error: PipelineError.message(message)) }
    }

    func installRequestedPair(_ session: TranslationSession, requestID: UUID) async {
        guard manualRequestID == requestID, case .translation(let from, let to) = manualPair, !manualStarted,
              session.sourceLanguage?.languageCode == Locale.Language(identifier: from.rawValue).languageCode,
              session.targetLanguage?.languageCode == Locale.Language(identifier: to.rawValue).languageCode else { return }
        manualDeadline?.cancel()
        manualDeadline = nil
        manualStarted = true
        defer {
            if manualRequestID == requestID {
                manualRequestID = nil; manualPair = nil; translationRequest = nil
                manualStarted = false
            }
        }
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
            case .multilingual, .whisper, .speakers, .silero:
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
        if kind == .silero {
            return FileManager.default.fileExists(atPath: sileroFile.appendingPathComponent("coremldata.bin").path)
        }
        if case .whisper(let preset) = kind { return WhisperSpeech.hasLocalAssets(preset) }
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
