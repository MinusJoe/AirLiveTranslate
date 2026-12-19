import Foundation
import XCTest
@testable import AirPodsTranslator

final class ConversationActionsTests: XCTestCase {
    private func entry(_ original: String, translation: String = "译文") -> DialogueEntry {
        DialogueEntry(id: UUID(), original: original, translated: translation, party: .guest(0),
                      sourceLanguage: .english, translatedLanguage: .chinese, partnerLanguage: .english)
    }

    private func minutes(_ count: Int = 3) -> MeetingMinutes {
        var result = MeetingMinutes()
        for n in 1...count {
            result.recordDialogue(entry("Turn \(n)"), at: Date(timeIntervalSince1970: Double(n)))
        }
        return result
    }

    func testLockedGuestRejectsAmbiguousAndOverlappingSpeech() {
        XCTAssertTrue(DialogueFocus.allows(.guest(2), mixed: false, locked: 2))
        XCTAssertTrue(DialogueFocus.allows(.wearer, mixed: false, locked: 2))
        XCTAssertTrue(DialogueFocus.allows(.unidentified, mixed: true, locked: nil))
        XCTAssertFalse(DialogueFocus.allows(.guest(1), mixed: false, locked: 2))
        XCTAssertFalse(DialogueFocus.allows(.guest(2), mixed: true, locked: 2))
        XCTAssertFalse(DialogueFocus.allows(.unidentified, mixed: false, locked: 2))
        XCTAssertFalse(DialogueFocus.allows(.languageSide(.chinese), mixed: false, locked: 2))
    }

    func testLockRejectsUnknownVoicesWithoutAllocatingGuestNumbers() {
        var gallery = VoiceGallery()
        var a = Array(repeating: Float(0), count: VoiceGallery.dimension)
        var b = a
        a[0] = 1
        b[1] = 1
        XCTAssertEqual(gallery.identify(a, owner: [], language: .english), .guest(0))
        XCTAssertEqual(gallery.identify(b, owner: [], language: .english, allowNewGuest: false), .unidentified)
        XCTAssertEqual(gallery.recognizedGuests, [0])
        XCTAssertEqual(gallery.identify(a, owner: [], language: .japanese, allowNewGuest: false), .guest(0))
        XCTAssertEqual(gallery.identify(b, owner: [], language: .english), .guest(1))
    }

    func testCacheExpiresAndEvictsWholeClips() {
        var cache = DialogueAudioCache(seconds: 1)
        let first = UUID(), second = UUID()
        cache.insert(Array(repeating: 0.25, count: 9_000), id: first, now: 4)
        cache.insert(Array(repeating: 0.5, count: 9_000), id: second, now: 4.1)
        XCTAssertNil(cache.clip(first, now: 4.2))
        XCTAssertEqual(cache.clip(second, now: 4.2)?.count, 9_000)
        XCTAssertNil(cache.clip(second, now: 5.2))
        cache.purge(now: 5.2)
        XCTAssertNil(cache.nextExpiry)
        cache.insert([1, 2, 3], id: first, now: 6)
        cache.discard(first)
        XCTAssertNil(cache.clip(first, now: 6))
        cache.insert([0.4], id: first, now: 7)
        cache.clear()
        XCTAssertNil(cache.clip(first, now: 7))
    }

    func testDeletingAndRestoringReindexesNotebookAndMinutes() throws {
        var log = minutes()
        var index = ListeningIndex()
        try index.save("What time?")
        _ = index.synchronize(log)
        let initial = log.lines
        let deleted = try XCTUnwrap(log.removeTurn(initial[1].id))
        _ = index.synchronize(log)
        XCTAssertEqual(index.rows, [initial[0], initial[2]])
        XCTAssertEqual(log.index(of: initial[2].id), 1)
        XCTAssertEqual(index.questions.count, 1)
        XCTAssertFalse(log.export(summary: nil).contains("Turn 2"))
        log.restoreTurn(deleted, at: 1)
        log.restoreTurn(deleted, at: 1)
        _ = index.synchronize(log)
        XCTAssertEqual(index.rows, initial)
        XCTAssertEqual(log.lines, initial)
        XCTAssertEqual(log.index(of: initial[2].id), 2)
        for item in initial { _ = log.removeTurn(item.id) }
        _ = index.synchronize(log)
        XCTAssertTrue(index.rows.isEmpty)
        XCTAssertNil(SavedDialogue(log))
    }

    func testResumeKeepsIdentityAndTextButDoesNotRestoreSpeakerVectors() throws {
        let record = try XCTUnwrap(SavedDialogue(minutes(212)))
        var resumed = MeetingMinutes(resuming: record)
        let visible = DialogueTranscript(resuming: record)
        XCTAssertEqual(resumed.id, record.id)
        XCTAssertEqual(resumed.lines.count, 212)
        XCTAssertEqual(visible.entries.count, 200)
        XCTAssertEqual(visible.entries.first?.original, "Turn 13")
        XCTAssertTrue(visible.entries.allSatisfy { $0.party == nil && $0.audioStarted && $0.savedSpeaker != nil })
        XCTAssertEqual(visible.entries.last?.participantLabel, record.turns.last?.speaker)
        resumed.recordDialogue(entry("Added"))
        XCTAssertEqual(SavedDialogue(resumed)?.turns.count, 213)
        XCTAssertEqual(SavedDialogue(resumed)?.started, record.started)
    }

    func testSuggestionsOnlyUseRecentOriginalsAndRespectContextOptOut() throws {
        var log = minutes(9)
        _ = log.removeTurn(log.lines[7].id)
        let context = DialogueAIInput(log, context: true)
        XCTAssertEqual(context.rows.map(\.text), ["Turn 3", "Turn 4", "Turn 5", "Turn 6", "Turn 7", "Turn 9"])
        XCTAssertFalse(try context.encoded().contains("译文"))
        XCTAssertEqual(DialogueAIInput(log, context: false).rows.map(\.text), ["Turn 9"])
    }

    func testExtractionRequiresExactEvidenceAndKeepsGlobalLineNumbers() throws {
        let input = DialogueAIInput(try XCTUnwrap(SavedDialogue(minutes(65))))
        let sections = try input.chunks()
        XCTAssertEqual(sections.count, 2)
        let response = FactResponse(items: [
            .init(number: 1, kind: "action", quote: "Turn 1"),
            .init(number: 65, kind: "action", quote: "Turn 65"),
            .init(number: 65, kind: "action", quote: "Turn 65"),
            .init(number: 64, kind: "hotel", quote: "made up"),
            .init(number: 63, kind: "unknown", quote: "Turn 63")
        ])
        XCTAssertEqual(sections[1].verified(response), [.init(number: 65, kind: .action, quote: "Turn 65")])
        XCTAssertEqual(DialogueFact(number: 1, kind: .address, quote: "South Road").itinerary?.address, "South Road")
        XCTAssertNil(DialogueFact(number: 1, kind: .amount, quote: "300").itinerary)
    }

    func testUndoDoesNotReactivateCancelledTranslationOrDuplicateSpeech() throws {
        var transcript = DialogueTranscript(existing: [])
        let text = GroupUtterance(text: "Wait", source: .english, embedding: nil, mixed: false)
        let route = GroupDirection(source: .english, partner: .english, party: .guest(0),
                                   enrolled: false, mixed: false)
        let id = transcript.addSpoken(text, translation: "", party: .guest(0), direction: route,
                                      partner: .english, pending: true)
        let removed = try XCTUnwrap(transcript.removeTurn(id))
        transcript.restoreTurn(removed, at: 0)
        transcript.restoreTurn(removed, at: 0)
        XCTAssertEqual(transcript.entries.count, 1)
        XCTAssertFalse(try XCTUnwrap(transcript.entries.first).translationPending)
    }

    func testFactsAndLegacyHistoryRoundTripWithoutAudio() throws {
        var saved = try XCTUnwrap(SavedDialogue(minutes()))
        saved.facts = [DialogueFact(number: 2, kind: .action, quote: "Turn 2")]
        saved.factsModel = "mock"
        let data = try JSONEncoder().encode(saved)
        XCTAssertEqual(try JSONDecoder().decode(SavedDialogue.self, from: data), saved)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["facts"] = nil
        old["factsModel"] = nil
        var rows = try XCTUnwrap(old["turns"] as? [[String: Any]])
        for i in rows.indices { rows[i]["incoming"] = nil }
        old["turns"] = rows
        let legacy = try JSONDecoder().decode(SavedDialogue.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(legacy.turns.count, 3)
        XCTAssertNil(legacy.facts)
        XCTAssertTrue(legacy.turns.allSatisfy { $0.meetingLine.isIncoming })
    }

    func testIslandSharesOnlyFreshExplicitlyEnabledFinalTranslations() {
        var row = entry("Secret")
        let date = Date()
        let future = date.addingTimeInterval(25)
        for mode in [LockScreenCaptions.off, .status] {
            XCTAssertNil(mode.dialoguePreview(row, expires: future, now: date))
        }
        let translation = LockScreenCaptions.translated.dialoguePreview(row, expires: future, now: date)
        XCTAssertNil(translation?.original)
        XCTAssertEqual(translation?.translated, row.translated)
        XCTAssertEqual(LockScreenCaptions.bilingual.dialoguePreview(row, expires: future, now: date)?.original, "Secret")
        XCTAssertNil(LockScreenCaptions.bilingual.dialoguePreview(row, expires: date, now: future))
        row.translationPending = true
        XCTAssertNil(LockScreenCaptions.bilingual.dialoguePreview(row, expires: future))
        row.translationPending = false
        row.savedSpeaker = "Guest A"
        XCTAssertNil(LockScreenCaptions.bilingual.dialoguePreview(row, expires: future))
    }

    #if os(iOS)
    @MainActor
    func testStaleActivityCannotStopAnotherSession() throws {
        let listener = TranslationViewModel()
        XCTAssertFalse(listener.dialogue.endFromActivity(UUID().uuidString))
        XCTAssertEqual(listener.dialogue.phase, .idle)
        XCTAssertFalse(listener.dialogue.cacheSpeech)
    }

    @MainActor
    func testResumedSessionOptOutRestoresOldRecord() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = DialogueHistoryStore(defaults: defaults, folder: folder)
        let log = minutes()
        store.begin(log.id)
        store.finish(log)
        await store.flush()
        let saved = try XCTUnwrap(store.conversations.first)
        var next = MeetingMinutes(resuming: saved)
        store.begin(next.id, resuming: saved)
        XCTAssertTrue(store.ids.isEmpty)
        next.recordDialogue(entry("Do not persist"))
        store.observe(next, force: true)
        await store.flush()
        defaults.set(false, forKey: "desk.saveHistory")
        store.disableCurrent()
        XCTAssertFalse(store.saves(next.id))
        store.finish(next)
        store.load(force: true)
        await store.flush()
        XCTAssertEqual(store.conversations, [saved])
    }
    #endif
}
