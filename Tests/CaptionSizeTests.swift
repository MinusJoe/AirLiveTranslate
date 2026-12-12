import Foundation
import XCTest
@testable import AirPodsTranslator

final class CaptionSizeTests: XCTestCase {
    func testUpgradeKeepsExplicitLargeTextAndLaterUsesTheNewChoice() throws {
        let suite = "CaptionSizeTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        CaptionSize.prepare(in: defaults)
        XCTAssertNil(defaults.object(forKey: CaptionSize.key))
        XCTAssertEqual(CaptionSize.standard, 14)

        defaults.set(true, forKey: "captions.largeText")
        CaptionSize.prepare(in: defaults)
        XCTAssertEqual(defaults.integer(forKey: CaptionSize.key), 22)
        defaults.set(14, forKey: CaptionSize.key)
        CaptionSize.prepare(in: defaults)
        XCTAssertEqual(defaults.integer(forKey: CaptionSize.key), 14)
    }

    func testSavedSizesAreBoundedToTheControlsRange() throws {
        let suite = "CaptionSizeTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (saved, expected) in [(8, 13), (13, 13), (14, 14), (15, 15), (30, 30), (40, 30)] {
            defaults.set(saved, forKey: CaptionSize.key)
            CaptionSize.prepare(in: defaults)
            XCTAssertEqual(defaults.integer(forKey: CaptionSize.key), expected)
        }
    }
}
