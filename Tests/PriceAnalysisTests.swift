import Foundation
import XCTest
@testable import AirPodsTranslator

final class PriceAnalysisTests: XCTestCase {
    func testContextAndStableSourceMappingSurviveFiltering() throws {
        let scan = PriceScan(lines: ["抹茶セット ￥１，２８０\n税込", "Tel: +81 90 1111 2222", "members only"], receipt: false)
        let request = PriceAnalysisRequest(scan: scan)
        XCTAssertEqual(request.lines.map(\.number), [1, 2, 4])
        XCTAssertEqual(scan.choices.first?.lineNumber, 1)
        XCTAssertEqual(scan.choices.first?.amount, 1280)
        XCTAssertEqual(request.hints.map(\.id), [2, 4])
        let chosen = request.excluding([1, 2])
        let input = try chosen.input()
        XCTAssertFalse(input.contains("1280"))
        XCTAssertFalse(input.contains("1111"))
        XCTAssertEqual(chosen.lines.map(\.number), [4])
        XCTAssertThrowsError(try chosen.excluding([4]).input())
    }

    func testReceiptAndLikelyPrivateIdentifiersAreNotAnalysisInput() {
        let lines = ["Coffee $8", "account 17", "https://order.invalid", "me@example.com", "卡号 1111",
                     "4111 1111 1111 1111", "订单号 ABC", "客人姓名"]
        XCTAssertTrue(PriceAnalysisRequest(scan: PriceScan(lines: lines, receipt: true)).lines.isEmpty)
        let menu = PriceAnalysisRequest(scan: PriceScan(lines: lines, receipt: false))
        XCTAssertEqual(menu.lines.map(\.text), ["Coffee $8"])
    }

    func testRejectUnselectedSourcesDuplicateAnswersAndNewAmounts() throws {
        let request = PriceAnalysisRequest(scan: PriceScan(lines: ["Tea €8", "20% off", "Private"], receipt: false)).excluding([3])
        let raw = """
        {"items":[
          {"number":1,"meaning":"售价88元"},
          {"number":2,"meaning":"可优惠20%"},
          {"number":2,"meaning":"重复说明"},
          {"number":1,"meaning":"茶"},
          {"number":3,"meaning":"未勾选"},
          {"number":99,"meaning":"缺少来源"}
        ]}
        """
        let answers = try request.decode(raw)
        XCTAssertEqual(answers.map(\.meaning), ["茶", "可优惠20%"])
        XCTAssertEqual(answers.first?.source.text, "Tea €8")
        XCTAssertThrowsError(try request.decode(#"{"items":[{"number":1,"meaning":"应付总额为8"}]}"#))
        XCTAssertThrowsError(try request.decode(#"{"items":[{"number":2,"meaning":"优惠50%"}]}"#))
        XCTAssertThrowsError(try request.decode("not json"))
        XCTAssertThrowsError(try request.decode(String(repeating: "X", count: 25_000)))
    }

    func testLocalHintsRemainSeparateAndInputIsBounded() {
        let scan = PriceScan(lines: ["税抜 800円", "不含税", "Service charge", "Members only"] +
                             Array(repeating: "Vanilla waffle €4", count: 100), receipt: false)
        let request = PriceAnalysisRequest(scan: scan)
        XCTAssertTrue(request.limited)
        XCTAssertEqual(request.lines.count, 18)
        XCTAssertEqual(request.hints.map(\.meaning), ["标价未含税", "标价未含税", "请核对服务费是否另收", "请核对会员条件"])
    }

    #if os(iOS)
    @MainActor
    func testRevokedOnlineSelectionStopsBeforeCredentialAccess() async {
        let request = PriceAnalysisRequest(scan: PriceScan(lines: ["Tea $8"], receipt: false))
        let service = MeetingConnection(baseURL: "https://example.invalid/prices", model: "mock")
        do {
            _ = try await PriceAnalysisService.online(request, confirmed: service, allowed: { false })
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
    #endif
}
