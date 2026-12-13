import Foundation

/// Explicit overrides live beside the original three uses. Old catalogs have
/// neither overrides nor wording preferences, so tools follow live as before.
enum TranslationTool: String, CaseIterable, Codable, Identifiable, Sendable {
    case live, simultaneous, dialogue, text, image, document, media, liveCamera
    var id: String { rawValue }

    var title: String {
        switch self {
        case .live: "实时听译"
        case .simultaneous: "同声传译"
        case .dialogue: "面对面对话"
        case .text: "文字翻译"
        case .image: "图片与截图"
        case .document: "文档翻译"
        case .media: "音视频字幕"
        case .liveCamera: "实时相机"
        }
    }

    var rootUse: ModelUse? {
        switch self {
        case .live: .live
        case .dialogue: .dialogue
        default: nil
        }
    }

    var isDesk: Bool { rootUse == nil && self != .simultaneous }
}

enum TranslationModelRoute: Equatable, Codable, Sendable {
    case inherited
    case local
    case provider(ModelChoice)
}

enum TranslationStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard, literal, natural, business, conversational, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "标准"
        case .literal: "直译"
        case .natural: "自然"
        case .business: "商务"
        case .conversational: "口语"
        case .custom: "自定义"
        }
    }
}

struct TranslationWording: Equatable, Codable, Sendable {
    static let limit = 500
    var style: TranslationStyle = .standard
    var prompt = ""

    var normalized: Self {
        let safe = String(prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.limit))
        return Self(style: style == .custom && safe.isEmpty ? .standard : style, prompt: safe)
    }

    var instructions: String {
        switch normalized.style {
        case .standard: ""
        case .literal: "Translate closely and literally. Preserve the original structure where intelligible."
        case .natural: "Use idiomatic phrasing that a native speaker would naturally choose."
        case .business: "Use clear, courteous, professional phrasing suitable for business communication."
        case .conversational: "Use concise everyday spoken language. Match the speaker's politeness."
        case .custom: normalized.prompt
        }
    }
}

struct TranslationProfile: Hashable, Sendable {
    let connection: MeetingConnection?
    let instructions: String
    let automaticFallback: Bool

    /// Local listening needs no acknowledgement. An online start must still
    /// match the exact service and settings shown before preparing resources.
    func allowsStart(approved: Self?) -> Bool {
        if let approved { return self == approved }
        return connection == nil
    }
}

extension ModelCatalog {
    func route(for tool: TranslationTool) -> TranslationModelRoute {
        if let use = tool.rootUse {
            return choices[use].map(TranslationModelRoute.provider) ?? .local
        }
        return toolRoutes?[tool] ?? .inherited
    }

    func selectedModel(for tool: TranslationTool) -> ModelChoice? {
        switch route(for: tool) {
        case .inherited: choices[.live]
        case .local: nil
        case .provider(let choice): choice
        }
    }

    func resolve(_ choice: ModelChoice) -> MeetingConnection? {
        guard let service = services.first(where: { $0.id == choice.serviceID }) else { return nil }
        var connection = service.config
        if let model = choice.model { connection.model = model }
        return connection
    }

    func profile(for tool: TranslationTool, localOnly: Bool = false) -> TranslationProfile {
        let service = localOnly || travelLocalOnly == true ? nil : selectedModel(for: tool).flatMap { resolve($0) }
        return TranslationProfile(connection: service,
                                  instructions: service == nil ? "" : (wording?[tool]?.instructions ?? ""),
                                  automaticFallback: service != nil && (useAutomaticFallback ?? true))
    }

    mutating func assign(_ route: TranslationModelRoute, to tool: TranslationTool) throws {
        if case .provider(let choice) = route {
            guard let service = services.first(where: { $0.id == choice.serviceID }),
                  choice.model.map({ service.options.contains($0) }) ?? true else {
                throw PipelineError.message("服务或模型已变更，请重新选择。")
            }
        }
        if let root = tool.rootUse {
            switch route {
            case .provider(let choice): try select(choice, for: [root])
            case .local: try select(nil, for: [root])
            case .inherited: throw PipelineError.message("请直接选择本机或提供商。")
            }
        } else {
            var next = toolRoutes ?? [:]
            next[tool] = route == .inherited ? nil : route
            toolRoutes = next.isEmpty ? nil : next
        }
    }

    mutating func disconnect(_ id: UUID) {
        // Do not silently start sending private documents to the inherited
        // provider when the selected provider changes address or disappears.
        for (tool, value) in toolRoutes ?? [:] {
            if case .provider(let choice) = value, choice.serviceID == id { toolRoutes?[tool] = .local }
        }
        var state = sharedDefaults
        if state.choice?.serviceID == id { state.choice = nil }
        // Keep explicit overrides pinned locally when their service vanishes.
        choices = choices.filter { $0.value.serviceID != id }
        defaults = state
    }
}
