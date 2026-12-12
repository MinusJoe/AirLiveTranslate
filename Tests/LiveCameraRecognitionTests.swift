import XCTest
@testable import AirPodsTranslator

final class LiveCameraRecognitionTests: XCTestCase {
    func testAStationarySignNeedsOnlyOneEventAndOneTranslation() throws {
        var ocr = LiveCameraRecognition()
        ocr.observe("  Check\n in   here ", at: 0)
        XCTAssertNil(ocr.request(at: 0.39))
        ocr.observe("Check in here", at: 0.39)
        let first = try XCTUnwrap(ocr.request(at: 0.41))
        XCTAssertEqual(first.text, "Check in here")
        XCTAssertEqual(ocr.display, .reading(first.text))
        XCTAssertNil(ocr.request(at: 2))
        XCTAssertTrue(ocr.complete(first, translated: "在这里办理入住"))
        XCTAssertFalse(ocr.complete(first, translated: "过期"))
        for tick in 3...20 {
            ocr.observe("Check  in here", at: Double(tick))
            XCTAssertNil(ocr.request(at: Double(tick)))
        }
        XCTAssertEqual(ocr.display, .result(original: first.text, translated: "在这里办理入住"))
    }

    func testUnstableTextIsNeverSentAndFlightIsBoundedToLatestReading() throws {
        var ocr = LiveCameraRecognition()
        ocr.observe("Rental", at: 0)
        ocr.observe("Rental car", at: 0.32)
        XCTAssertNil(ocr.request(at: 0.6))
        let first = try XCTUnwrap(ocr.request(at: 0.8))
        XCTAssertTrue(ocr.isCurrent(first))
        ocr.observe("Not the exit", at: 1)
        XCTAssertFalse(ocr.isCurrent(first), "Late model tokens must not appear over a different sign.")
        XCTAssertNil(ocr.request(at: 1.5))
        XCTAssertNil(ocr.pending, "Release the old task even while the request throttle is active.")
        ocr.observe("Exit only", at: 2)
        let next = try XCTUnwrap(ocr.request(at: 2.5))
        XCTAssertFalse(ocr.complete(first, translated: "租车"))
        XCTAssertEqual(ocr.display, .reading("Exit only"))
        XCTAssertEqual(next.text, "Exit only")
        XCTAssertTrue(ocr.isCurrent(next))
        ocr.observe(nil, at: 2.7)
        XCTAssertFalse(ocr.isCurrent(next))
        XCTAssertFalse(ocr.complete(next, translated: "仅出口"))
        XCTAssertEqual(ocr.display, .searching)
        XCTAssertNil(ocr.request(at: 10))
    }

    func testStableReplacementPreemptsSlowRequestWithoutWaitingForItsCompletion() throws {
        var ocr = LiveCameraRecognition()
        ocr.observe("Stop", at: 0)
        let old = try XCTUnwrap(ocr.request(at: 0.5))
        ocr.observe("Entrance", at: 1.3)
        XCTAssertNil(ocr.request(at: 1.6))
        XCTAssertEqual(ocr.pending, old)
        let replacement = try XCTUnwrap(ocr.request(at: 1.8))
        XCTAssertFalse(ocr.isCurrent(old))
        XCTAssertFalse(ocr.complete(old, translated: nil))
        XCTAssertEqual(ocr.pending, replacement)
        XCTAssertTrue(ocr.complete(replacement, translated: "入口"))
        XCTAssertEqual(ocr.display, .result(original: "Entrance", translated: "入口"))
    }

    func testFlickerDoesNotSendAgainAndStableCachedOrEmptySceneRetiresOldWork() throws {
        var ocr = LiveCameraRecognition()
        ocr.observe("Gate", at: 0)
        let gate = try XCTUnwrap(ocr.request(at: 0.5))
        XCTAssertTrue(ocr.complete(gate, translated: "登机口"))
        ocr.observe("Exit", at: 1)
        let exit = try XCTUnwrap(ocr.request(at: 1.5))
        ocr.observe(nil, at: 2)
        XCTAssertNil(ocr.request(at: 2.2))
        ocr.observe("Exit", at: 2.3)
        XCTAssertNil(ocr.request(at: 3))
        XCTAssertTrue(ocr.isCurrent(exit))
        ocr.observe("Gate", at: 3.1)
        XCTAssertNil(ocr.request(at: 3.6))
        XCTAssertNil(ocr.pending)
        XCTAssertEqual(ocr.display, .result(original: "Gate", translated: "登机口"))
        ocr.observe("Exit", at: 4)
        let other = try XCTUnwrap(ocr.request(at: 4.5))
        XCTAssertFalse(ocr.complete(exit, translated: "旧译文"))
        XCTAssertTrue(ocr.isCurrent(other))
        ocr.observe(nil, at: 5)
        XCTAssertNil(ocr.request(at: 5.5))
        XCTAssertNil(ocr.pending)
        XCTAssertFalse(ocr.complete(other, translated: "出口"))
    }

    func testAmountsNegationAndMixedCaseStayDistinctAndRequestsAreRateLimited() throws {
        var ocr = LiveCameraRecognition()
        let signs = ["Parking $12", "Parking $120", "Parking $12.50", "No parking $12.50", "NO PARKING $12.50"]
        for (index, sign) in signs.enumerated() {
            let t = Double(index)
            ocr.observe(sign, at: t)
            XCTAssertNil(ocr.request(at: t + 0.2))
            if index != 0 { XCTAssertNil(ocr.request(at: t + 0.45)) }
            let request = try XCTUnwrap(ocr.request(at: t + 0.5))
            XCTAssertEqual(request.text, sign)
            XCTAssertTrue(ocr.complete(request, translated: String(index)))
        }
        ocr.observe(signs[0], at: 6)
        XCTAssertNil(ocr.request(at: 6.5))
        XCTAssertEqual(ocr.display, .result(original: signs[0], translated: "0"))
    }

    func testDropOversizedReadingsInsteadOfSendingATruncatedMessage() {
        var ocr = LiveCameraRecognition()
        ocr.observe(String(repeating: "入", count: LiveCameraRecognition.characterLimit + 1), at: 1)
        XCTAssertEqual(ocr.display, .oversized)
        XCTAssertNil(ocr.request(at: 2))
        ocr.observe("  \n", at: 3)
        XCTAssertEqual(ocr.display, .searching)
        XCTAssertNil(ocr.request(at: 4))
    }

    func testStopDropsCacheAndRejectsAnOldResultForTheSameText() throws {
        var ocr = LiveCameraRecognition()
        ocr.observe("Entrance", at: 0)
        let first = try XCTUnwrap(ocr.request(at: 0.5))
        ocr = LiveCameraRecognition()
        ocr.observe("Entrance", at: 1)
        let second = try XCTUnwrap(ocr.request(at: 1.5))
        XCTAssertFalse(ocr.complete(first, translated: "旧结果"))
        XCTAssertTrue(ocr.complete(second, translated: "入口"))
        ocr = LiveCameraRecognition()
        ocr.observe("Entrance", at: 3)
        XCTAssertNotNil(ocr.request(at: 3.5))
    }

    func testOnlyTheMostRecentSixteenTranslationsRemainInMemory() throws {
        var ocr = LiveCameraRecognition()
        for index in 0...16 {
            ocr.observe("Gate " + String(index), at: Double(index))
            let request = try XCTUnwrap(ocr.request(at: Double(index) + 0.5))
            XCTAssertTrue(ocr.complete(request, translated: "登机口 " + String(index)))
        }
        ocr.observe("Gate 1", at: 17)
        XCTAssertNil(ocr.request(at: 17.5))
        XCTAssertEqual(ocr.display, .result(original: "Gate 1", translated: "登机口 1"))
        ocr.observe("Gate 0", at: 18)
        XCTAssertNotNil(ocr.request(at: 18.5))
    }

    func testUncertainLanguageDoesNotRepeatUntilTheItemChanges() throws {
        var ocr = LiveCameraRecognition()
        ocr.observe("ABC", at: 0)
        let request = try XCTUnwrap(ocr.request(at: 0.5))
        XCTAssertTrue(ocr.complete(request, translated: nil))
        XCTAssertNil(ocr.request(at: 10))
        XCTAssertEqual(ocr.display, .result(original: "ABC", translated: nil))
    }
}
