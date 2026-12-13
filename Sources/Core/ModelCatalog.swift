import Foundation

enum SummaryProvider: String, CaseIterable { case apple = "Apple 智能", custom = "自定义服务" }

enum ModelUse: String, Codable, CaseIterable, Identifiable, Sendable {
    case summary = "minutes", live, dialogue
    var id: Self { self }
    var title: String {
        switch self { case .summary: return "会议总结"; case .live: return "实时听译"; case .dialogue: return "面对面对话" }
    }
    var localLabel: String { self == .summary ? "Apple 智能" : "Apple 本机翻译" }
}

enum ModelCredentialSlot: Codable, Hashable, Sendable {
    case profile(UUID), legacy(ModelUse)
    var service: String {
        switch self {
        case .profile(let id): return "AirLive.ModelProfile." + id.uuidString
        case .legacy(.summary): return "AirLiveTranslate.MeetingAI"
        case .legacy(let use): return "AirLiveTranslate.TextModel." + use.rawValue
        }
    }
}

struct SavedModelService: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var config: MeetingConnection
    var models: [String]
    var legacyAliases: [ModelCredentialSlot] = []
    // Older catalogs contain only the provider's last list and active choices.
    // New manually entered IDs also survive later switches to another model.
    var manualModels: [String]?

    var title: String { name.isEmpty ? ((try? config.endpoint().host) ?? config.baseURL) : name }
    var options: [String] { Set(models + (manualModels ?? []) + [config.model]).filter { !$0.isEmpty }.sorted() }

    mutating func rememberIfUnlisted(_ id: String) {
        guard !options.contains(id) else { return }
        manualModels = (manualModels ?? []) + [id]
        models.append(id)
    }
}

struct ModelChoice: Codable, Hashable, Sendable {
    let serviceID: UUID
    let model: String?  // nil follows the service's default model
}

enum ModelAssignment: Equatable {
    case local, shared(ModelChoice), separate
}

struct ModelKeyLocation: Codable, Equatable {
    let endpoint: URL
    let slot: ModelCredentialSlot
}

/// Keep the resolved choices for existing readers. A nil choice means local,
/// while membership in overrides distinguishes pinned-local from following.
struct ModelDefaults: Codable, Equatable {
    var choice: ModelChoice?
    var overrides: Set<ModelUse> = []
}

struct ModelCatalog: Codable, Equatable {
    var services: [SavedModelService] = []
    var choices: [ModelUse: ModelChoice] = [:]
    var retiredKeys: [ModelKeyLocation] = []
    var toolRoutes: [TranslationTool: TranslationModelRoute]?
    var wording: [TranslationTool: TranslationWording]?
    var useAutomaticFallback: Bool?
    var travelLocalOnly: Bool?
    var defaults: ModelDefaults?

    /// Earlier catalogs only persisted the effective uses. Preserve their
    /// destinations, including local-only uses, without sending anything.
    var sharedDefaults: ModelDefaults {
        if let defaults { return defaults }
        let baseline = choices[.live]
        let independent = ModelUse.allCases.filter { choices[$0] != baseline }
        return ModelDefaults(choice: baseline, overrides: Set(independent))
    }

    var overrideCount: Int { sharedDefaults.overrides.count + (toolRoutes?.count ?? 0) }

    func followsDefault(_ use: ModelUse) -> Bool { !sharedDefaults.overrides.contains(use) }

    mutating func changeDefault(_ choice: ModelChoice?) throws {
        var state = sharedDefaults
        state.choice = try normalized(choice)
        for use in ModelUse.allCases where !state.overrides.contains(use) {
            choices[use] = state.choice
        }
        defaults = state
    }

    mutating func followDefault(_ use: ModelUse) {
        var state = sharedDefaults
        state.overrides.remove(use)
        choices[use] = state.choice
        defaults = state
    }

    var assignment: ModelAssignment {
        guard toolRoutes?.isEmpty != false else { return .separate }
        let first = choices[.summary]
        guard ModelUse.allCases.allSatisfy({ choices[$0] == first }) else { return .separate }
        return first.map(ModelAssignment.shared) ?? .local
    }

    func label(for choice: ModelChoice) -> String {
        guard let service = services.first(where: { $0.id == choice.serviceID }) else { return "提供商已移除" }
        return service.title + " · " + (choice.model ?? service.config.model)
    }

    /// Merge only the same provider's manual and pinned choices, never the
    /// whole previous discovery response. Providers may omit private models.
    func refreshedModels(for id: UUID, listed: [String]) -> [String] {
        let known = services.first { $0.id == id }?.manualModels ?? []
        var retained = Set(listed + known)
        if let choice = sharedDefaults.choice, choice.serviceID == id, let model = choice.model {
            retained.insert(model)
        }
        for choice in choices.values where choice.serviceID == id {
            if let model = choice.model { retained.insert(model) }
        }
        for route in (toolRoutes ?? [:]).values {
            if case .provider(let choice) = route, choice.serviceID == id, let model = choice.model {
                retained.insert(model)
            }
        }
        return retained.filter { !$0.isEmpty }.sorted()
    }

    private mutating func normalized(_ choice: ModelChoice?) throws -> ModelChoice? {
        var selected = choice
        if let choice {
            guard let index = services.firstIndex(where: { $0.id == choice.serviceID }) else {
                throw PipelineError.message("提供商已被删除，请重新选择。")
            }
            if let model = choice.model {
                let id = model.trimmingCharacters(in: .whitespacesAndNewlines)
                guard MeetingConnection.validModelID(id) else { throw PipelineError.message("请输入有效的模型 ID。") }
                services[index].rememberIfUnlisted(id)
                selected = ModelChoice(serviceID: choice.serviceID, model: id)
            }
        }
        return selected
    }

    mutating func select(_ choice: ModelChoice?, for uses: [ModelUse]) throws {
        let selected = try normalized(choice)
        var state = sharedDefaults
        for use in uses { choices[use] = selected }
        if Set(uses) == Set(ModelUse.allCases) {
            state = ModelDefaults(choice: selected)
            toolRoutes = nil
        } else {
            state.overrides.formUnion(uses)
        }
        defaults = state
    }

    func connection(for use: ModelUse) -> MeetingConnection? {
        guard travelLocalOnly != true else { return nil }
        guard let choice = choices[use], var config = services.first(where: { $0.id == choice.serviceID })?.config else { return nil }
        if let model = choice.model { config.model = model }
        return config
    }

    mutating func remove(_ id: UUID) {
        services.removeAll { $0.id == id }
        disconnect(id)
    }

    mutating func retireKeys(of service: SavedModelService) throws {
        let endpoint = try service.config.endpoint()
        for slot in service.legacyAliases + [service.config.credentialSlot].compactMap({ $0 }) {
            let key = ModelKeyLocation(endpoint: endpoint, slot: slot)
            if !retiredKeys.contains(key) { retiredKeys.append(key) }
        }
    }

    /// Adopt the original keychain slot. Only combine legacy accounts when the
    /// endpoint, protocol, effort and credentials agree. A locked keychain may
    /// leave two separate profiles; each still resolves to its original key.
    mutating func importLegacy(_ original: MeetingConnection, use: ModelUse, enabled: Bool,
                               sameKey: (ModelCredentialSlot, ModelCredentialSlot, URL) -> Bool) {
        guard let endpoint = try? original.endpoint() else { return }
        let model = original.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return }
        let slot = ModelCredentialSlot.legacy(use)
        let index: Int
        if let existing = services.firstIndex(where: {
            guard let key = $0.config.credentialSlot else { return false }
            return (try? $0.config.endpoint()) == endpoint && $0.config.api == original.api &&
                $0.config.effort == original.effort && sameKey(key, slot, endpoint)
        }) {
            index = existing
            if !services[index].models.contains(model) { services[index].models.append(model) }
            if slot != services[index].config.credentialSlot && !services[index].legacyAliases.contains(slot) {
                services[index].legacyAliases.append(slot)
            }
        } else {
            var config = original
            config.baseURL = endpoint.absoluteString
            config.model = model
            config.credentialSlot = slot
            index = services.count
            let title = (endpoint.host ?? "自定义服务") + " · " + use.title
            services.append(SavedModelService(id: UUID(), name: title, config: config, models: [model]))
        }
        if enabled {
            let service = services[index]
            choices[use] = ModelChoice(serviceID: service.id, model: model == service.config.model ? nil : model)
        }
    }
}
