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
            catalog = saved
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
    func provider(for use: ModelUse) -> SummaryProvider { remote(for: use) == nil ? .apple : .custom }
    var provider: SummaryProvider { provider(for: .summary) }
    var connection: MeetingConnection { remote(for: .summary) ?? MeetingConnection() }

    func saveService(_ draft: SavedModelService, key: String) throws {
        let endpoint = try draft.config.endpoint()
        var service = draft
        service.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        service.config.baseURL = endpoint.absoluteString
        service.config.model = draft.config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !service.config.model.isEmpty else { throw PipelineError.message("请选择或填写默认模型 ID。") }
        let index = catalog.services.firstIndex { $0.id == draft.id }
        let old = index.map { catalog.services[$0] }
        let sameEndpoint = (try old?.config.endpoint()) == endpoint
        let slot = (sameEndpoint ? old?.config.credentialSlot : nil) ?? .profile(UUID())
        service.config.credentialSlot = slot
        if !sameEndpoint { service.legacyAliases = [] }
        service.models = service.options
        var next = catalog
        if let index { next.services[index] = service } else { next.services.append(service) }
        // A different URL is a new destination. Require each use to choose it explicitly.
        if let old, !sameEndpoint {
            next.choices = next.choices.filter { $0.value.serviceID != service.id }
            try next.retireKeys(of: old)
        }
        let encoded = try JSONEncoder().encode(next)
        if !key.isEmpty { try MeetingKeychain.write(key, to: endpoint, slot: slot) }
        // Do not remove the old address's credential until the new config is durable.
        defaults.set(encoded, forKey: Self.storage)
        catalog = next
        retryKeyRemoval()
    }

    func select(_ choice: ModelChoice?, for use: ModelUse) throws {
        var next = catalog
        if let choice {
            guard let index = next.services.firstIndex(where: { $0.id == choice.serviceID }) else {
                throw PipelineError.message("服务已被删除，请重新选择。")
            }
            if let id = choice.model, !next.services[index].models.contains(id) {
                guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PipelineError.message("模型 ID 不能为空。") }
                next.services[index].models.append(id)
            }
        }
        next.choices[use] = choice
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
        retryKeyRemoval()
    }

    func uses(_ id: UUID) -> [ModelUse] { ModelUse.allCases.filter { catalog.choices[$0]?.serviceID == id } }

    func removeKeys(of service: SavedModelService) throws {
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

