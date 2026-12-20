import XCTest
@testable import AirPodsTranslator

final class ModelCatalogTests: XCTestCase {
    private let config = MeetingConnection(baseURL: "https://test.invalid/v1/", model: "translator")

    func testUnifiedSelectionCanBeOverriddenAndReunifiedWithoutChangingProviders() throws {
        let a = SavedModelService(id: UUID(), name: "A", config: config, models: [])
        let b = SavedModelService(id: UUID(), name: "B", config: config, models: [])
        var catalog = ModelCatalog(services: [a, b])
        let shared = ModelChoice(serviceID: a.id, model: nil)
        XCTAssertEqual(catalog.assignment, .local)
        try catalog.select(shared, for: ModelUse.allCases)
        XCTAssertEqual(catalog.assignment, .shared(shared))
        try catalog.select(ModelChoice(serviceID: b.id, model: " fast "), for: [.live])
        XCTAssertEqual(catalog.assignment, .separate)
        XCTAssertEqual(catalog.choices[.summary], shared)
        XCTAssertEqual(catalog.choices[.dialogue], shared)
        XCTAssertEqual(catalog.connection(for: .live)?.model, "fast")
        XCTAssertEqual(catalog.services[1].models, ["fast"])
        let unchanged = catalog
        XCTAssertThrowsError(try catalog.select(ModelChoice(serviceID: UUID(), model: nil), for: ModelUse.allCases))
        XCTAssertThrowsError(try catalog.select(ModelChoice(serviceID: b.id, model: " "), for: ModelUse.allCases))
        XCTAssertEqual(catalog, unchanged)
        try catalog.select(nil, for: ModelUse.allCases)
        XCTAssertEqual(catalog.assignment, .local)
        XCTAssertEqual(catalog.services, unchanged.services)
    }

    func testLegacySharedAccountBecomesOneServiceWithBothModelChoices() throws {
        var catalog = ModelCatalog()
        catalog.importLegacy(config, use: .summary, enabled: true) { _, _, _ in true }
        var fast = config
        fast.model = "fast"
        catalog.importLegacy(fast, use: .dialogue, enabled: true) { _, _, _ in true }
        catalog.importLegacy(config, use: .live, enabled: false) { _, _, _ in true }
        XCTAssertEqual(catalog.services.count, 1)
        XCTAssertEqual(catalog.services[0].options, ["fast","translator"])
        XCTAssertEqual(catalog.services[0].legacyAliases, [.legacy(.dialogue), .legacy(.live)])
        XCTAssertEqual(catalog.connection(for: .summary)?.model, "translator")
        XCTAssertEqual(catalog.connection(for: .dialogue)?.model, "fast")
        XCTAssertEqual(catalog.connection(for: .dialogue)?.credentialSlot, .legacy(.summary))
        XCTAssertNil(catalog.connection(for: .live))
        let restored = try JSONDecoder().decode(ModelCatalog.self, from: JSONEncoder().encode(catalog))
        XCTAssertEqual(restored, catalog)
    }

    func testDifferentLegacyKeysAtSameURLNeverCoalesce() {
        var catalog = ModelCatalog()
        catalog.importLegacy(config, use: .live, enabled: true) { _, _, _ in false }
        catalog.importLegacy(config, use: .dialogue, enabled: true) { _, _, _ in false }
        XCTAssertEqual(catalog.services.count, 2)
        XCTAssertEqual(catalog.connection(for: .live)?.credentialSlot, .legacy(.live))
        XCTAssertEqual(catalog.connection(for: .dialogue)?.credentialSlot, .legacy(.dialogue))
        catalog.remove(catalog.services[0].id)
        XCTAssertNil(catalog.connection(for: .live))
        XCTAssertNotNil(catalog.connection(for: .dialogue))
    }

    func testSwitchingDefaultPreservesPinnedLocalAndProviderIncludingWhenTheyMatch() throws {
        let a = SavedModelService(id: UUID(), name: "A", config: config, models: ["fast"])
        let b = SavedModelService(id: UUID(), name: "B", config: config, models: [])
        let first = ModelChoice(serviceID: a.id, model: "fast")
        let second = ModelChoice(serviceID: b.id, model: nil)
        var catalog = ModelCatalog(services: [a, b])
        try catalog.changeDefault(first)
        try catalog.assign(.local, to: .simultaneous)
        try catalog.assign(.provider(first), to: .document)
        try catalog.select(first, for: [.summary])
        try catalog.select(nil, for: [.dialogue])
        try catalog.changeDefault(nil)
        let data = try JSONEncoder().encode(catalog)
        var restored = try JSONDecoder().decode(ModelCatalog.self, from: data)
        try restored.changeDefault(second)
        XCTAssertEqual(restored.overrideCount, 4)
        XCTAssertEqual(restored.selectedModel(for: .live), second)
        XCTAssertEqual(restored.selectedModel(for: .image), second)
        XCTAssertNil(restored.selectedModel(for: .simultaneous))
        XCTAssertNil(restored.selectedModel(for: .dialogue))
        XCTAssertEqual(restored.choices[.summary], first)
        XCTAssertEqual(restored.selectedModel(for: .document), first)
        restored.followDefault(.summary)
        try restored.assign(.inherited, to: .document)
        XCTAssertEqual(restored.overrideCount, 2)
        XCTAssertEqual(restored.choices[.summary], second)
        XCTAssertEqual(restored.selectedModel(for: .document), second)
        try restored.select(second, for: ModelUse.allCases)
        XCTAssertEqual(restored.overrideCount, 0)
        XCTAssertEqual(restored.assignment, .shared(second))
    }

    func testOldCatalogRetainsLocalDestinationsAndUserCanRestoreDefault() throws {
        let a = SavedModelService(id: UUID(), name: "A", config: config, models: [])
        let b = SavedModelService(id: UUID(), name: "B", config: config, models: [])
        let old = ModelChoice(serviceID: a.id, model: nil)
        let replacement = ModelChoice(serviceID: b.id, model: nil)
        let legacy = ModelCatalog(services: [a, b], choices: [.live: old, .summary: old])
        let bytes = try JSONEncoder().encode(legacy)
        var catalog = try JSONDecoder().decode(ModelCatalog.self, from: bytes)
        XCTAssertNil(catalog.defaults)
        XCTAssertEqual(catalog.sharedDefaults.choice, old)
        try catalog.changeDefault(replacement)
        XCTAssertNil(catalog.selectedModel(for: .dialogue))
        XCTAssertEqual(catalog.choices[.summary], replacement)
        catalog.followDefault(.dialogue)
        XCTAssertEqual(catalog.selectedModel(for: .dialogue), replacement)
        try catalog.assign(.provider(old), to: .dialogue)
        try catalog.assign(.provider(old), to: .image)
        catalog.remove(a.id)
        try catalog.changeDefault(replacement)
        XCTAssertNil(catalog.selectedModel(for: .dialogue))
        XCTAssertNil(catalog.selectedModel(for: .image))
        XCTAssertEqual(catalog.sharedDefaults.choice, replacement)
        catalog.remove(b.id)
        XCTAssertNil(catalog.sharedDefaults.choice)
    }

    func testDefaultSelectionRetainedDuringListRefreshAndInvalidChoiceIsAtomic() throws {
        let provider = SavedModelService(id: UUID(), name: "A", config: config, models: ["private-id"])
        let pinned = ModelChoice(serviceID: provider.id, model: "private-id")
        var catalog = ModelCatalog(services: [provider])
        try catalog.changeDefault(pinned)
        for use in ModelUse.allCases { try catalog.select(nil, for: [use]) }
        XCTAssertTrue(catalog.refreshedModels(for: provider.id, listed: []).contains("private-id"))
        let unchanged = catalog
        XCTAssertThrowsError(try catalog.changeDefault(ModelChoice(serviceID: UUID(), model: nil)))
        XCTAssertThrowsError(try catalog.changeDefault(ModelChoice(serviceID: provider.id, model: "a\nb")))
        XCTAssertEqual(catalog, unchanged)
    }
}
