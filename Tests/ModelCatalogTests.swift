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
}
