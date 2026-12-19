import Foundation
import XCTest
@testable import AirPodsTranslator

final class TranslationConfigurationTests: XCTestCase {
    func testOnlyAnOnlineStartNeedsMatchingServiceConfirmation() {
        let local = TranslationProfile(connection: nil, instructions: "", automaticFallback: false)
        let service = MeetingConnection(baseURL: "https://example.invalid/v1", model: "fast")
        let online = TranslationProfile(connection: service, instructions: "Formal", automaticFallback: true)
        let revised = TranslationProfile(connection: service, instructions: "Casual", automaticFallback: true)
        XCTAssertTrue(local.allowsStart(approved: nil))
        XCTAssertTrue(local.allowsStart(approved: local))
        XCTAssertFalse(online.allowsStart(approved: nil))
        XCTAssertFalse(online.allowsStart(approved: local))
        XCTAssertFalse(revised.allowsStart(approved: online))
        XCTAssertTrue(online.allowsStart(approved: online))
    }

    private func makeCatalog() -> (ModelCatalog, ModelChoice, ModelChoice) {
        let a = UUID(), b = UUID()
        let first = SavedModelService(
            id: a, name: "Quick", config: MeetingConnection(baseURL: "https://one.invalid/v1", model: "fast",
                                                          credentialSlot: .profile(a)), models: ["fast", "large"])
        let second = SavedModelService(
            id: b, name: "Documents", config: MeetingConnection(baseURL: "https://two.invalid/v1", model: "fast",
                                                               credentialSlot: .profile(b)), models: ["fast"])
        return (ModelCatalog(services: [first, second]), ModelChoice(serviceID: a, model: nil),
                ModelChoice(serviceID: b, model: nil))
    }

    func testCatalogWithoutNewKeysKeepsLiveInheritanceAndOriginalDialogue() throws {
        var (catalog, fast, _) = makeCatalog()
        try catalog.select(fast, for: [.live])
        let bytes = try JSONEncoder().encode(catalog)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertNil(json["toolRoutes"])
        XCTAssertNil(json["wording"])
        let restored = try JSONDecoder().decode(ModelCatalog.self, from: bytes)
        for tool in TranslationTool.allCases where tool.rootUse == nil {
            XCTAssertEqual(restored.route(for: tool), .inherited)
            XCTAssertEqual(restored.profile(for: tool).connection?.model, "fast")
        }
        XCTAssertNil(restored.profile(for: .dialogue).connection)
        XCTAssertNil(restored.connection(for: .summary))
    }

    func testIndependentRoutingPersistsAndLocalOnlyWins() throws {
        var (catalog, fast, other) = makeCatalog()
        try catalog.select(fast, for: ModelUse.allCases)
        try catalog.assign(.local, to: .image)
        try catalog.assign(.provider(other), to: .document)
        try catalog.assign(.provider(ModelChoice(serviceID: fast.serviceID, model: "large")), to: .simultaneous)
        catalog.wording = [.document: TranslationWording(style: .business)]
        let restored = try JSONDecoder().decode(ModelCatalog.self, from: JSONEncoder().encode(catalog))
        XCTAssertEqual(restored.assignment, .separate)
        XCTAssertEqual(restored.profile(for: .simultaneous).connection?.model, "large")
        XCTAssertEqual(restored.profile(for: .live).connection?.model, "fast")
        XCTAssertEqual(restored.profile(for: .document).connection?.credentialSlot, .profile(other.serviceID))
        XCTAssertFalse(restored.profile(for: .document).instructions.isEmpty)
        XCTAssertTrue(restored.profile(for: .media).instructions.isEmpty)
        XCTAssertNil(restored.profile(for: .image).connection)
        let restricted = restored.profile(for: .document, localOnly: true)
        XCTAssertNil(restricted.connection)
        XCTAssertTrue(restricted.instructions.isEmpty)
        XCTAssertFalse(restricted.automaticFallback)
        XCTAssertTrue(restored.profile(for: .document).automaticFallback)
    }

    func testDeletionNeverRedirectsExplicitDestinationsToInheritedProvider() throws {
        var (catalog, fast, other) = makeCatalog()
        try catalog.select(fast, for: [.live])
        try catalog.assign(.provider(other), to: .liveCamera)
        catalog.remove(other.serviceID)
        XCTAssertEqual(catalog.route(for: .liveCamera), .local)
        XCTAssertNil(catalog.profile(for: .liveCamera).connection)
        XCTAssertNotNil(catalog.profile(for: .media).connection)
        XCTAssertThrowsError(try catalog.assign(.provider(other), to: .text))
        XCTAssertThrowsError(try catalog.assign(.inherited, to: .dialogue))
        try catalog.select(fast, for: ModelUse.allCases)
        XCTAssertEqual(catalog.assignment, .shared(fast))
        XCTAssertEqual(catalog.route(for: .liveCamera), .inherited)
        try catalog.select(nil, for: ModelUse.allCases)
        XCTAssertTrue(TranslationTool.allCases.allSatisfy { catalog.profile(for: $0).connection == nil })
    }

    func testWordingDoesNotSendAnInactiveCustomPrompt() {
        let line = String(repeating: "旅", count: 550)
        XCTAssertEqual(TranslationWording(style: .custom, prompt: " \n ").normalized.style, .standard)
        XCTAssertEqual(TranslationWording(style: .custom, prompt: line).instructions.count, TranslationWording.limit)
        for style in TranslationStyle.allCases where style != .custom {
            XCTAssertFalse(TranslationWording(style: style, prompt: "SECRET").instructions.contains("SECRET"))
        }
    }

    func testRefreshRetainsManualAndPinnedModelsOnlyForTheSameProvider() throws {
        var (catalog, first, second) = makeCatalog()
        let privateID = "tenant/private-zh"
        catalog.services[0].rememberIfUnlisted(privateID)
        try catalog.assign(.provider(ModelChoice(serviceID: first.serviceID, model: "large")), to: .document)
        try catalog.select(ModelChoice(serviceID: first.serviceID, model: "fast"), for: [.summary])
        catalog.services[0].models.append("provider-removed")
        var restored = try JSONDecoder().decode(ModelCatalog.self, from: JSONEncoder().encode(catalog))
        let refreshed = restored.refreshedModels(for: first.serviceID, listed: ["new", "new"])
        XCTAssertEqual(refreshed, ["fast", "large", "new", privateID])
        XCTAssertEqual(restored.refreshedModels(for: second.serviceID, listed: ["fast"]), ["fast"])
        restored.services[0].models = refreshed
        XCTAssertEqual(restored.profile(for: .document).connection?.model, "large")
        XCTAssertTrue(ComparisonTarget.candidates(in: restored).contains { $0.connection?.model == privateID })
    }

    func testComparisonUsesOnlyExplicitConnectionsAndRejectsChangesBeforeStart() throws {
        var (catalog, _, _) = makeCatalog()
        let options = ComparisonTarget.candidates(in: catalog)
        XCTAssertEqual(options.count, 4)
        var selected = TranslationComparison()
        XCTAssertFalse(selected.validate(catalog: catalog, localOnly: false))
        selected.toggle(options[1])
        selected.toggle(options[2])
        selected.toggle(options[3])
        XCTAssertEqual(selected.targets, Array(options.prefix(3)))
        XCTAssertTrue(selected.validate(catalog: catalog, localOnly: false))
        XCTAssertFalse(selected.validate(catalog: catalog, localOnly: true))
        catalog.services[0].config.baseURL = "https://new.invalid/v1"
        XCTAssertFalse(selected.validate(catalog: catalog, localOnly: false))
        XCTAssertNil(ComparedText.draft("draft").exportable)
        XCTAssertNil(ComparedText.failure("error").exportable)
        XCTAssertNil(ComparedText.complete(" ").exportable)
        XCTAssertEqual(ComparedText.complete("Ready").exportable, "Ready")
    }

    func testDualTextTargetsOnlyAppleAndTheSelectedTextModel() throws {
        var (catalog, first, second) = makeCatalog()
        XCTAssertNil(TranslationComparison.textPair(in: catalog, localOnly: false))
        try catalog.changeDefault(second)
        try catalog.assign(.provider(ModelChoice(serviceID: first.serviceID, model: "large")), to: .text)
        let dual = try XCTUnwrap(TranslationComparison.textPair(in: catalog, localOnly: false))
        XCTAssertEqual(dual.targets.count, 2)
        XCTAssertEqual(dual.targets.first, .local)
        XCTAssertEqual(dual.targets.last?.connection?.model, "large")
        XCTAssertEqual(dual.targets.last?.connection?.credentialSlot, .profile(first.serviceID))
        XCTAssertTrue(dual.validate(catalog: catalog, localOnly: false))
        XCTAssertNil(TranslationComparison.textPair(in: catalog, localOnly: true))
        catalog.travelLocalOnly = true
        XCTAssertNil(TranslationComparison.textPair(in: catalog, localOnly: false))
        XCTAssertFalse(dual.validate(catalog: catalog, localOnly: false))
        catalog.travelLocalOnly = nil
        try catalog.assign(.local, to: .text)
        XCTAssertNil(TranslationComparison.textPair(in: catalog, localOnly: false))
        try catalog.assign(.inherited, to: .text)
        XCTAssertEqual(TranslationComparison.textPair(in: catalog, localOnly: false)?.targets.last?.connection?.credentialSlot,
                       .profile(second.serviceID))
    }

    func testDocumentCachesDoNotMixModelsForTheSameLanguage() throws {
        var (catalog, first, second) = makeCatalog()
        try catalog.assign(.provider(first), to: .document)
        let a = VisualTranslationMemory.Direction(source: .english, target: .chinese, profile: catalog.profile(for: .document))
        try catalog.assign(.provider(second), to: .document)
        let b = VisualTranslationMemory.Direction(source: .english, target: .chinese, profile: catalog.profile(for: .document))
        var memory = VisualTranslationMemory()
        XCTAssertNil(memory.switchFrom(a, to: b, blocks: [], partial: (id: 1, pieces: ["A"])))
        XCTAssertEqual(memory.switchFrom(b, to: a, blocks: [], partial: nil)?.partial?.pieces, ["A"])
    }

    #if os(iOS)
    @MainActor
    func testToolLocalOnlyDoesNotChangeSavedProvidersOrSimultaneousMode() throws {
        let suite = "desk-local-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (catalog, first, _) = makeCatalog()
        let listener = TranslationViewModel(defaults: defaults)
        try listener.modelPreferences.saveService(catalog.services[0], key: "", useForAll: true)
        listener.selectTiming(.clause)
        listener.selectTranslationMode(.local)
        let workspace = TranslationWorkspace(listener: listener, defaults: defaults)
        workspace.preferLocal = true
        try listener.modelPreferences.configure(.simultaneous, route: .provider(first))
        for tool in TranslationTool.allCases where tool.isDesk {
            XCTAssertNil(workspace.profile(for: tool).connection)
            XCTAssertNotNil(listener.modelPreferences.catalog.profile(for: tool).connection)
        }
        XCTAssertNil(listener.liveConnection)
        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(restored.translationMode, .local)
        XCTAssertNil(restored.liveConnection)
        let desk = TranslationWorkspace(listener: restored, defaults: defaults)
        XCTAssertTrue(desk.preferLocal)
        desk.preferLocal = false
        XCTAssertEqual(desk.connection?.model, "fast")
        XCTAssertNil(restored.liveConnection)
    }

    @MainActor
    func testDualTextClearsOldOutputAndCannotAdoptAfterAnEdit() throws {
        let suite = "dual-text-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "desk.saveHistory")
        let workspace = TranslationWorkspace(listener: TranslationViewModel(defaults: defaults), defaults: defaults)
        workspace.source = .english
        workspace.target = .chinese
        workspace.input = "Example"
        workspace.useComparison("旧结果", original: "Example", from: .english, to: .chinese, label: "fixture")
        let request = try XCTUnwrap(workspace.prepareDualText())
        XCTAssertTrue(workspace.result.isEmpty)
        XCTAssertNil(workspace.disclosure)
        workspace.input = "New input"
        workspace.useComparison("过期结果", original: request.text, from: request.from, to: request.to, label: "fixture")
        XCTAssertTrue(workspace.result.isEmpty)
        workspace.input = String(repeating: "a", count: 4001)
        XCTAssertNil(workspace.prepareDualText())
        XCTAssertFalse(workspace.notice.isEmpty)
    }

    @MainActor
    func testPreviousBackTranslationDisappearsBeforeTheNextRequestOrCancellation() async throws {
        let suite = "back-translation-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "desk.saveHistory")
        let workspace = TranslationWorkspace(listener: TranslationViewModel(defaults: defaults), defaults: defaults)
        // Equal languages exercise the normal result lifecycle without a model or a language pack.
        workspace.source = .english
        workspace.target = .english
        workspace.input = "Example"
        workspace.useComparison("Previous", original: "Example", from: .english, to: .english, label: "Fixture")
        workspace.runText(reverse: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while workspace.working && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(workspace.back, "Previous")
        workspace.runText(reverse: true)
        XCTAssertTrue(workspace.back.isEmpty)
        workspace.cancelText()
        XCTAssertTrue(workspace.back.isEmpty)
        XCTAssertEqual(workspace.result, "Previous")
    }

    @MainActor
    func testManualModelDoesNotChangeTheDefaultOrFollowAnEditedEndpoint() throws {
        let suite = "manual-model-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = MeetingModelPreferences(defaults: defaults)
        let (catalog, fast, _) = makeCatalog()
        try settings.saveService(catalog.services[0], key: "")
        try settings.select(fast, for: .live)
        let saved = try XCTUnwrap(settings.catalog.services.first)
        try settings.chooseModel("  custom-zh  ", from: saved, for: .document)
        XCTAssertEqual(settings.translationConnection(.document)?.model, "custom-zh")
        XCTAssertEqual(settings.translationConnection(.live)?.model, "fast")
        XCTAssertEqual(settings.translationConnection(.text)?.model, "fast")
        XCTAssertEqual(settings.translationConnection(.document)?.credentialSlot, saved.config.credentialSlot)
        var stale = saved
        stale.config.baseURL = "https://other.invalid/v1"
        XCTAssertThrowsError(try settings.chooseModel("different", from: stale, for: .document))
        XCTAssertThrowsError(try settings.chooseModel("bad\nname", from: saved, for: .document))
        XCTAssertEqual(settings.translationConnection(.document)?.model, "custom-zh")
        var refreshed = try XCTUnwrap(settings.catalog.services.first)
        refreshed.models = ["fast"]
        try settings.saveService(refreshed, key: "")
        let restored = MeetingModelPreferences(defaults: defaults)
        XCTAssertEqual(restored.translationConnection(.document)?.model, "custom-zh")
        XCTAssertTrue(ComparisonTarget.candidates(in: restored.catalog).contains { $0.connection?.model == "custom-zh" })
        try restored.configure(.document, route: .local)
        try restored.saveService(refreshed, key: "")
        XCTAssertTrue(restored.catalog.services[0].options.contains("custom-zh"))
    }

    @MainActor
    func testOlderCatalogWithMissingSelectionRestoresItToThePicker() throws {
        let suite = "missing-model-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var (catalog, first, _) = makeCatalog()
        let selected = ModelChoice(serviceID: first.serviceID, model: "large")
        try catalog.assign(.provider(selected), to: .text)
        catalog.services[0].models = ["fast"]
        defaults.set(try JSONEncoder().encode(catalog), forKey: "models.sharedCatalog.v1")
        let restored = MeetingModelPreferences(defaults: defaults)
        XCTAssertEqual(restored.catalog.route(for: .text), .provider(selected))
        XCTAssertTrue(restored.catalog.services[0].options.contains("large"))
    }

    @MainActor
    func testConnectionAndFallbackChoicesSurviveRelaunchWithoutChangingOtherUses() throws {
        let suite = "model-routing-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = MeetingModelPreferences(defaults: defaults)
        let (catalog, first, second) = makeCatalog()
        for service in catalog.services { try settings.saveService(service, key: "") }
        try settings.select(first, for: .live)
        try settings.configure(.simultaneous, route: .provider(second))
        try settings.configure(.text, wording: TranslationWording(style: .custom, prompt: "Keep names."))
        try settings.setAutomaticFallback(false)
        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(restored.translationTool, .live)
        XCTAssertEqual(restored.liveConnection?.baseURL, "https://one.invalid/v1")
        restored.selectTiming(.sentence)
        XCTAssertEqual(restored.liveConnection?.baseURL, "https://one.invalid/v1")
        restored.selectTranslationMode(.local)
        XCTAssertNil(restored.liveConnection)
        restored.selectTiming(.clause)
        XCTAssertNil(restored.liveConnection)
        let fresh = TranslationViewModel(defaults: defaults)
        XCTAssertNil(fresh.liveConnection)
        fresh.selectTranslationMode(.provider)
        XCTAssertEqual(fresh.liveConnection?.baseURL, "https://one.invalid/v1")
        XCTAssertEqual(fresh.modelPreferences.translationConnection(.simultaneous)?.baseURL, "https://two.invalid/v1")
        XCTAssertEqual(restored.modelPreferences.instructions(for: .text), "Keep names.")
        XCTAssertFalse(restored.modelPreferences.automaticFallback)
        XCTAssertNil(restored.modelPreferences.remote(for: .dialogue))
    }
    #endif
}
