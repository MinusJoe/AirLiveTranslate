import Foundation
import XCTest
@testable import AirPodsTranslator

final class DialogueHistoryTests: XCTestCase {
    private func sample(_ text: String = "Two nights") -> MeetingMinutes {
        var minutes = MeetingMinutes()
        let row = DialogueEntry(id: UUID(), original: text, translated: "住两晚", party: .guest(0),
                                sourceLanguage: .english, translatedLanguage: .chinese, partnerLanguage: .english)
        minutes.recordDialogue(row, at: Date(timeIntervalSince1970: 1_800_000_000))
        return minutes
    }

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("DuoWave-" + UUID().uuidString, isDirectory: true)
    }

    func testOnlyFinalTextIsArchivedAndSearchWorksBothWays() throws {
        XCTAssertNil(SavedDialogue(MeetingMinutes()))
        var minutes = sample()
        let mine = DialogueEntry(id: UUID(), original: "明早退房", translated: "Check out tomorrow.",
                                 kind: .reply(.english), party: .wearer, sourceLanguage: .chinese,
                                 translatedLanguage: .english, partnerLanguage: .english)
        minutes.recordDialogue(mine)
        let snapshot = try XCTUnwrap(SavedDialogue(minutes))
        XCTAssertEqual(snapshot.id, minutes.id)
        XCTAssertEqual(snapshot.turns.count, 2)
        XCTAssertEqual(snapshot.started, minutes.lines[0].time)
        XCTAssertEqual(snapshot.preview(matching: ""), "住两晚")
        XCTAssertEqual(snapshot.preview(matching: "NIGHTS"), "Two nights")
        XCTAssertEqual(snapshot.preview(matching: "退房"), "明早退房")
        XCTAssertEqual(snapshot.preview(matching: "check out"), "Check out tomorrow.")
        XCTAssertNotNil(snapshot.preview(matching: "对方 A"))
        XCTAssertNil(snapshot.preview(matching: "missing"))
        let decoded = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(SavedDialogue.self, from: decoded), snapshot)
        let json = String(decoding: decoded, as: UTF8.self)
        for forbidden in ["embedding", "voiceprint", "audio", "listeningSnapshot", "credential", "questions"] {
            XCTAssertFalse(json.contains(forbidden))
        }
    }

    func testArchiveUsesMinutesBeyondTheTwoHundredVisibleTurns() throws {
        var minutes = MeetingMinutes()
        var timeline = DialogueTranscript(existing: [])
        for i in 0..<225 {
            timeline.addReply(original: "原文 \(i)", translated: "Line \(i)", kind: .reply(.english), language: .english)
            minutes.recordDialogue(try XCTUnwrap(timeline.entries.last))
        }
        XCTAssertEqual(timeline.entries.count, 200)
        let saved = try XCTUnwrap(SavedDialogue(minutes))
        XCTAssertEqual(saved.turns.count, 225)
        XCTAssertEqual(saved.turns.first?.original, "原文 0")
        XCTAssertEqual(saved.turns.last?.translation, "Line 224")
    }

    func testCorrectionsReplaceObsoleteTextAndKeepLanguageAndSpeaker() throws {
        var minutes = MeetingMinutes()
        let old = DialogueEntry(id: UUID(), original: "一泊", translated: "One night", kind: .reply(.english),
                                party: .wearer, sourceLanguage: .japanese, translatedLanguage: .english,
                                partnerLanguage: .english, homeLanguage: .japanese)
        minutes.recordDialogue(old)
        let new = DialogueEntry(id: UUID(), original: "二泊", translated: "Two nights",
                                kind: .correction(.english, replaces: old.id), sourceLanguage: .japanese,
                                translatedLanguage: .english, partnerLanguage: .english, homeLanguage: .japanese)
        minutes.recordDialogue(new)
        let result = try XCTUnwrap(SavedDialogue(minutes))
        XCTAssertEqual(result.turns.map(\.id), [new.id])
        XCTAssertEqual(result.turns.first?.primary, "二泊")
        XCTAssertEqual(result.turns.first?.speaker, "我 · 更正")
        XCTAssertEqual(result.turns.first?.home, AppLanguage.japanese.rawValue)
        XCTAssertNil(result.preview(matching: "One night"))
    }

    func testFileIsolationRelaunchAndSelectiveRemoval() async throws {
        let folder = directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = DialogueHistoryFiles(folder: folder)
        let empty = try await files.load()
        XCTAssertTrue(empty.items.isEmpty)
        var first = sample()
        let second = sample("Another session")
        _ = try await files.write(first)
        _ = try await files.write(second)
        first.setTranslation("更新后的译文", for: first.lines[0].id)
        _ = try await files.write(first)
        let otherFile = folder.appendingPathComponent("TranslationJournal.json")
        let sentinel = Data("unrelated".utf8)
        try sentinel.write(to: otherFile)
        let reopened = DialogueHistoryFiles(folder: folder)
        var list = try await reopened.load()
        XCTAssertEqual(list.items.count, 2)
        XCTAssertEqual(list.items.first(where: { $0.id == first.id })?.turns.first?.translation, "更新后的译文")
        let removed = await reopened.remove([first.id])
        XCTAssertEqual(removed, [first.id])
        list = try await reopened.load()
        XCTAssertEqual(list.items.map(\.id), [second.id])
        _ = await reopened.remove(Set(list.items.map(\.id)))
        list = try await reopened.load()
        XCTAssertTrue(list.items.isEmpty)
        XCTAssertEqual(try Data(contentsOf: otherFile), sentinel)
    }

    func testOneDamagedRecordDoesNotHideOrOverwriteTheOthers() async throws {
        let folder = directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = DialogueHistoryFiles(folder: folder)
        let valid = sample()
        _ = try await files.write(valid)
        let bad = UUID()
        let broken = folder.appendingPathComponent(bad.uuidString + ".json")
        try Data("broken".utf8).write(to: broken)
        let list = try await files.load()
        XCTAssertEqual(list.unreadable, [bad])
        XCTAssertEqual(list.items.map(\.id), [valid.id])
        _ = await files.remove([valid.id])
        XCTAssertEqual(try Data(contentsOf: broken), Data("broken".utf8))
    }

    #if os(iOS)
    @MainActor
    func testRunningCheckpointIsHiddenAndDeletedTurnsNeverResurface() async throws {
        let folder = directory()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = DialogueHistoryStore(defaults: defaults, folder: folder)
        var first = sample()
        store.begin(first.id)
        store.observe(first)
        store.load()
        await store.flush()
        XCTAssertTrue(store.ids.isEmpty)
        let recovered = DialogueHistoryStore(defaults: defaults, folder: folder)
        recovered.load()
        await recovered.flush()
        XCTAssertEqual(recovered.ids, [first.id])
        store.finish(first)
        first.setTranslation("两晚", for: first.lines[0].id)
        store.observe(first)
        await store.flush()
        XCTAssertEqual(store.conversations.count, 1)
        XCTAssertEqual(store.conversations.first?.turns.first?.translation, "两晚")
        let removed = await store.remove([first.id])
        XCTAssertEqual(removed, [first.id])
        store.observe(first, force: true)
        store.load(force: true)
        await store.flush()
        XCTAssertTrue(store.ids.isEmpty)
    }

    @MainActor
    func testClearDoesNotAffectActiveConversationOrNewerOnes() async throws {
        let folder = directory()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = DialogueHistoryStore(defaults: defaults, folder: folder)
        let first = sample()
        store.begin(first.id)
        store.finish(first)
        await store.flush()
        let confirmed = store.ids
        let second = sample("Present")
        store.begin(second.id)
        store.observe(second)
        let removed = await store.remove(confirmed.union([second.id]))
        XCTAssertEqual(removed, [first.id])
        store.finish(second)
        store.load(force: true)
        await store.flush()
        XCTAssertEqual(store.ids, [second.id])
        let third = sample("Future")
        store.begin(third.id)
        store.finish(third)
        _ = await store.remove(confirmed)
        await store.flush()
        XCTAssertEqual(store.ids, [second.id, third.id])
    }

    @MainActor
    func testOptOutAndEmptySessionsDoNotCreateRecords() async throws {
        let folder = directory()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = DialogueHistoryStore(defaults: defaults, folder: folder)
        let empty = MeetingMinutes()
        store.begin(empty.id)
        store.finish(empty)
        let first = sample()
        store.begin(first.id)
        store.observe(first)
        defaults.set(false, forKey: "desk.saveHistory")
        store.disableCurrent()
        store.finish(first)
        let next = sample()
        store.begin(next.id)
        defaults.set(true, forKey: "desk.saveHistory")
        store.finish(next)
        store.load(force: true)
        await store.flush()
        XCTAssertTrue(store.ids.isEmpty)
    }
    #endif
}
