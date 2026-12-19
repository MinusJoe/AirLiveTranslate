import Foundation
import XCTest
@testable import AirPodsTranslator

final class TravelAssistTests: XCTestCase {
    func testUnsharedExpenseStillDecodesAndDoesNotAffectBalances() throws {
        let old = TripExpense(category: .food, amount: 12, currency: "USD")
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("sharing"))
        let decoded = try JSONDecoder().decode(TripExpense.self, from: data)
        XCTAssertTrue(decoded.valid)
        XCTAssertTrue(TripSettlement.groups([decoded], target: "USD").isEmpty)
    }

    func testSharedExpensesNetAndKeepUnconvertibleCurrencySeparate() {
        let participants = TravelShare.names(" A、B, C，A ")
        XCTAssertEqual(participants, ["A","B","C"])
        var first = TripExpense(category: .food, amount: 10, currency: "USD")
        first.sharing = .init(payer: "A", people: participants)
        var second = TripExpense(category: .ride, amount: 9, currency: "USD")
        second.sharing = .init(payer: "B", people: participants)
        var cash = TripExpense(category: .ride, amount: 100, currency: "JPY")
        cash.sharing = first.sharing
        let results = TripSettlement.groups([first, second, cash], target: "USD")
        XCTAssertEqual(results.map(\.currency), ["JPY", "USD"])
        XCTAssertEqual(results.first?.transfers.map(\.value), [33, 33])
        XCTAssertEqual(results.last?.transfers.reduce(Decimal(0)) { $0 + $1.value }, 6.33)
        XCTAssertEqual(results.last?.transfers.first?.from, "C")
        cash.sharing = .init(payer: "D", people: participants)
        XCTAssertFalse(cash.valid)
    }

    func testSettlementUsesFrozenRate() {
        let quote = TravelRates.Quote(multiplier: 0.05, day: Date(), source: "manual")
        var entry = TripExpense(category: .food, amount: 1000, currency: "JPY")
        entry.conversion = .init(target: "CNY", quote: quote)
        entry.sharing = .init(payer: "A", people: ["A", "B"])
        let result = TripSettlement.groups([entry], target: "CNY")
        XCTAssertEqual(result.first?.transfers, [.init(from: "B", to: "A", value: 25)])
    }

    func testTaxIncludedAndFeeFloor() throws {
        let refund = try XCTUnwrap(TaxEstimate(price: 120, rate: 20, share: 80, fee: 3))
        XCTAssertEqual(refund.included, 20)
        XCTAssertEqual(refund.refund, 13)
        XCTAssertEqual(refund.net, 107)
        XCTAssertEqual(TaxEstimate(price: 120, rate: 20, share: 80, fee: 22)?.refund, 0)
        XCTAssertNil(TaxEstimate(price: 120, rate: 20, share: 110, fee: 0))
    }

    func testOnlySelectedEvidenceCanBeQuoted() {
        let input = BookingEvidence.Input(document: "Breakfast included.", rows: [
            .init(number: 3, speaker: "A", language: "en", text: "Breakfast is extra.")
        ])
        let pair = BookingEvidence(topic: "餐食", booking: "Breakfast included", turn: 3,
                                   statement: "Breakfast is extra", status: "可能不符")
        let wrong = BookingEvidence(topic: "餐食", booking: pair.booking, turn: 2,
                                    statement: pair.statement, status: pair.status)
        let invented = BookingEvidence(topic: "餐食", booking: "Breakfast $20", turn: 3,
                                       statement: pair.statement, status: pair.status)
        XCTAssertEqual(input.verify([wrong, invented, pair, pair]), [pair])
    }

    func testPurposeAndOriginalSelectionSurviveFiltering() throws {
        var menu = PriceAnalysisRequest(scan: PriceScan(lines: ["Rice $5", "Water $3"], receipt: false))
        menu.purpose = .menu
        let subset = menu.excluding([2])
        XCTAssertEqual(subset.purpose, .menu)
        XCTAssertFalse(try subset.input().contains("Water"))
        XCTAssertTrue(subset.purpose.instruction.contains("ingredients"))
        XCTAssertNotEqual(subset.purpose.instruction, PriceAnalysisRequest.Purpose.product.instruction)
    }

    func testAmbientRangeAndRecovery() {
        var volume = AmbientSpeechLevel()
        for _ in 0..<80 { volume.observe(-65) }
        XCTAssertTrue((0.72...0.73).contains(volume.gain))
        let quiet = volume.gain
        volume.observe(-12)
        XCTAssertLessThanOrEqual(volume.gain, quiet)
        for _ in 0..<80 { volume.observe(-16) }
        XCTAssertTrue((0.99...1).contains(volume.gain))
        volume.observe(.nan)
        XCTAssertTrue(volume.gain.isFinite)
    }

    func testAlertCooldownAndDeduplication() {
        var filter = CaptionAlertFilter()
        var line = MeetingLine(id: UUID(), time: Date(), original: "Gate A17")
        XCTAssertTrue(filter.accepts(line, names: "", travel: true, now: 1))
        line.translated = "登机口 A17"
        XCTAssertFalse(filter.accepts(line, names: "", travel: true, now: 7))
        var other = MeetingLine(id: UUID(), time: Date(), original: "Lee")
        XCTAssertFalse(filter.accepts(other, names: "Lee", travel: false, now: 2))
        other = MeetingLine(id: UUID(), time: Date(), original: "你好")
        XCTAssertFalse(filter.accepts(other, names: "Lee", travel: false, now: 8))
        other.translated = "Hi Lee"
        XCTAssertTrue(filter.accepts(other, names: "Lee", travel: false, now: 9))
    }

    #if canImport(CryptoKit)
    func testOneTimePairRejectsReplayTamperingAndWrongRoom() throws {
        XCTAssertNil(PairChannel(joining: "bad"))
        var host = try XCTUnwrap(PairChannel())
        var guest = try XCTUnwrap(PairChannel(joining: host.code))
        let other = try XCTUnwrap(PairChannel())
        XCTAssertTrue(host.accepts(guest.invitation))
        XCTAssertFalse(host.accepts(other.invitation))
        XCTAssertThrowsError(try guest.seal("early", language: .english))
        let hello = try guest.seal("", language: .english)
        XCTAssertThrowsError(try guest.open(hello))
        XCTAssertEqual(try host.open(hello).language, "en")
        XCTAssertThrowsError(try host.open(hello))
        _ = try guest.open(host.seal("", language: .chinese))
        let message = try host.seal("你好", language: .chinese)
        var copy = message
        copy[0] ^= 1
        XCTAssertThrowsError(try guest.open(copy))
        XCTAssertEqual(try guest.open(message).text, "你好")
        XCTAssertThrowsError(try guest.open(message))
    }
    #endif
}
