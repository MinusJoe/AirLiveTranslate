import Foundation
import XCTest
@testable import AirPodsTranslator

final class TravelToolsTests: XCTestCase {
    private func fixture(_ day: Date) throws -> Data {
        let text = TravelRates.dayFormatter.string(from: day)
        let rows: [[String: Any]] = ReferenceCurrency.codes.map { code in
            let value = code == "JPY" ? 160 : (code == "CNY" ? 8 : 1)
            return ["base": "EUR", "quote": code, "date": text, "rate": value]
        }
        return try JSONSerialization.data(withJSONObject: rows)
    }

    func testCrossRatesExpiryAndManualOverridesStayIndependentOfCaptionTarget() throws {
        let now = Date()
        let table = try TravelRates.read(fixture(now), at: now)
        XCTAssertTrue(table.canReplace(TravelRates(), now: now))
        var book = ReferenceRateBook()
        let price = try XCTUnwrap(table.quote(from: "JPY", to: "CNY", book: book, now: now))
        XCTAssertEqual(price.multiplier * 100, 5)
        XCTAssertEqual(table.quote(from: "CNY", to: "JPY", book: book, now: now)?.multiplier, 20)
        XCTAssertEqual(table.quote(from: "EUR", to: "JPY", book: book, now: now)?.multiplier, 160)
        XCTAssertNil(table.quote(from: "JPY", to: "JPY", book: book, now: now))
        XCTAssertNil(table.quote(from: "JPY", to: "CNY", book: book, now: now.addingTimeInterval(8 * 86400)))
        try book.setManual("0.04", from: "JPY", now: now)
        XCTAssertEqual(table.quote(from: "CNY", to: "JPY", book: book, now: now)?.multiplier, 25)
        XCTAssertEqual(book.target, "CNY")
    }

    func testIndividualDatesAndMalformedOrIncompleteTables() throws {
        let now = try XCTUnwrap(TravelRates.dayFormatter.date(from: "2026-12-13")).addingTimeInterval(17 * 3600)
        let next = try XCTUnwrap(TravelRates.dayFormatter.date(from: "2026-12-14"))
        XCTAssertTrue(TravelRates.current(next, at: now, zone: try XCTUnwrap(TimeZone(secondsFromGMT: 9 * 3600))))
        XCTAssertFalse(TravelRates.current(next, at: now, zone: try XCTUnwrap(TimeZone(secondsFromGMT: 0))))
        let usd = #"{"date":"2026-12-13","base":"EUR","quote":"USD","rate":1.18}"#
        let hnl = #"{"date":"2026-12-14","base":"EUR","quote":"HNL","rate":29.12}"#
        let old = #"{"date":"2026-11-21","base":"EUR","quote":"JPY","rate":162.74}"#
        let partial = try TravelRates.read(Data("[\(usd),\(hnl),\(old)]".utf8), at: now)
        XCTAssertFalse(partial.canReplace(TravelRates(), now: now))
        XCTAssertNotNil(partial.quote(from: "USD", to: "EUR", book: .init(), now: now))
        XCTAssertNil(partial.quote(from: "USD", to: "JPY", book: .init(), now: now))
        for invalid in ["[]", "html", "[\(usd),\(usd)]", "[\(usd.replacingOccurrences(of: "EUR", with: "JPY"))]",
                        "[\(usd.replacingOccurrences(of: "1.18", with: "-1"))]"] {
            XCTAssertThrowsError(try TravelRates.read(Data(invalid.utf8), at: now))
        }
    }

    func testAmountsUnitsAndBill() throws {
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(TravelCalculator.amount("１２.５", locale: en), 12.5)
        XCTAssertEqual(TravelCalculator.amount("12,50", locale: Locale(identifier: "fr_FR")), 12.5)
        for value in ["", "1e3", "9,800", "-2", "42USD", "1.2.3"] {
            XCTAssertNil(TravelCalculator.amount(value, locale: en))
        }
        let bill = try XCTUnwrap(TravelCalculator.split(100, tip: 20, people: 3))
        XCTAssertEqual(bill.total, 120)
        XCTAssertEqual(bill.each, 40)
        XCTAssertNil(TravelCalculator.split(100, tip: 10, people: 0))
        XCTAssertEqual(TravelCalculator.UnitPair.temperature.converted(32, reversed: false), 0)
        XCTAssertEqual(TravelCalculator.UnitPair.temperature.converted(-40, reversed: true), -40)
        XCTAssertEqual(TravelCalculator.UnitPair.distance.converted(1, reversed: false), 1.609344)
        XCTAssertEqual(TravelCalculator.UnitPair.size.converted(254, reversed: true), 100)
    }

    #if os(iOS)
    @MainActor
    func testOfflineAndFailedRefreshKeepLastGoodTable() async throws {
        let suite = "travel.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = try fixture(Date())
        let first = TravelRateStore(defaults: defaults, request: { data })
        await first.refresh { false }
        XCTAssertTrue(first.table.rates.isEmpty)
        await first.refresh { true }
        XCTAssertNotNil(first.table.rates["JPY"])
        let next = TravelRateStore(defaults: defaults, request: { throw URLError(.notConnectedToInternet) })
        await next.refresh { true }
        XCTAssertFalse(next.notice.isEmpty)
        XCTAssertEqual(next.table.rates, first.table.rates)
    }
    #endif
}
