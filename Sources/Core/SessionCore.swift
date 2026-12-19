import Foundation

struct AppLanguage: RawRepresentable, Hashable, CaseIterable, Identifiable, Sendable {
    let rawValue: String
    var id: String { rawValue }

    // Language tokens in multilingual Whisper Base (v1/v2 vocabulary).
    private static let tokens = "en zh de es ru ko fr ja pt tr pl ca nl ar sv it id hi fi vi he uk el ms cs ro da hu ta no th ur hr bg lt la mi ml cy sk te fa lv bn sr az sl kn et mk br eu is hy ne mn bs kk sq sw gl mr pa si km sn yo so af oc ka be tg sd gu am yi lo uz fo ht ps tk nn mt sa lb my bo tl mg as tt haw ln ha ba jw su".split(separator: " ").map(String.init)
    private static let aliases = ["zh": "zh-Hans", "tl": "fil", "jw": "jv", "nb": "no", "iw": "he", "in": "id"]
    static let allCases = tokens.map { Self(code: aliases[$0] ?? $0) }
    private static let supported = Set(allCases.map(\.rawValue))
    static let chinese = Self(code: "zh-Hans"), english = Self(code: "en")
    static let japanese = Self(code: "ja"), korean = Self(code: "ko")
    static let eastAsianModelLanguages: Set<Self> = [.chinese, .english, .japanese, .korean]
    static let common = ["en", "zh-Hans", "ja", "ko", "fr", "es", "de", "it", "pt", "ru", "ar", "th", "vi"].compactMap(Self.init(rawValue:))

    private init(code: String) { rawValue = code }
    init?(rawValue: String) {
        let code = Self.aliases[rawValue] ?? rawValue
        guard Self.supported.contains(code) else { return nil }
        self.rawValue = code
    }

    var localizedName: String { Locale(identifier: "zh-Hans").localizedString(forLanguageCode: rawValue == "zh-Hans" ? "zh" : rawValue) ?? rawValue }
    var nativeName: String { Locale(identifier: rawValue).localizedString(forLanguageCode: rawValue == "zh-Hans" ? "zh" : rawValue) ?? rawValue }
    var name: String {
        switch self {
        case .chinese: return "中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        default: return localizedName
        }
    }
    // Build the name index once, on the first nonempty search.
    fileprivate static let searchNames: [Self: [String]] = Dictionary(uniqueKeysWithValues: allCases.map { language in
        let code = language == .chinese ? "zh" : language.rawValue
        let chinese = language.localizedName
        let english = Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
        let pinyin = chinese.applyingTransform(.toLatin, reverse: false) ?? chinese
        let codes = aliases.compactMap { $0.value == language.rawValue ? $0.key : nil }
        let names = [chinese, language.nativeName, english, language.name, language.rawValue, pinyin,
                     pinyin.replacingOccurrences(of: " ", with: "")] + codes
        return (language, names.map(LanguageSearch.normalize))
    })
    var speechLocale: String {
        let iso = self == .chinese ? "zh" : rawValue
        if let region = Locale(identifier: Locale.Language(identifier: rawValue).maximalIdentifier).region?.identifier {
            return iso + "-" + region
        }
        return iso
    }
}

struct LanguageSearch {
    private let term: String
    init(_ query: String) { term = Self.normalize(query) }
    var isEmpty: Bool { term.isEmpty }

    fileprivate static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "_", with: "-")
    }

    var matchesAutomatic: Bool { isEmpty || ["自动识别", "automatic"].contains { $0.contains(term) } }

    func languages(in available: [AppLanguage]) -> [AppLanguage] {
        ranked(available) { AppLanguage.searchNames[$0] ?? [] }
    }

    func regions(in available: [SpeechVariant]) -> [SpeechVariant] {
        ranked(available) { variant in
            let english = Locale(identifier: "en").localizedString(forIdentifier: variant.rawValue) ?? variant.rawValue
            let regionNames = [variant.rawValue, variant.name, english].map(Self.normalize)
            return regionNames + (AppLanguage.searchNames[variant.language] ?? [])
        }
    }

    private func ranked<T>(_ available: [T], names: (T) -> [String]) -> [T] {
        guard !isEmpty else { return available }
        var exact: [T] = [], partial: [T] = []
        for item in available {
            let fields = names(item)
            if fields.contains(term) { exact.append(item) }
            else if fields.contains(where: { $0.contains(term) }) { partial.append(item) }
        }
        return exact + partial
    }
}

enum LiveDirection: Hashable, Sendable {
    case automatic(AppLanguage, home: AppLanguage = .chinese)
    case fixed(LiveLanguagePair)

    var primaryTarget: AppLanguage {
        switch self {
        case .automatic(let target, _): target
        case .fixed(let pair): pair.target
        }
    }

    /// The selected foreign language is both the outgoing target and the
    /// incoming language for replies. Other detected languages use the target.
    func destination(for detected: AppLanguage?) -> AppLanguage {
        if case .automatic(let target, let home) = self, detected == target { return home }
        return primaryTarget
    }

    var suggestedPacks: [LiveLanguagePair] {
        guard case .automatic(let partner, let home) = self else { return [] }
        return LiveLanguagePair.dialoguePairs(partner: partner, home: home)
    }

    var descriptionText: String {
        switch self {
        case .automatic(let target, let home) where home == target:
            "其他语言译成\(home.localizedName)，\(home.localizedName)只显示原文。"
        case .automatic(let target, let home):
            "\(target.localizedName)译成\(home.localizedName)，其余译成\(target.localizedName)。"
        case .fixed(let pair): "\(pair.source.localizedName) → \(pair.target.localizedName)"
        }
    }

    /// A single fallback is kept for the fixed recognizer and older settings.
    /// It must never decide the language of an auto-detected utterance.
    func storedPair(previous: LiveLanguagePair) -> LiveLanguagePair {
        switch self {
        case .fixed(let pair): return pair
        case .automatic(let to, let home):
            if home != to { return .init(source: home, target: to) }
            let other = previous.source == to ? previous.target : previous.source
            return LiveLanguagePair(source: other == to ? (to == .chinese ? .english : .chinese) : other, target: to)
        }
    }

    static func homeLanguage(from defaults: UserDefaults) -> AppLanguage {
        defaults.string(forKey: "live.homeLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .chinese
    }

    static func restored(from defaults: UserDefaults) -> Self {
        let saved = defaults.stringArray(forKey: "live.languagePair")
        let pair = LiveLanguagePair.restore(saved)
        let automatic = defaults.object(forKey: "live.automaticSource") as? Bool ?? false
        return automatic ? .automatic(pair.target, home: homeLanguage(from: defaults)) : .fixed(pair)
    }
}

struct LiveLanguagePair: Hashable, Sendable {
    let source: AppLanguage
    let target: AppLanguage

    static let standard = Self(source: .english, target: .chinese)
    var label: String { "\(source.name) → \(target.name)" }

    static func dialoguePairs(partner: AppLanguage, home: AppLanguage = .chinese) -> [Self] {
        guard partner != home else { return [] }
        return [Self(source: home, target: partner), Self(source: partner, target: home)]
    }

    static func restore(_ values: [String]?) -> Self {
        guard let values, values.count == 2, let from = AppLanguage(rawValue: values[0]),
              let to = AppLanguage(rawValue: values[1]), from != to else { return .standard }
        return Self(source: from, target: to)
    }
}

struct SpeechVariant: RawRepresentable, Hashable, Identifiable, Sendable {
    let rawValue: String
    let language: AppLanguage
    var id: String { rawValue }
    var localeIdentifier: String { rawValue }
    private init(language: AppLanguage, identifier: String) { self.language = language; rawValue = identifier }
    init?(rawValue: String) {
        let locale = Locale(identifier: rawValue)
        guard let iso = locale.language.languageCode?.identifier, let lang = AppLanguage(rawValue: iso) else { return nil }
        let base = lang == .chinese ? "zh" : lang.rawValue
        self.init(language: lang, identifier: base + (locale.region.map { "-" + $0.identifier } ?? ""))
    }
    static let englishUS = Self(language: .english, identifier: "en-US"), englishUK = Self(language: .english, identifier: "en-GB")
    static let englishAustralia = Self(language: .english, identifier: "en-AU"), englishIndia = Self(language: .english, identifier: "en-IN")
    static let chineseMainland = Self(language: .chinese, identifier: "zh-CN"), chineseTaiwan = Self(language: .chinese, identifier: "zh-TW")
    static let japaneseJapan = Self(language: .japanese, identifier: "ja-JP"), koreanKorea = Self(language: .korean, identifier: "ko-KR")
    var name: String { Locale(identifier: "zh-Hans").localizedString(forIdentifier: rawValue) ?? rawValue }
    static func defaultVariant(for language: AppLanguage) -> Self {
        Self(language: language, identifier: language.speechLocale)
    }
    static func supported(for language: AppLanguage, identifiers: [String]) -> [Self] {
        let matches = Set(identifiers.compactMap(Self.init(rawValue:)).filter { $0.language == language })
        let preferred = defaultVariant(for: language)
        return matches.sorted { a, b in a == preferred ? b != preferred : b != preferred && a.rawValue < b.rawValue }
    }
    func matches(_ identifier: String) -> Bool { Self(rawValue: identifier) == self }
}

enum CaptureSource: String, CaseIterable, Identifiable, Sendable {
    case automatic, phone, headset
    var id: String { rawValue }
    var name: String {
        switch self {
        case .automatic: return "自动（耳机优先）"
        case .phone: return "iPhone 麦克风"
        case .headset: return "仅耳机远场收音"
        }
    }
}

enum OutputSide: String, CaseIterable, Identifiable, Sendable {
    case both, left, right
    var id: String { rawValue }
    var name: String {
        switch self {
        case .both: return "双耳"
        case .left: return "左耳"
        case .right: return "右耳"
        }
    }
}

struct SessionEpoch: Equatable, Sendable {
    private(set) var value: UInt64 = 0
    @discardableResult mutating func advance() -> UInt64 {
        value &+= 1
        return value
    }
    func accepts(_ candidate: UInt64) -> Bool { value == candidate }
}

struct SpeechSegment: Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    let start: Double
    let end: Double
    let receivedAt: Date
    let committedAtUptime: TimeInterval
    var audioEndUptime: TimeInterval?
    var localTranslation: String?
    var contextCorrection: String?
    var translationInput: String { contextCorrection ?? text }

    var sourceLanguage: AppLanguage?
    var targetLanguage: AppLanguage?

    init(text: String, start: Double, end: Double, receivedAt: Date = Date(),
         committedAtUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        id = UUID()
        self.text = text
        self.start = start
        self.end = end
        self.receivedAt = receivedAt
        self.committedAtUptime = committedAtUptime
    }
}

/// Deduplicate by finalized audio range, never by text: repeated words can be genuine speech.
struct FinalizationLedger {
    private(set) var lastEnd: Double = -.infinity

    mutating func accept(text: String, start: Double, end: Double) -> SpeechSegment? {
        guard start.isFinite, end.isFinite, end > start, end > lastEnd,
              start >= lastEnd - 0.001 else { return nil }
        lastEnd = end
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return SpeechSegment(text: trimmed, start: start, end: end)
    }
}

enum PipelineError: LocalizedError, Equatable {
    case message(String)
    case backlog
    case staleSegment
    case oversizedSegment
    case synthesisBacklog
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .backlog: return "译文已积压，已暂停收音。未播完的片段已标记，请稍后重新开始。"
        case .staleSegment: return "译文落后超过 20 秒，已暂停，避免继续播放过时内容。"
        case .oversizedSegment: return "识别片段过长，已暂停。请让对方适当停顿后重试。"
        case .synthesisBacklog: return "语音合成缓冲已满，这段译音未播完。"
        }
    }
}

struct SegmentQueue {
    private(set) var items: [SpeechSegment] = []
    let capacity: Int
    let characterLimit: Int

    init(capacity: Int = 6, characterLimit: Int = 1800) {
        self.capacity = capacity
        self.characterLimit = characterLimit
    }

    mutating func append(_ segment: SpeechSegment) throws {
        guard segment.text.count <= 600 else { throw PipelineError.oversizedSegment }
        guard items.count < capacity,
              items.reduce(0, { $0 + $1.text.count }) + segment.text.count <= characterLimit else {
            throw PipelineError.backlog
        }
        items.append(segment)
    }

    mutating func pop(now: Date = Date()) throws -> SpeechSegment? {
        guard !items.isEmpty else { return nil }
        guard now.timeIntervalSince(items[0].receivedAt) <= 20 else { throw PipelineError.staleSegment }
        return items.removeFirst()
    }

    mutating func removeAll() { items.removeAll() }
    mutating func remove(ids: Set<UUID>) { items.removeAll { ids.contains($0.id) } }
}

enum CaptionStatus: String, Sendable {
    case originalOnly = "仅原文"
    case waiting = "待翻译"
    case translating = "翻译中"
    case speaking = "播报中"
    case complete = "已播报"
    case briefed = "已播要点"
    case interrupted = "未播完"
    case failed = "处理失败"
    case readyToSpeak = "待播报"
    case unspoken = "仅字幕·未播报"
    case superseded = "识别已修订"
    case corrected = "更正字幕·未重播"
    case unconfirmed = "未定稿"
}

struct Caption: Identifiable, Sendable {
    let id: UUID
    var original: String
    var repairRevision = 0
    var originatingTool: TranslationTool = .live
    var personalMatch: PersonalTranslationMatch?
    let sourceLanguage: AppLanguage?
    let speechTime: Date?
    var detectedLanguage: AppLanguage?
    var missingPack: LiveLanguagePair?
    let targetLanguage: AppLanguage
    var translated: String = ""
    // Preview text is never a replay, export, favourite or meeting-minutes source.
    var partialTranslation: String = ""
    var partialIsLocal = false
    var visiblePartial: String? {
        guard status == .translating, translated.isEmpty, !partialTranslation.isEmpty else { return nil }
        return partialTranslation
    }
    var partialLabel: String { partialIsLocal ? "本机预译 · 等待校正" : "模型翻译中" }
    var status: CaptionStatus = .waiting
    var processingSeconds: Double?
    var isProvisional = false
    var note: String?
    var replayStatus: ReplayStatus = .never
    var lastReplayAt: Date?

    var displaysOriginalAsPrimary: Bool {
        status == .originalOnly || (translated.isEmpty && status != .waiting && status != .translating)
    }

    mutating func finishUnconfirmed() {
        guard isProvisional else { return }
        partialTranslation = ""
        partialIsLocal = false
        isProvisional = false
        status = .unconfirmed
        note = "这段收音已结束，识别结果未定稿。"
    }

    init(id: UUID, original: String, targetLanguage: AppLanguage = .chinese, sourceLanguage: AppLanguage? = nil,
         speechTime: Date? = nil) {
        self.id = id
        self.original = original
        self.targetLanguage = targetLanguage
        self.sourceLanguage = sourceLanguage
        self.speechTime = speechTime
    }
}

/// Real output capability, including system mono mixing, gates one-ear playback.
struct OutputCapability: Equatable, Sendable {
    var channelCount: Int = 0
    var hasLeftRightLabels = false
    var systemMono = false
    var isHeadphones = false

    var supportsSingleEar: Bool {
        channelCount == 2 && hasLeftRightLabels && !systemMono && isHeadphones
    }

    func permits(_ side: OutputSide) -> Bool {
        isHeadphones && (side == .both || supportsSingleEar)
    }
}
