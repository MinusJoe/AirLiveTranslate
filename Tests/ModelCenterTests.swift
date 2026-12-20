#if os(iOS)
import XCTest
@testable import AirPodsTranslator

final class ModelCenterTests: XCTestCase {
    func testVoiceDetectionIsVisibleAndNeverARequiredLanguageDownload() {
        XCTAssertTrue(ModelResource.silero.title.contains("Silero"))
        XCTAssertNotNil(ModelResource.silero.verificationKey)
        XCTAssertFalse(ModelResource.live(variant: .englishUS, target: .chinese,
                                          localTranslation: true).contains(.silero))
    }

    @MainActor
    func testAssistantUsesSavedDefaultButHonorsOfflineAndExplicitOptOut() throws {
        let suite = "DuoWave.assistant." + UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        let prefs = MeetingModelPreferences(defaults: storage)
        let service = SavedModelService(id: UUID(), name: "Mock",
            config: MeetingConnection(baseURL: "https://fixture.invalid/v1", model: "standard", api: .chat),
            models: ["standard", "small"])
        try prefs.saveService(service, key: "")
        XCTAssertNil(prefs.assistant)
        XCTAssertNil(prefs.translationConnection(.image))
        let choice = ModelChoice(serviceID: service.id, model: nil)
        try prefs.changeDefault(choice)
        XCTAssertEqual(prefs.assistant?.model, "standard")
        XCTAssertEqual(prefs.assistant?.credentialSlot, prefs.translationConnection(.image)?.credentialSlot)
        try prefs.setTravelLocalOnly(true)
        XCTAssertNil(prefs.assistant)
        XCTAssertNil(prefs.translationConnection(.image))
        XCTAssertThrowsError(try prefs.changeDefault(choice))
        try prefs.setTravelLocalOnly(false)
        XCTAssertEqual(prefs.assistant?.model, "standard")
        try prefs.select(nil, for: ModelUse.summary)
        try prefs.changeDefault(ModelChoice(serviceID: service.id, model: "small"))
        let restored = MeetingModelPreferences(defaults: storage)
        XCTAssertNil(restored.assistant)
        XCTAssertEqual(restored.translationConnection(.image)?.model, "small")
        try restored.followDefault(.summary)
        XCTAssertEqual(restored.assistant?.model, "small")
    }

    @MainActor
    func testNewPresetRequiresKeyAndLegacyConciseSettingDoesNotSendOnline() throws {
        let suite = "DuoWave.preset." + UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        storage.set(SimultaneousPlayback.concise.rawValue, forKey: "live.simultaneousPlayback")
        let model = TranslationViewModel(defaults: storage)
        XCTAssertNil(model.permittedBriefingService)
        for preset in [ModelServicePreset.deepSeek, .kimi, .international] {
            let draft = SavedModelService(id: UUID(), name: preset.rawValue, config: preset.configuration,
                                          models: preset.suggestedModels)
            XCTAssertThrowsError(try model.modelPreferences.saveService(draft, key: "", makeDefault: true))
        }
        XCTAssertTrue(model.modelPreferences.catalog.services.isEmpty)
    }

    func testStartupListsOnlyModelsUsedByEachMode() {
        XCTAssertEqual(ModelResource.live(variant: .englishUK, target: .chinese, localTranslation: true),
                       [.speech(.englishUK), .translation(.english, .chinese)])
        XCTAssertEqual(ModelResource.live(variant: .englishUK, target: .chinese, localTranslation: false), [.speech(.englishUK)])
        XCTAssertEqual(ModelResource.dialogue(partner: .japanese, enrollment: true, localTranslation: true), [.speakers])
        XCTAssertEqual(ModelResource.dialogue(partner: .japanese, enrollment: false, localTranslation: false), [.speakers, .multilingual])
        XCTAssertEqual(ModelResource.dialogue(partner: .japanese, enrollment: false, localTranslation: true),
                       [.translation(.chinese, .japanese), .translation(.japanese, .chinese), .speakers, .multilingual])
    }

    func testAutomaticModeSharesOneModelAndDoesNotInstallAllLanguagePairs() throws {
        for local in [false, true] {
            XCTAssertEqual(ModelResource.live(variant: .englishUS, target: .chinese, localTranslation: local, automatic: true), [.worldSpeech])
            XCTAssertEqual(ModelResource.dialogue(partner: .english, enrollment: false, localTranslation: local, automatic: true), [.speakers, .worldSpeech])
        }
        let spanish = try XCTUnwrap(AppLanguage(rawValue: "es"))
        XCTAssertEqual(ModelResource.dialogue(partner: spanish, enrollment: false, localTranslation: true),
                       [.translation(.chinese, spanish), .translation(spanish, .chinese), .speakers, .worldSpeech])
        XCTAssertEqual(ModelResource.dialogue(partner: .english, enrollment: true, localTranslation: true, automatic: true), [.speakers])
    }

    func testWhisperPresetsKeepTheOriginalBaseCacheIdentityAndSeparateLargerModels() {
        XCTAssertEqual(ModelResource.worldSpeech, .whisper(.base))
        XCTAssertEqual(ModelResource.worldSpeech.verificationKey, "models.verified.whisperkit-1.1.1-base")
        XCTAssertEqual(WhisperPreset.base.identifier, "openai_whisper-base")
        XCTAssertEqual(WhisperPreset.base.tokenizer, "base")
        XCTAssertEqual(WhisperPreset.turbo.tokenizer, "large-v3")
        let keys = WhisperPreset.allCases.compactMap { ModelResource.whisper($0).verificationKey }
        XCTAssertEqual(Set(keys).count, WhisperPreset.allCases.count)
        for preset in WhisperPreset.allCases {
            XCTAssertEqual(ModelResource.live(variant: .englishUS, target: .chinese, localTranslation: true,
                                              automatic: true, preset: preset), [.whisper(preset)])
            XCTAssertEqual(ModelResource.live(variant: .englishUS, target: .chinese, localTranslation: false,
                                              automatic: false, preset: preset), [.speech(.englishUS)])
        }
    }

    @MainActor
    func testChangingAutomaticSpeechPresetPersistsAndInvalidatesThePreparationKey() throws {
        let name = "whisper-preset-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let live = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(live.speechPreset, .base)
        live.selectDirection(.automatic(.chinese))
        let original = live.languageKey
        live.selectSpeechPreset(.small)
        XCTAssertNotEqual(live.languageKey, original)
        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(restored.speechPreset, .small)
        XCTAssertEqual(restored.languageKey, live.languageKey)
        restored.selectSpeechPreset(.base)
        XCTAssertEqual(restored.languageKey, original)
    }

    func testAutomaticSearchOffersEveryPresetAndSupportsModelNames() {
        XCTAssertEqual(ModelResource.matchingWhisperPresets("英语", matchesLanguage: true), WhisperPreset.allCases)
        XCTAssertEqual(ModelResource.matchingWhisperPresets("自动识别", matchesLanguage: false), WhisperPreset.allCases)
        XCTAssertEqual(ModelResource.matchingWhisperPresets("whisper", matchesLanguage: false), WhisperPreset.allCases)
        XCTAssertEqual(ModelResource.matchingWhisperPresets(" SMALL ", matchesLanguage: false), [.small])
        XCTAssertEqual(ModelResource.matchingWhisperPresets("turbo", matchesLanguage: false), [.turbo])
        XCTAssertEqual(ModelResource.matchingWhisperPresets("unknown-model", matchesLanguage: false), [])
    }

    @MainActor
    func testWhisperSlotRegistersImmediatelyJoinsSamePresetAndRejectsAnotherUntilFinished() async throws {
        let slot = WhisperLoadSlot<Int>()
        var starts = 0
        let request = try slot.start(.small, begin: { starts += 1; return UUID() }) { _ in 42 }
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(slot.activePreset, .small)
        let live = try slot.start(.small, begin: { starts += 1; return UUID() }) { _ in
            XCTFail("The microphone session must join the manual request")
            return -1
        }
        XCTAssertThrowsError(try slot.start(.turbo, begin: { starts += 1; return UUID() }) { _ in -2 })
        XCTAssertEqual(starts, 1)
        let first = try await request.value
        let second = try await live.value
        XCTAssertEqual(first, 42)
        XCTAssertEqual(second, 42)
        XCTAssertNil(slot.activePreset)
        let failed = try slot.start(.turbo, begin: { UUID() }) { _ in throw PipelineError.message("retry") }
        do {
            _ = try await failed.value
            XCTFail("Expected failed preparation")
        } catch is PipelineError {}
        XCTAssertNil(slot.activePreset)
        let retry = try slot.start(.turbo, begin: { UUID() }) { _ in 7 }
        let result = try await retry.value
        XCTAssertEqual(result, 7)
    }

    func testFluidCacheHitDoesNotSayDownloadingOrReportADownloadPercentage() {
        let cached = ModelResourceState.activity(for: .init(fractionCompleted: 0.5, phase: .downloading(completedFiles: 0, totalFiles: 0)))
        XCTAssertFalse(cached.label.contains("下载"))
        XCTAssertNil(cached.fraction)
        let transfer = ModelResourceState.activity(for: .init(fractionCompleted: 0.18, phase: .downloading(completedFiles: 2, totalFiles: 7)))
        XCTAssertTrue(transfer.label.contains("2/7"))
        XCTAssertEqual(transfer.fraction, 0.18)
    }

    @MainActor
    func testInstalledTranslationSkipsInstallerAndNewInstallMustBeVerified() async throws {
        try await ModelLibrary.ensureTranslationInstalled(status: { .installed }, install: { XCTFail("Already installed") })
        var installs = 0
        try await ModelLibrary.ensureTranslationInstalled(status: { installs == 0 ? .supported : .installed },
                                                         install: { installs += 1 })
        XCTAssertEqual(installs, 1)
        do {
            try await ModelLibrary.ensureTranslationInstalled(status: { .supported }, install: {})
            XCTFail("An installer returning before its assets are available must not mark the pair ready")
        } catch is PipelineError {}
    }

    @MainActor
    func testSaveOnceApplyToAllAndSwitchBetweenProvidersAfterRelaunch() throws {
        let name = "model-providers-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = MeetingModelPreferences(defaults: defaults)
        // Providers can even use the same proxy and model ID with separate accounts.
        let config = MeetingConnection(baseURL: "https://proxy.invalid/v1", model: "default")
        let a = SavedModelService(id: UUID(), name: "A", config: config, models: [])
        let b = SavedModelService(id: UUID(), name: "B", config: config, models: ["quick"])
        try settings.saveService(a, key: "", useForAll: true)
        try settings.saveService(b, key: "")
        let slotA = try XCTUnwrap(settings.catalog.services[0].config.credentialSlot)
        let slotB = try XCTUnwrap(settings.catalog.services[1].config.credentialSlot)
        XCTAssertNotEqual(slotA, slotB)
        for use in ModelUse.allCases {
            XCTAssertEqual(settings.remote(for: use)?.credentialSlot, slotA)
        }
        let choice = ModelChoice(serviceID: b.id, model: "quick")
        try settings.selectForAll(choice)
        let restored = MeetingModelPreferences(defaults: defaults)
        XCTAssertEqual(restored.catalog.assignment, .shared(choice))
        XCTAssertEqual(restored.catalog.services.count, 2)
        for use in ModelUse.allCases {
            XCTAssertEqual(restored.remote(for: use)?.credentialSlot, slotB)
            XCTAssertEqual(restored.remote(for: use)?.model, "quick")
        }
        try restored.selectForAll(nil)
        XCTAssertEqual(restored.catalog.assignment, .local)
        XCTAssertEqual(restored.catalog.services.count, 2)
    }

    @MainActor
    func testSaveOnlyDefaultAndTravelRestrictionPreserveExistingOverrides() throws {
        let name = "model-editor-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = MeetingModelPreferences(defaults: defaults)
        let a = SavedModelService(id: UUID(), name: "A", config: MeetingConnection(baseURL: "https://a.invalid", model: "a"), models: [])
        let b = SavedModelService(id: UUID(), name: "B", config: MeetingConnection(baseURL: "https://b.invalid", model: "b"), models: [])
        try store.saveService(a, key: "", makeDefault: true, tested: true)
        XCTAssertTrue(store.verifiedServices.contains(a.id))
        try store.configure(.simultaneous, route: .local)
        try store.saveService(b, key: "")
        XCTAssertEqual(store.translationConnection(.live)?.model, "a")
        try store.setTravelLocalOnly(true)
        XCTAssertThrowsError(try store.saveService(b, key: "", makeDefault: true))
        XCTAssertThrowsError(try store.changeDefault(nil))
        XCTAssertNil(store.translationConnection(.live))
        try store.setTravelLocalOnly(false)
        try store.saveService(b, key: "", makeDefault: true)
        let restored = MeetingModelPreferences(defaults: defaults)
        XCTAssertTrue(restored.verifiedServices.isEmpty)
        XCTAssertEqual(restored.translationConnection(.live)?.model, "b")
        XCTAssertEqual(restored.remote(for: .summary)?.model, "b")
        XCTAssertNil(restored.translationConnection(.simultaneous))
    }

    func testLegacyKeysRetainTheirNamespaceAndNewProfilesHaveSeparateCredentials() {
        XCTAssertEqual(ModelCredentialSlot.legacy(.summary).service, "AirLiveTranslate.MeetingAI")
        XCTAssertNotEqual(ModelCredentialSlot.profile(UUID()).service, ModelCredentialSlot.profile(UUID()).service)
    }
    @MainActor
    func testPreviousSummaryConfigurationDoesNotOptInOtherScenarios() throws {
        let name = "model-center-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let old = MeetingConnection(baseURL: "https://summary.example/v1", model: "summarizer")
        defaults.set(try JSONEncoder().encode(old), forKey: "minutes.connection")
        defaults.set(SummaryProvider.custom.rawValue, forKey: "minutes.provider")
        let settings = MeetingModelPreferences(defaults: defaults)
        XCTAssertEqual(settings.remote(for: .summary)?.model, old.model)
        XCTAssertEqual(settings.remote(for: .summary)?.credentialSlot, .legacy(.summary))
        XCTAssertNil(settings.remote(for: .live))
        XCTAssertNil(settings.remote(for: .dialogue))
        let fast = MeetingConnection(baseURL: "https://translation.example/v1", model: "fast", api: .chat, effort: .low)
        let id = UUID()
        try settings.saveService(SavedModelService(id: id, name: "test", config: fast, models: ["fast","small"]), key: "")
        try settings.select(ModelChoice(serviceID: id, model: nil), for: .live)
        try settings.select(ModelChoice(serviceID: id, model: "small"), for: .dialogue)
        let restored = MeetingModelPreferences(defaults: defaults)
        XCTAssertEqual(restored.remote(for: .live)?.model, fast.model)
        XCTAssertEqual(restored.remote(for: .summary)?.model, old.model)
        XCTAssertEqual(restored.remote(for: .dialogue)?.model, "small")
        XCTAssertNotNil(restored.remote(for: .live)?.credentialSlot)
        XCTAssertEqual(restored.remote(for: .live)?.credentialSlot, restored.remote(for: .dialogue)?.credentialSlot)
        try restored.select(nil, for: .live)
        XCTAssertNil(restored.remote(for: .live))
        XCTAssertEqual(restored.remote(for: .dialogue)?.model, "small")
    }

    func testProgressIsIndeterminateUntilReportedAndLateEventsCannotRegressIt() {
        let start = ModelResourceState.preparing("准备", nil)
        XCTAssertEqual(start.updated(label: "等待系统", fraction: nil), .preparing("等待系统", nil))
        let half = start.updated(label: "下载", fraction: 0.52)
        XCTAssertEqual(half.updated(label: "较早回调", fraction: 0.3), half)
        XCTAssertEqual(half.updated(label: "无效", fraction: .nan), half)
        XCTAssertEqual(half.updated(label: "编译", fraction: 1.03), .preparing("编译", 1))
        XCTAssertEqual(ModelResourceState.installed.updated(label: "下载", fraction: 0.2), .installed)
    }

    @MainActor
    func testTwoCallersJoinOneModelPreparationAndAFailureCanBeRetried() async throws {
        let loader = SharedModelLoad<Int>()
        let started = expectation(description: "one download started")
        let joining = expectation(description: "session requests same model")
        let gate = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let first = Task { try await loader.run {
            started.fulfill()
            for await value in gate.stream { return value }
            return -2
        } }
        await fulfillment(of: [started], timeout: 2)
        let second = Task {
            joining.fulfill()
            return try await loader.run { XCTFail("Duplicate download"); return -1 }
        }
        await fulfillment(of: [joining], timeout: 2)
        gate.continuation.yield(42)
        gate.continuation.finish()
        let a = try await first.value
        let b = try await second.value
        XCTAssertEqual(a, 42)
        XCTAssertEqual(b, 42)
        do {
            _ = try await loader.run { throw PipelineError.message("test failure") }
            XCTFail("Expected load to fail")
        } catch {}
        let retry = try await loader.run { 7 }
        XCTAssertEqual(retry, 7)
    }
}
#endif
