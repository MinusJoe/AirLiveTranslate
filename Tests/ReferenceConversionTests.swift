import Foundation
import XCTest
@testable import AirPodsTranslator

final class ReferenceConversionTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_704_067_200)
    private static func xml(_ date: String = "2024-01-01") -> String {
        // Simulated data, not a historical quotation.
        """
        <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01"
            xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
          <Cube><Cube time="\(date)">
            <Cube currency="USD" rate="2.00"/><Cube currency="CNY" rate="8.00"/>
            <Cube currency="JPY" rate="160"/><Cube currency="KRW" rate="1600"/>
            <Cube currency="HKD" rate="10.00"/>
          </Cube></Cube>
        </gesmes:Envelope>
        """
    }

    func testCurrencyLabelsSupportHotelQuestionsAndCrossCurrencyWarnings() throws {
        for (amount, code) in [("150日元", "JPY"), ("150港币", "HKD"), ("150韩元", "KRW"),
                              ("１５０円", "JPY"), ("₩150", "KRW"), ("HK$150", "HKD")] {
            let row = MeetingLine(id: UUID(), time: day, original: "押金是" + amount + "。")
            let query = ListeningQuestion(text: "押金是多少？")
            XCTAssertEqual(QuestionMatcher.match(query, line: row)?.quote, row.original)
            let money = try XCTUnwrap(ReferenceCurrency.mentions(in: row.original).first)
            XCTAssertEqual(money.code, code)
            XCTAssertEqual(money.amount, 150)
            XCTAssertEqual(money.raw, amount)
        }
        let different = try XCTUnwrap(TranslationCheck(original: "HK$150", translated: "150美元",
                                                       source: .english, target: .chinese))
        XCTAssertTrue(different.concerns.contains(.money))
        let same = try XCTUnwrap(TranslationCheck(original: "150円", translated: "150日元",
                                                 source: .japanese, target: .chinese))
        XCTAssertTrue(same.concerns.isEmpty)
    }

    func testTranslatedDepositAnswerLinksOnlyToTheSameCurrencyAndValue() throws {
        for (quote, linked) in [("押金是150日元。", true), ("押金是150円。", true),
                                ("押金是150美元。", false), ("押金是1500日元。", false)] {
            var index = ListeningIndex(), minutes = MeetingMinutes()
            try index.save("押金是多少？")
            let first = DialogueEntry(id: UUID(), original: "デポジットは150円です。", translated: quote,
                                      party: .guest(0), sourceLanguage: .japanese, translatedLanguage: .chinese)
            let last = DialogueEntry(id: UUID(), original: "すみません、200円です。", translated: "抱歉，是200日元。",
                                     party: .guest(0), sourceLanguage: .japanese, translatedLanguage: .chinese)
            minutes.recordDialogue(first, at: day)
            minutes.recordDialogue(last, at: day.addingTimeInterval(3))
            for i in index.synchronize(minutes) {
                let row = try XCTUnwrap(index.row(at: i))
                let result = row.evaluate(index.questions)
                index.receive(result)
            }
            let report = index.report()
            XCTAssertEqual(report.totalChanges, 1)
            XCTAssertEqual(report.items.first?.quote, quote)
            XCTAssertEqual(report.items.first?.change?.revision.newValue, linked ? "200円" : nil)
            XCTAssertEqual(minutes.lines[0].translated, quote)
        }
    }

    func testSpokenWonAndHongKongDollarCorrectionsKeepLabelsAndIgnoreEquivalentValues() throws {
        let first = MeetingLine(id: UUID(), time: day, original: "보증금은 20000원입니다.", sourceLanguage: .korean)
        let corrected = MeetingLine(id: UUID(), time: day.addingTimeInterval(1),
                                    original: "정정합니다, 30000원입니다.", sourceLanguage: .korean)
        let change = try XCTUnwrap(SpokenRevision.detect(previous: first, current: corrected))
        XCTAssertEqual(change.kind, .amount)
        XCTAssertEqual(change.oldValue, "20000원")
        XCTAssertEqual(change.newValue, "30000원")
        let hk = MeetingLine(id: UUID(), time: day, original: "The deposit is HK$50, sorry, HK$40.")
        XCTAssertEqual(SpokenRevision.detect(previous: nil, current: hk)?.newValue, "HK$40")
        let same = MeetingLine(id: UUID(), time: day, original: "押金为150港币，不对，150港元。")
        XCTAssertNil(SpokenRevision.detect(previous: nil, current: same))
    }

    func testEuroCrossRatesAreOfflineAndUnambiguous() throws {
        var book = ReferenceRateBook()
        book.table = try ECBReferenceReader.read(Data(Self.xml().utf8), now: day)
        let text = "150日元，₩1,000；HK$20；USD 25；10 EUR"
        let items = ReferenceConversion.references(in: text, book: book, now: day)
        XCTAssertEqual(items.map(\.original), ["150日元", "₩1,000", "HK$20", "USD 25", "10 EUR"])
        XCTAssertEqual(items.map(\.result), ["≈ 7.5 CNY", "≈ 5 CNY", "≈ 16 CNY", "≈ 100 CNY", "≈ 80 CNY"])
        XCTAssertTrue(items.allSatisfy { $0.note.contains("欧洲央行") && !$0.needsRate })
        XCTAssertEqual(ReferenceConversion.references(in: "JPY 150, USD 20", book: book, now: day).count, 2)
        XCTAssertTrue(book.hasRate(for: "HKD", at: day))
        XCTAssertFalse(book.hasRate(for: "TWD", at: day))
        book.target = "USD"
        XCTAssertTrue(ReferenceConversion.references(in: "20 USD", book: book, now: day).isEmpty)
        XCTAssertEqual(ReferenceConversion.references(in: "80 JPY", book: book, now: day).first?.result, "≈ 1 USD")
    }

    func testManualRateScopePersistenceAgeAndInvalidRates() throws {
        var book = ReferenceRateBook()
        let missing = ReferenceConversion.references(in: "100日元", book: book, now: day)
        XCTAssertTrue(try XCTUnwrap(missing.first).needsRate)
        try book.setManual("0.053", from: "JPY", now: day)
        let saved = try JSONEncoder().encode(book)
        book = try JSONDecoder().decode(ReferenceRateBook.self, from: saved)
        XCTAssertEqual(ReferenceConversion.references(in: "100日元", book: book, now: day).first?.result, "≈ 5.3 CNY")
        let later = day.addingTimeInterval(8 * 86_400)
        XCTAssertFalse(book.hasRate(for: "JPY", at: later))
        XCTAssertTrue(ReferenceConversion.references(in: "100日元", book: book, now: later).first?.result.contains("过期") == true)
        book.table = try ECBReferenceReader.read(Data(Self.xml().utf8), now: day)
        XCTAssertEqual(ReferenceConversion.references(in: "100日元", book: book, now: day).first?.result, "≈ 5.3 CNY")
        book.removeManual(from: "JPY")
        XCTAssertEqual(ReferenceConversion.references(in: "100日元", book: book, now: day).first?.result, "≈ 5 CNY")
        try book.setManual("0.25", from: "TWD", now: day)
        book.target = "USD"
        XCTAssertNil(book.manual(from: "TWD"))
        for input in ["0", "-1", "12,000", "1.2e-4", "nan", "1.2abc", "0.00000000001"] {
            XCTAssertThrowsError(try book.setManual(input, from: "JPY", now: day))
        }
    }

    func testECBReaderRejectsStaleCorruptPartialOrMultipleTables() {
        let normal = Self.xml()
        for bad in [Self.xml("2024-03-40"), Self.xml("2023-12-10"), Self.xml("2024-01-02"),
                    normal.replacingOccurrences(of: "CNY", with: "JPY"),
                    normal.replacingOccurrences(of: "HKD", with: "ZZZ"),
                    normal.replacingOccurrences(of: "1600", with: "-1"),
                    normal.replacingOccurrences(of: "1600", with: "1error"),
                    "<!DOCTYPE Cube>" + normal, "<html/>", normal + normal] {
            XCTAssertThrowsError(try ECBReferenceReader.read(Data(bad.utf8), now: day))
        }
    }

    func testMetricAndImperialUnitsKeepTheOriginal() {
        let cases = [("68°F", "≈ 20 °C"), ("-40摄氏度", "≈ -40 °F"), ("10 miles", "≈ 16.09 km"),
                     ("10公里", "≈ 6.21 mi"), ("10 lb", "≈ 4.54 kg"), ("1公斤", "≈ 2.2 lb"),
                     ("100 ft²", "≈ 9.29 m²"), ("20平方米", "≈ 215.28 ft²")]
        for (input, expected) in cases {
            let result = ReferenceConversion.references(in: input, book: .init())
            XCTAssertEqual(result.first?.original, input)
            XCTAssertEqual(result.first?.result, expected, input)
        }
    }

    func testExplicitZoneHonorsDayRolloverAndHalfHourOffsets() throws {
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 9 * 3600))
        func convert(_ text: String) -> String? {
            ReferenceConversion.references(in: text, book: .init(), now: day, localZone: zone).first?.result
        }
        XCTAssertEqual(convert("2024-01-01 23:30 UTC"), "→ 2024-01-02 08:30")
        XCTAssertEqual(convert("3 PM GMT+05:30"), "→ 2024-01-01 18:30")
        XCTAssertEqual(convert("12:00 AM UTC"), "→ 2024-01-01 09:00")
        for text in ["09:30", "09:30 JST", "09:30 CST", "09:30 UTC+15", "25:00 UTC", "明天 09:30 UTC",
                     "2024-02-31 09:00 GMT"] { XCTAssertNil(convert(text), text) }
    }

    func testAmbiguousSymbolsPricesRangesAndDerivedUnitsAreNotGuessed() {
        for text in ["¥500", "$25", "25元", "20 pounds", "5 in 10", "Try 2", "USD 12,50",
                     "50 km/h", "60 miles per hour", "10–20 km", "10 - 20 USD", "3 ft³", "30°Celsius",
                     "20%", "A12", "10万日元", "Room 301", "1.200,50 EUR"] {
            XCTAssertTrue(ReferenceConversion.references(in: text, book: .init()).isEmpty, text)
        }
        var off = ReferenceRateBook()
        off.moneyEnabled = false
        off.unitsEnabled = false
        off.timesEnabled = false
        XCTAssertTrue(ReferenceConversion.references(in: "20 USD, 10 miles, 13:00 UTC", book: off).isEmpty)
    }

    #if os(iOS)
    @MainActor
    func testSimulatedRefreshSurvivesRelaunchAndFailedDownload() async throws {
        let suite = "DuoWave.Conversions." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let current = ReferenceConversion.dateText(Date(), zone: ReferenceConversion.utc, time: false)
        let fixture = Data(Self.xml(current).utf8)
        let store = ConversionStore(defaults: defaults, request: { fixture })
        XCTAssertFalse(store.hasUsableRates)
        await store.refresh()
        XCTAssertTrue(store.hasRate(for: "JPY"))
        XCTAssertNotNil(store.lastUpdated)
        let resumed = ConversionStore(defaults: defaults, request: { throw URLError(.notConnectedToInternet) })
        XCTAssertTrue(resumed.hasRate(for: "KRW"))
        await resumed.refresh()
        XCTAssertTrue(resumed.notice.contains("离线"))
        XCTAssertTrue(resumed.hasRate(for: "HKD"))
    }
    #endif
}
