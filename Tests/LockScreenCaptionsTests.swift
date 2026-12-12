import Foundation
import XCTest
@testable import AirPodsTranslator

final class LockScreenCaptionsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 100)
    private func caption(_ text: String = "欢迎入住") -> Caption {
        var row = Caption(id: UUID(), original: "Welcome", targetLanguage: .chinese, sourceLanguage: .english)
        row.translated = text
        row.status = .readyToSpeak
        return row
    }

    func testStatusAndOffDoNotPutPrivateTextInActivityState() throws {
        let name = "DuoWave.LockScreen." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(LockScreenCaptions.restored(from: defaults), .status)
        defaults.set("unknown", forKey: "live.lockCaptions")
        XCTAssertEqual(LockScreenCaptions.restored(from: defaults), .status)
        let row = caption()
        for option in [LockScreenCaptions.status, .off] {
            XCTAssertNil(option.preview(in: [row], expiresByID: [row.id: now.addingTimeInterval(45)], now: now))
        }
    }

    func testOnlyConfirmedCurrentSessionTextCanAppear() throws {
        let older = caption("旧会话")
        let live = caption()
        var draft = caption("不可显示")
        draft.isProvisional = true
        let expiry = now.addingTimeInterval(45)
        let rows = [older, live, draft]
        let ids = [live.id: expiry, draft.id: expiry]
        let translated = try XCTUnwrap(LockScreenCaptions.translated.preview(in: rows, expiresByID: ids, now: now))
        XCTAssertEqual(translated.translated, live.translated)
        XCTAssertNil(translated.original)
        let both = try XCTUnwrap(LockScreenCaptions.bilingual.preview(in: rows, expiresByID: ids, now: now))
        XCTAssertEqual(both.original, live.original)
        XCTAssertEqual(both.source, .english)
        XCTAssertEqual(both.expires, expiry)
        XCTAssertNil(LockScreenCaptions.bilingual.preview(in: rows, expiresByID: [:], now: now))
        XCTAssertNil(LockScreenCaptions.bilingual.preview(in: rows, expiresByID: ids, now: expiry))
        for status in [CaptionStatus.superseded, .unconfirmed, .waiting, .translating, .originalOnly] {
            var withdrawn = live
            withdrawn.status = status
            XCTAssertNil(LockScreenCaptions.bilingual.preview(in: [withdrawn], expiresByID: ids, now: now))
        }
    }

    func testActivityClippingPreservesGraphemesAndRemovesControlCharacters() {
        let result = LockScreenCaptions.clip(" \n你好\t  欢迎\r\n")
        XCTAssertEqual(result, "你好 欢迎")
        let long = LockScreenCaptions.clip(String(repeating: "🏨👨‍👩‍👧‍👦汉字", count: 200))
        XCTAssertLessThanOrEqual(long.utf8.count, 360)
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertFalse(long.contains("�"))
    }

    #if os(iOS)
    @MainActor
    func testNoActivityStartsOnPreferenceChangeWhenPaused() throws {
        let name = "DuoWave.LockDisplay." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = TranslationViewModel(defaults: defaults)
        model.selectLockDisplay(.bilingual)
        XCTAssertEqual(TranslationViewModel(defaults: defaults).lockScreenCaptions, .bilingual)
        XCTAssertFalse(model.inputActive)
        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(model.activityNotice.isEmpty)
        let legacy = try JSONDecoder().decode(ListeningActivityAttributes.ContentState.self,
                                              from: Data(#"{"phase":"listening"}"#.utf8))
        XCTAssertNil(legacy.original)
        XCTAssertNil(legacy.translated)
        var current = legacy
        current.original = LockScreenCaptions.clip(String(repeating: "\"\\", count: 400))
        current.translated = current.original
        current.direction = "English → 中文"
        current.pending = 98
        XCTAssertLessThan(try JSONEncoder().encode(current).count, 3000)
    }

    @MainActor
    func testDifferentiateMissingForegroundShortcutFromWidgetActions() throws {
        let key = "ForegroundListeningIntent"
        func data(_ exported: Bool, _ listed: Bool) throws -> Data {
            let actions: [String: Any] = exported ? [key: [String: Any]()] : [:]
            return try JSONSerialization.data(withJSONObject: ["actions":actions,
                "autoShortcuts":listed ? [["actionIdentifier": key]] : []])
        }
        XCTAssertEqual(ListeningControlStatus.foregroundStatus(data: try data(false, false)), "未找到前台指令")
        XCTAssertEqual(ListeningControlStatus.foregroundStatus(data: try data(true, false)), "未注册为快捷指令")
        XCTAssertEqual(ListeningControlStatus.foregroundStatus(data: try data(true, true)), "已找到")
    }
    #endif
}
