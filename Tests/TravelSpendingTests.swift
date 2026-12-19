import Foundation
import XCTest
@testable import AirPodsTranslator

final class TravelSpendingTests: XCTestCase {
    func testMenuCurrenciesAndAmbiguousSigns() throws {
        let scan = PriceScan(lines: ["Pizza €12,50", "抹茶 ￥１，２８０", "Rice 800円", "Tea $4.50", "차 ₩4,000"], receipt: false)
        XCTAssertEqual(scan.category, .food)
        XCTAssertEqual(scan.choices.map(\.amount), [12.5, 1280, 800, 4.5, 4000])
        XCTAssertEqual(scan.choices.map(\.currency), ["EUR", nil, "JPY", nil, "KRW"])
        let yen = try XCTUnwrap(scan.choices.first(where: { $0.symbol == "¥" }))
        XCTAssertEqual(yen.resolved(using: "CNY"), "CNY")
        XCTAssertNil(yen.resolved(using: "USD"))
        let dollar = try XCTUnwrap(scan.choices.first(where: { $0.symbol == "$" }))
        XCTAssertEqual(dollar.resolved(using: "CAD"), "CAD")
        XCTAssertNil(dollar.resolved(using: "JPY"))
    }

    func testTotalHasPriorityAndNoIDsDatesTaxOrChange() throws {
        let scan = PriceScan(lines: [
            "HOTEL", "2026-12-14", "TEL 03 1234 7890", "Order # 343", "Room 402",
            "Service EUR 6.00", "Subtotal 10,30", "VAT 12%", "TOTAL:1.234,50 EUR",
            "Change 20.00", "Discount -4.20", "00:12", "Card No 1234567890123456"
        ], receipt: true)
        let total = try XCTUnwrap(scan.choices.first)
        XCTAssertTrue(total.total)
        XCTAssertEqual(total.currency, "EUR")
        XCTAssertEqual(total.amount, 1234.5)
        XCTAssertEqual(scan.choices.count, 2)
        XCTAssertEqual(scan.category, .lodging)
        let split = PriceScan(lines: ["タクシー", "小計 900円", "合計", "１，０００円", "お釣り 50円"], receipt: true)
        XCTAssertEqual(split.category, .ride)
        XCTAssertEqual(split.choices.map(\.amount), [1000])
        XCTAssertEqual(split.choices.first?.total, true)
    }

    func testUnmarkedTotalUsesConsistentReceiptCurrencyAndRejectsConflict() throws {
        let one = PriceScan(lines: ["Tea EUR 5.20", "Bread EUR 2.40", "TOTAL 7.60"], receipt: true)
        XCTAssertEqual(one.choices.first?.resolved(using: "JPY"), "EUR")
        let mixed = PriceScan(lines: ["Item EUR 8.30", "Card USD 10.00", "TOTAL 10.00"], receipt: true)
        let total = try XCTUnwrap(mixed.choices.first)
        XCTAssertTrue(total.total)
        XCTAssertNil(total.resolved(using: "JPY"))
        let conflicting = PriceScan(lines: ["Tea EUR 6.00", "TOTAL $6.00"], receipt: true)
        XCTAssertNil(conflicting.choices.first?.resolved(using: "USD"))
    }

    func testGroupedNumbersAndMalformedLines() {
        for value in ["1,234.50", "1.234,50", "1234.5", "1 234,50", "1'234.50"] {
            XCTAssertEqual(PriceScan.parseNumber(value), 1234.5)
        }
        for value in ["0", "-2", "12.1.2", "3,123,12", "100,1,3", "2e3", "12,345.6.7"] {
            XCTAssertNil(PriceScan.parseNumber(value))
        }
        XCTAssertTrue(PriceScan(lines: ["25%", "10:30", "CARD NO 3456", "−50", "2026/10/02"], receipt: true).choices.isEmpty)
        XCTAssertEqual(PriceScan(lines: Array(repeating: "£11.00", count: 600), receipt: false).choices.count, 80)
    }

    func testOCRRowsRejoinAmountsSplitFromLabels() {
        let blocks = [
            VisualTextBlock(id: 0, page: nil, box: CGRect(x: 0.7, y: 0.52, width: 0.2, height: 0.1), original: "¥800"),
            VisualTextBlock(id: 1, page: nil, box: CGRect(x: 0.1, y: 0.20, width: 0.3, height: 0.1), original: "COFFEE"),
            VisualTextBlock(id: 2, page: nil, box: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.1), original: "合計")
        ]
        let result = PriceScan(lines: PriceScan.lines(blocks), receipt: true)
        XCTAssertEqual(result.choices.first?.amount, 800)
        XCTAssertEqual(result.choices.first?.total, true)
        XCTAssertEqual(result.category, .food)
    }

    func testHistoricRateDoesNotChangeOrMixCurrencies() throws {
        let rate = TravelRates.Quote(multiplier: 0.05, day: Date(), source: "手动")
        let entry = TripExpense(category: .ride, amount: 1000, currency: "JPY",
                                conversion: .init(target: "CNY", quote: rate))
        let data = try JSONEncoder().encode(entry)
        XCTAssertEqual(try JSONDecoder().decode(TripExpense.self, from: data), entry)
        let entries = [entry, TripExpense(category: .ride, amount: 10, currency: "CNY"),
                       TripExpense(category: .food, amount: 20, currency: "USD")]
        let summary = TripExpense.Summary(entries, target: "CNY")
        XCTAssertEqual(summary.total, 60)
        XCTAssertEqual(summary.byCategory[.ride], 60)
        XCTAssertEqual(summary.withoutConversion, 1)
        XCTAssertEqual(TripExpense.Summary(entries, target: "JPY").total, 1000)
        XCTAssertFalse(TripExpense(category: .other, amount: -1, currency: "CNY").valid)
        XCTAssertFalse(TripExpense(category: .other, amount: 100, currency: "???").valid)
    }

    func testCabCardNeverContainsItineraryDetailsBesidesDestination() throws {
        let itinerary = TravelCard(lodging: "Inn", address: "駅前", flight: "AC101", checkIn: "13:00", checkOut: "11:00")
        var cab = TripCardDraft(kind: .taxi, language: .japanese, itinerary: itinerary)
        let screen = try XCTUnwrap(cab.display)
        XCTAssertEqual(screen.title, "Inn")
        XCTAssertEqual(screen.value, "駅前")
        XCTAssertTrue(screen.phone.isEmpty)
        let text = String(decoding: try JSONEncoder().encode(cab), as: UTF8.self)
        for detail in ["AC101", "13:00", "11:00"] { XCTAssertFalse(text.contains(detail)) }
        cab.localDetail = "駅前広場"
        cab.choose("ko")
        XCTAssertTrue(cab.localDetail.isEmpty)
        cab.localDetail = "광장"
        cab.changeDetail("New address")
        XCTAssertTrue(cab.localDetail.isEmpty)
        cab.phone = "+12345"
        XCTAssertNil(cab.display)
    }

    func testOfflineHelpWithoutContactAndWithoutFalseAllergyClaims() throws {
        XCTAssertEqual(TripCardWords.languages.count, 16)
        for place in TravelDestination.places {
            let card = TripCardDraft(kind: .help, language: place.language)
            XCTAssertEqual(card.language, place.language.rawValue)
            let display = try XCTUnwrap(card.display)
            XCTAssertFalse(display.heading.isEmpty)
            XCTAssertTrue(display.contactLabel.isEmpty)
            XCTAssertTrue(display.title.isEmpty)
            XCTAssertTrue(display.value.isEmpty)
        }
        var help = TripCardDraft(kind: .help, language: .english)
        help.name = "Alex"
        help.phone = "+1 555 0100"
        help.detail = "花生"
        help.localDetail = "Peanuts"
        let display = try XCTUnwrap(help.display)
        XCTAssertEqual(display.original, "花生")
        XCTAssertEqual(display.value, "Peanuts")
        XCTAssertEqual(display.phone, help.phone)
        help.changeDetail("")
        XCTAssertEqual(help.display?.title, "")
    }

    #if os(iOS)
    @MainActor
    func testProtectedLedgerReopenEditDeleteAndCorruptFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("ledger.json")
        let first = TripLedger(location: file)
        first.load()
        let original = TripExpense(category: .food, amount: 35, currency: "EUR")
        try first.save(original, replacing: nil)
        let second = TripLedger(location: file)
        second.load()
        XCTAssertEqual(second.entries, [original])
        var updated = original
        updated.amount = 45
        try second.save(updated, replacing: original)
        XCTAssertThrowsError(try first.delete(original))
        try second.delete(updated)
        let corrupt = Data("invalid".utf8)
        try corrupt.write(to: file)
        first.load()
        XCTAssertFalse(first.readable)
        XCTAssertThrowsError(try first.save(original, replacing: nil))
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
    }
    #endif
}
