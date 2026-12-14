import Foundation
import XCTest
@testable import AirPodsTranslator

final class TravelKitTests: XCTestCase {
    func testDestinationsHaveSupportedCurrenciesAndDoNotGuessASpeechVariant() throws {
        let all = TravelDestination.places
        XCTAssertEqual(all.count, 22)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertTrue(all.allSatisfy { ReferenceCurrency.codes.contains($0.currency) })
        let jp = try XCTUnwrap(all.first(where: { $0.id == "JP" }))
        XCTAssertEqual(jp.language, .japanese)
        XCTAssertNil(jp.variant(for: .japanese, available: [.englishUS]))
        let gb = try XCTUnwrap(all.first(where: { $0.id == "GB" }))
        XCTAssertEqual(gb.variant(for: .english, available: [.englishUS,.englishUK]), .englishUK)
    }

    func testBundledPhrasesAreCompleteAndReadableOffline() {
        for language in [AppLanguage.english,.japanese,.korean,.chinese] {
            let translated = TravelPhrase.bundled(for: language)
            XCTAssertEqual(translated.map(\.chinese), TravelPhrase.sources)
            XCTAssertTrue(translated.allSatisfy { !$0.foreign.isEmpty })
        }
    }

    func testItineraryImportsExplicitLabelsAndDoesNotConfuseHotelAndAddress() {
        let item = TravelCard.extract(from: """
            Hotel address: 123 Main St
            Hotel: The Bay
            Flight number: JL 123
            Check-in date: 2026-09-01
            Check-out: 2026-09-03
            Guest: Jane
            """)
        XCTAssertEqual(item.address, "123 Main St")
        XCTAssertEqual(item.lodging, "The Bay")
        XCTAssertEqual(item.flight, "JL 123")
        XCTAssertEqual(item.checkIn, "2026-09-01")
        XCTAssertEqual(item.checkOut, "2026-09-03")
        XCTAssertTrue(item.valid)
        let chinese = TravelCard.extract(from: "酒店名称：星海酒店\n航班号：mu1234\n入住日期：9月12日")
        XCTAssertEqual(chinese.flight, "MU1234")
        XCTAssertEqual(chinese.lodging, "星海酒店")
        XCTAssertEqual(chinese.checkIn, "9月12日")
    }

    func testBookingReferencesAndCredentialsDoNotFillPublicAddressFields() {
        for text in ["Address: 12 King St | Door code: 1234", "Hotel: Crescent · Reservation # AB123",
                     "Check-in PIN: 9173", "Hotel confirmation: 01234", "Address: a@b.example",
                     "航班号：1234", "酒店名称：海湾酒店 门禁码 1234", "check-in: ask reception"] {
            XCTAssertTrue(TravelCard.extract(from: text).isEmpty, text)
        }
    }

    func testLocalOnlyOverrideKeepsEveryModelAssignmentForLater() throws {
        var catalog = ModelCatalog()
        let provider = SavedModelService(id: UUID(), name: "Trip", config: .init(baseURL: "https://example.invalid/v1", model: "quick"), models: ["large"])
        catalog.services = [provider]
        try catalog.select(.init(serviceID: provider.id, model: nil), for: ModelUse.allCases)
        try catalog.assign(.provider(.init(serviceID: provider.id, model: "large")), to: .document)
        let active = catalog
        catalog.travelLocalOnly = true
        let saved = try JSONDecoder().decode(ModelCatalog.self, from: JSONEncoder().encode(catalog))
        for use in ModelUse.allCases { XCTAssertNil(saved.connection(for: use)) }
        for tool in TranslationTool.allCases {
            let profile = saved.profile(for: tool)
            XCTAssertNil(profile.connection)
            XCTAssertFalse(profile.automaticFallback)
            XCTAssertEqual(profile.instructions, "")
        }
        var comparison = TranslationComparison()
        comparison.toggle(ComparisonTarget.candidates(in: saved)[1])
        XCTAssertFalse(comparison.validate(catalog: saved, localOnly: false))
        var restored = saved
        restored.travelLocalOnly = nil
        XCTAssertEqual(restored, active)
        XCTAssertEqual(restored.profile(for: .document).connection?.model, "large")
    }

    #if os(iOS)
    @MainActor
    func testPackPreparesActualFixedAndAutomaticModelsOnce() {
        let jp = TravelPreparation.requirements(language: .japanese, variant: .japaneseJapan,
                                                preset: .turbo, dialogue: true)
        XCTAssertEqual(Set(jp), Set([.speech(.japaneseJapan), .speakers, .multilingual,
                                     .translation(.japanese,.chinese),.translation(.chinese,.japanese)]))
        let french = AppLanguage(rawValue: "fr")!
        let resources = TravelPreparation.requirements(language: french, variant: nil,
                                                       preset: .base, dialogue: true)
        XCTAssertEqual(resources.count, Set(resources).count)
        XCTAssertTrue(resources.contains(.worldSpeech))
        XCTAssertFalse(resources.contains(.multilingual))
        let direct = TravelPreparation.requirements(language: .korean, variant: nil, preset: .base,
                                                    dialogue: true, home: french)
        XCTAssertEqual(Set(direct), Set([.translation(french, .korean), .translation(.korean, french), .speakers, .worldSpeech]))
    }

    @MainActor
    func testTravelDownloadCancellationOnlyOwnsItsRequest() throws {
        let library = ModelLibrary()
        let kind = ModelResource.translation(.english,.chinese)
        library.request(kind)
        let id = try XCTUnwrap(library.manualRequestID)
        library.cancelPendingPair(UUID())
        XCTAssertEqual(library.manualRequestID, id)
        library.cancelPendingPair(id)
        XCTAssertNil(library.manualRequestID)
        XCTAssertNil(library.translationRequest)
        library.request(kind)
        let other = try XCTUnwrap(library.manualRequestID)
        XCTAssertNotEqual(id, other)
        library.cancelPendingPair(id)
        XCTAssertEqual(library.manualRequestID, other)
        library.cancelPendingPair(other)
    }
    #endif
}
