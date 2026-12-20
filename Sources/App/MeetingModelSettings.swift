import Security
import SwiftUI

@MainActor
final class MeetingModelPreferences: ObservableObject {
    @Published private(set) var catalog: ModelCatalog
    private let defaults: UserDefaults
    private static let storage = "models.sharedCatalog.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storage),
           let saved = try? JSONDecoder().decode(ModelCatalog.self, from: data) {
            // Older versions could leave a selected private model missing
            // from the picker after refreshing the provider's model list.
            var restored = saved
            for (index, service) in saved.services.enumerated() {
                restored.services[index].models = saved.refreshedModels(for: service.id, listed: service.models)
            }
            catalog = restored
            retryKeyRemoval()
            return
        }
        var imported = ModelCatalog()
        for use in ModelUse.allCases {
            guard let data = defaults.data(forKey: use.rawValue + ".connection"),
                  let config = try? JSONDecoder().decode(MeetingConnection.self, from: data) else { continue }
            let enabled = defaults.string(forKey: use.rawValue + ".provider") == SummaryProvider.custom.rawValue
            imported.importLegacy(config, use: use, enabled: enabled) { a, b, url in
                guard let first = try? MeetingKeychain.read(url, slot: a),
                      let second = try? MeetingKeychain.read(url, slot: b) else { return false }
                return first == second
            }
        }
        catalog = imported
        if let data = try? JSONEncoder().encode(imported) { defaults.set(data, forKey: Self.storage) }
    }

    func remote(for use: ModelUse) -> MeetingConnection? { catalog.connection(for: use) }
    var travelLocalOnly: Bool { catalog.travelLocalOnly == true }
    func setTravelLocalOnly(_ enabled: Bool) throws {
        var next = catalog
        next.travelLocalOnly = enabled ? true : nil
        try store(next)
    }
    func translationConnection(_ tool: TranslationTool) -> MeetingConnection? {
        catalog.profile(for: tool).connection
    }
    func instructions(for tool: TranslationTool) -> String { catalog.wording?[tool]?.instructions ?? "" }
    var automaticFallback: Bool { catalog.useAutomaticFallback ?? true }

    func setAutomaticFallback(_ value: Bool) throws {
        var next = catalog
        next.useAutomaticFallback = value
        try store(next)
    }

    func configure(_ tool: TranslationTool, route: TranslationModelRoute) throws {
        var next = catalog
        try next.assign(route, to: tool)
        try store(next)
    }

    func chooseModel(_ id: String, from provider: SavedModelService, for tool: TranslationTool) throws {
        guard let index = catalog.services.firstIndex(where: { $0.id == provider.id }),
              catalog.services[index].config == provider.config else {
            throw PipelineError.message("提供商已变更，请重新选择。")
        }
        let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MeetingConnection.validModelID(value) else {
            throw PipelineError.message("请输入有效的模型 ID。")
        }
        var next = catalog
        next.services[index].rememberIfUnlisted(value)
        try next.assign(.provider(ModelChoice(serviceID: provider.id, model: value)), to: tool)
        try store(next)
    }

    func configure(_ tool: TranslationTool, wording: TranslationWording) throws {
        var next = catalog
        var settings = next.wording ?? [:]
        settings[tool] = wording.normalized
        next.wording = settings
        try store(next)
    }

    private func store(_ next: ModelCatalog) throws {
        defaults.set(try JSONEncoder().encode(next), forKey: Self.storage)
        catalog = next
    }
    /// Extra AI actions follow the former minutes assignment, including an explicit opt-out.
    var assistant: MeetingConnection? { remote(for: .summary) }
    var dialogueAssistant: MeetingConnection? { assistant ?? translationConnection(.dialogue) }

    var assistantHint: String {
        if travelLocalOnly { return "旅行离线模式下 AI 已停用。" }
        return "请在模型中心添加提供商并设为默认，或为 AI 助手单独选模型。"
    }

    func saveService(_ draft: SavedModelService, key: String, useForAll: Bool = false,
                     makeDefault: Bool = false, tested: Bool = false) throws {
        if makeDefault && travelLocalOnly { throw PipelineError.message("旅行离线模式下只能保存提供商。") }
        let endpoint = try draft.config.endpoint()
        var service = draft
        service.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        service.config.baseURL = endpoint.absoluteString
        service.config.model = draft.config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MeetingConnection.validModelID(service.config.model) else {
            throw PipelineError.message("请填写有效的模型 ID，最多 256 个字符。")
        }
        let index = catalog.services.firstIndex { $0.id == draft.id }
        let old = index.map { catalog.services[$0] }
        let sameEndpoint = (try old?.config.endpoint()) == endpoint
        let slot = (sameEndpoint ? old?.config.credentialSlot : nil) ?? .profile(UUID())
        if ModelServicePreset.matching(service.config) != .custom, key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard sameEndpoint, !(try MeetingKeychain.read(endpoint, slot: slot)).isEmpty else {
                throw PipelineError.message("请先填写此站点的 API Key。")
            }
        }
        service.config.credentialSlot = slot
        if sameEndpoint {
            service.manualModels = old?.manualModels
            service.models = catalog.refreshedModels(for: service.id, listed: service.models)
        } else {
            service.legacyAliases = []
            if old != nil, let previous = service.manualModels {
                let privateIDs = Set(previous)
                service.models.removeAll { privateIDs.contains($0) }
            }
            service.manualModels = nil
        }
        if !service.models.contains(service.config.model),
           !(service.manualModels ?? []).contains(service.config.model) {
            service.manualModels = (service.manualModels ?? []) + [service.config.model]
        }
        service.models = service.options
        var next = catalog
        if let index { next.services[index] = service } else { next.services.append(service) }
        // A different URL is a new destination. Require each use to choose it explicitly.
        if let old, !sameEndpoint {
            next.disconnect(service.id)
            try next.retireKeys(of: old)
        }
        if makeDefault {
            guard old == nil || sameEndpoint else {
                throw PipelineError.message("服务地址已更改。请先保存，再选择默认模型。")
            }
            try next.changeDefault(ModelChoice(serviceID: service.id, model: nil))
        } else if useForAll {
            try next.select(ModelChoice(serviceID: service.id, model: nil), for: ModelUse.allCases)
        }
        let encoded = try JSONEncoder().encode(next)
        if !key.isEmpty { try MeetingKeychain.write(key, to: endpoint, slot: slot) }
        // Do not remove the old address's credential until the new config is durable.
        defaults.set(encoded, forKey: Self.storage)
        catalog = next
        if tested { verifiedServices.insert(service.id) }
        else if old?.config != service.config || !key.isEmpty { verifiedServices.remove(service.id) }
        retryKeyRemoval()
    }

    // Verification is only a result from this run, not a lasting health claim.
    @Published private(set) var verifiedServices: Set<UUID> = []

    func changeDefault(_ choice: ModelChoice?) throws {
        guard !travelLocalOnly else { throw PipelineError.message("请先关闭旅行离线模式。") }
        var next = catalog
        try next.changeDefault(choice)
        try store(next)
    }

    func followDefault(_ use: ModelUse) throws {
        var next = catalog
        next.followDefault(use)
        try store(next)
    }

    func select(_ choice: ModelChoice?, for use: ModelUse) throws {
        try select(choice, for: [use])
    }

    func selectForAll(_ choice: ModelChoice?) throws {
        try select(choice, for: ModelUse.allCases)
    }

    private func select(_ choice: ModelChoice?, for uses: [ModelUse]) throws {
        var next = catalog
        try next.select(choice, for: uses)
        defaults.set(try JSONEncoder().encode(next), forKey: Self.storage)
        catalog = next
    }

    func deleteService(_ service: SavedModelService) throws {
        guard let current = catalog.services.first(where: { $0.id == service.id }) else { return }
        var next = catalog
        next.remove(service.id)
        try next.retireKeys(of: current)
        let encoded = try JSONEncoder().encode(next)
        defaults.set(encoded, forKey: Self.storage)
        catalog = next
        verifiedServices.remove(service.id)
        retryKeyRemoval()
    }

    func uses(_ id: UUID) -> [ModelUse] { ModelUse.allCases.filter { catalog.choices[$0]?.serviceID == id } }

    func removeKeys(of service: SavedModelService) throws {
        verifiedServices.remove(service.id)
        let endpoint = try service.config.endpoint()
        for slot in service.legacyAliases { try MeetingKeychain.remove(endpoint, slot: slot) }
        if let slot = service.config.credentialSlot { try MeetingKeychain.remove(endpoint, slot: slot) }
    }

    func retryKeyRemoval() {
        guard !catalog.retiredKeys.isEmpty else { return }
        var next = catalog
        next.retiredKeys = catalog.retiredKeys.filter { item in
            do { try MeetingKeychain.remove(item.endpoint, slot: item.slot); return false }
            catch { return true }
        }
        if next.retiredKeys != catalog.retiredKeys, let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: Self.storage)
            catalog = next
        }
    }
}

enum MeetingKeychain {
    private static func query(_ address: URL, slot: ModelCredentialSlot) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: slot.service,
         kSecAttrAccount as String: address.absoluteString]
    }

    static func read(_ address: URL, slot: ModelCredentialSlot) throws -> String {
        var query = Self.query(address, slot: slot)
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = value as? Data, let key = String(data: data, encoding: .utf8)
        else { throw PipelineError.message("无法读取此服务的钥匙串凭据。请解锁设备后重试。") }
        return key
    }

    static func write(_ key: String, to address: URL, slot: ModelCredentialSlot) throws {
        var query = Self.query(address, slot: slot)
        let bytes = Data(key.utf8)
        let update = [kSecValueData as String: bytes] as CFDictionary
        var status = SecItemUpdate(query as CFDictionary, update)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = bytes
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PipelineError.message("API Key 未能保存到钥匙串。") }
    }

    static func remove(_ address: URL, slot: ModelCredentialSlot) throws {
        let status = SecItemDelete(query(address, slot: slot) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PipelineError.message("未能删除此服务的 API Key。") }
    }
}

