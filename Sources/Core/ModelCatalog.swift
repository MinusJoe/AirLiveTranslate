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

enum ModelCredentialSlot: Codable, Equatable, Sendable {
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

    var title: String { name.isEmpty ? ((try? config.endpoint().host) ?? config.baseURL) : name }
    var options: [String] { Set(models + [config.model]).filter { !$0.isEmpty }.sorted() }
}

struct ModelChoice: Codable, Equatable {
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

struct ModelCatalog: Codable, Equatable {
    var services: [SavedModelService] = []
    var choices: [ModelUse: ModelChoice] = [:]
    var retiredKeys: [ModelKeyLocation] = []

    var assignment: ModelAssignment {
        let first = choices[.summary]
        guard ModelUse.allCases.allSatisfy({ choices[$0] == first }) else { return .separate }
        return first.map(ModelAssignment.shared) ?? .local
    }

    func label(for choice: ModelChoice) -> String {
        guard let service = services.first(where: { $0.id == choice.serviceID }) else { return "提供商已移除" }
        return service.title + " · " + (choice.model ?? service.config.model)
    }

    mutating func select(_ choice: ModelChoice?, for uses: [ModelUse]) throws {
        var selected = choice
        if let choice {
            guard let index = services.firstIndex(where: { $0.id == choice.serviceID }) else {
                throw PipelineError.message("提供商已被删除，请重新选择。")
            }
            if let model = choice.model {
                let id = model.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty else { throw PipelineError.message("模型 ID 不能为空。") }
                if !services[index].models.contains(id) { services[index].models.append(id) }
                selected = ModelChoice(serviceID: choice.serviceID, model: id)
            }
        }
        for use in uses { choices[use] = selected }
    }

    func connection(for use: ModelUse) -> MeetingConnection? {
        guard let choice = choices[use], var config = services.first(where: { $0.id == choice.serviceID })?.config else { return nil }
        if let model = choice.model { config.model = model }
        return config
    }

    mutating func remove(_ id: UUID) {
        services.removeAll { $0.id == id }
        choices = choices.filter { $0.value.serviceID != id }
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
