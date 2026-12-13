import Foundation
import XCTest
@testable import AirPodsTranslator

final class DialogueListeningTests: XCTestCase {
    private func entry(_ guest: Int) -> DialogueEntry {
        DialogueEntry(id: UUID(), original: "A double room", translated: "双人房", party: .guest(guest),
                      sourceLanguage: .english, translatedLanguage: .chinese, partnerLanguage: .english,
                      heardAtUptime: ProcessInfo.processInfo.systemUptime)
    }

    private func item(_ row: DialogueEntry, manual: Bool = false) -> DialogueEarItem {
        DialogueEarItem(id: row.id, text: row.translated, language: .chinese, manual: manual)
    }

    func testFocusFiltersOnlyAutomaticSpeechAndCanChangeWithAlreadyQueuedItems() {
        let a = entry(0), b = entry(1)
        let queue = [item(a), item(b), item(b, manual: true)]
        func accepted(_ focus: Int?) -> [UUID] {
            queue.filter { $0.allowed(for: $0.id == a.id ? a : b, focusedGuest: focus) }.map(\.id)
        }
        XCTAssertEqual(accepted(nil), [a.id, b.id, b.id])
        XCTAssertEqual(accepted(0), [a.id, b.id])
        XCTAssertEqual(accepted(1), [b.id, b.id])
        XCTAssertEqual(b.playback(in: .phone), .phoneSpeaker(.chinese))
        XCTAssertEqual(b.playback(in: .headphones), .earpiece(.chinese))
    }

    func testSpeakerMenuContainsOnlyCurrentGuestsAndKeepsSelectedGuestAcrossTrimming() {
        var me = entry(0), unknown = entry(1), mixed = entry(2)
        me.party = .wearer
        unknown.party = .unidentified
        mixed.overlapping = true
        let rows = [me, unknown, mixed, entry(4), entry(3), entry(3)]
        XCTAssertEqual(DialogueEarItem.guests(in: rows, retaining: nil), [3, 4])
        XCTAssertEqual(DialogueEarItem.guests(in: rows, retaining: 0), [0, 3, 4])
        XCTAssertEqual(DialogueEarItem.guests(in: [], retaining: nil), [])
        XCTAssertFalse(item(unknown).allowed(for: unknown, focusedGuest: 0))
        XCTAssertFalse(item(mixed).allowed(for: mixed, focusedGuest: 2))
        XCTAssertTrue(item(mixed, manual: true).allowed(for: mixed, focusedGuest: 2))
        XCTAssertFalse(item(me).allowed(for: me, focusedGuest: nil))
    }

    func testReassignmentChecksCurrentSpeakerAndCannotReplayReplacedOrPartialText() {
        var row = entry(0)
        let queued = item(row)
        let manual = item(row, manual: true)
        row.party = .guest(1)
        row.manuallyAssigned = true
        XCTAssertFalse(queued.allowed(for: row, focusedGuest: 0))
        XCTAssertFalse(queued.allowed(for: row, focusedGuest: 1))
        XCTAssertTrue(queued.allowed(for: row, focusedGuest: nil))
        row.audioStarted = true
        XCTAssertFalse(row.mayAutoPlayAfterAssignment(on: .headphones))
        XCTAssertTrue(manual.allowed(for: row, focusedGuest: 0))
        row.translationPending = true
        XCTAssertFalse(manual.allowed(for: row, focusedGuest: nil))
        row.translationPending = false
        row.translated = "一间双人房"
        XCTAssertFalse(manual.allowed(for: row, focusedGuest: nil))
        row.supersededBy = UUID()
        XCTAssertFalse(item(row, manual: true).allowed(for: row, focusedGuest: nil))
        XCTAssertFalse(queued.allowed(for: nil, focusedGuest: nil))
    }

    func testManualLabelIsNotAnEnrollmentAndFutureVoicesCannotStealIt() {
        var gallery = VoiceGallery()
        XCTAssertEqual(gallery.identify(nil, owner: [], language: .english), .unidentified)
        var edited = entry(0)
        edited.manuallyAssigned = true
        gallery.reserveManualLabel(.guest(0), for: edited.id)
        XCTAssertTrue(gallery.recognizedGuests.isEmpty)
        XCTAssertTrue(DialogueEarItem.guests(in: [edited], retaining: nil).isEmpty)

        var voice = [Float](repeating: 0, count: VoiceGallery.dimension)
        voice[0] = 1
        XCTAssertEqual(gallery.identify(voice, owner: [], language: .english), .guest(1))
        XCTAssertEqual(gallery.identify(voice, owner: [], language: .korean), .guest(1))
        XCTAssertEqual(gallery.recognizedGuests, [1])
        let actual = entry(1)
        XCTAssertEqual(DialogueEarItem.guests(in: [edited, actual], retaining: nil), [1])
        XCTAssertFalse(item(edited).allowed(for: edited, focusedGuest: 0))
        XCTAssertTrue(item(edited, manual: true).allowed(for: edited, focusedGuest: 1))
        XCTAssertTrue(item(actual).allowed(for: actual, focusedGuest: 1))

        // A new conversation clears both voice features and manual reservations.
        gallery = VoiceGallery()
        XCTAssertEqual(gallery.identify(voice, owner: [], language: .english), .guest(0))
    }

    func testPendingCorrectionTemporarilyReservesOnlyUnmatchedNumbers() {
        var gallery = VoiceGallery()
        var a = [Float](repeating: 0, count: VoiceGallery.dimension)
        var b = a
        a[0] = 1
        b[1] = 1
        XCTAssertEqual(gallery.identify(a, owner: [], language: .english, pendingLabels: [.guest(0)]), .guest(1))
        XCTAssertEqual(gallery.identify(a, owner: [], language: .english, pendingLabels: [.guest(1)]), .guest(1))
        // A cancelled correction must make the number available again.
        XCTAssertEqual(gallery.identify(b, owner: [], language: .english), .guest(0))
        gallery.reserveManualLabel(.guest(1), for: UUID())
        XCTAssertEqual(gallery.identify(a, owner: [], language: .english), .guest(1))
        XCTAssertEqual(gallery.recognizedGuests, [0, 1])
        for index in 2..<8 { gallery.reserveManualLabel(.guest(index), for: UUID()) }
        var extra = b
        extra[1] = 0
        extra[2] = 1
        XCTAssertEqual(gallery.identify(extra, owner: [], language: .english), .unidentified)
    }

    func testRepeatedCorrectionsDoNotExhaustGuestNumbersOrEraseAnotherManualRow() {
        var gallery = VoiceGallery()
        let first = UUID(), second = UUID()
        gallery.reserveManualLabel(.guest(0), for: first)
        for index in 0..<8 { gallery.reserveManualLabel(.guest(index), for: second) }
        gallery.reserveManualLabel(.wearer, for: second)
        var voice = [Float](repeating: 0, count: VoiceGallery.dimension)
        voice[0] = 1
        XCTAssertEqual(gallery.identify(voice, owner: [], language: .english), .guest(1))
    }

    func testAutomaticQueueRechecksAgeButDoesNotCutOffPlayingOrExplicitAudio() throws {
        var row = entry(0)
        row.heardAtUptime = 8
        let automatic = item(row)
        XCTAssertTrue(automatic.allowed(for: row, focusedGuest: 0, now: 8.1))
        XCTAssertTrue(automatic.allowed(for: row, focusedGuest: 0, now: 23))
        // Four earlier six-second utterances can delay this item until t=24.
        XCTAssertFalse(automatic.allowed(for: row, focusedGuest: 0, now: 24))
        XCTAssertFalse(automatic.allowed(for: row, focusedGuest: nil, now: 7))
        XCTAssertFalse(automatic.allowed(for: row, focusedGuest: nil, now: .nan))
        XCTAssertTrue(automatic.matches(row: row, focusedGuest: 0))
        XCTAssertTrue(item(row, manual: true).allowed(for: row, focusedGuest: 1, now: 120))

        var history = DialogueTranscript(existing: [])
        let speech = GroupUtterance(text: "Hello", source: .english, embedding: nil, mixed: false)
        let id = history.addSpoken(speech, translation: "", party: .unidentified,
                                   direction: nil, partner: .english, heardAt: 8)
        let edited = try XCTUnwrap(history.reassign(id, to: .guest(1), source: .english, translation: "你好"))
        XCTAssertEqual(edited.heardAtUptime, 8)
        XCTAssertTrue(item(edited).allowed(for: edited, focusedGuest: nil, now: 15))
        XCTAssertFalse(item(edited).allowed(for: edited, focusedGuest: nil, now: 24))
    }

    func testOverlapUsesLongestActiveIntervalAndIgnoresSmallAlignmentJitter() {
        XCTAssertTrue(DialogueSpeakerOverlap.detected([(0, 0, 2), (0, 0.5, 1), (1, 1.2, 3)]))
        XCTAssertFalse(DialogueSpeakerOverlap.detected([(0, 0, 2), (0, 0.5, 1), (1, 1.91, 3)]))
        XCTAssertFalse(DialogueSpeakerOverlap.detected([(0, 0, 1), (0, 0.5, 2)]))
    }

    func testPreviewIsPresentationOnlyAndInvalidatedOnRevisionPauseOrHandoff() throws {
        var row = entry(0)
        row.translationPending = true
        row.translated = ""
        let capture = UUID()
        let job = DialogueTranslationJob(id: row.id, original: row.original, pair: .standard,
                                         capture: capture, automaticHeadphones: true, queuedAt: 0)
        var minutes = MeetingMinutes()
        minutes.recordDialogue(row)
        func preview(_ active: UUID?, reassigning: Bool = false) -> DialogueTranslationPreview? {
            DialogueTranslationPreview(" 双人 ", job: job, current: row, activeCapture: active, reassigning: reassigning)
        }
        let draft = try XCTUnwrap(preview(capture))
        XCTAssertEqual(draft.counterText(for: row, language: .chinese), "双人")
        XCTAssertNil(draft.counterText(for: row, language: .english))
        XCTAssertNil(row.playback(in: .headphones))
        XCTAssertNil(row.playback(in: .phone))
        XCTAssertEqual(minutes.lines.first?.translated, "")
        XCTAssertNil(preview(nil))
        XCTAssertNil(preview(UUID()))
        XCTAssertNil(preview(capture, reassigning: true))
        row.translatedLanguage = .japanese
        XCTAssertNil(preview(capture))
        row.translatedLanguage = .chinese
        row.supersededBy = UUID()
        XCTAssertNil(preview(capture))
        row.supersededBy = nil
        row.translationPending = false
        row.translated = "双人房"
        XCTAssertNil(draft.counterText(for: row, language: .chinese))
        XCTAssertNil(preview(capture))
        minutes.completeDialogueTranslation(job, text: row.translated)
        XCTAssertEqual(minutes.lines.first?.translated, "双人房")
    }

    #if os(iOS)
    @MainActor
    func testFreshDialogueUsesSelectedProfileDirectlyButReplacementStillNeedsConfirmation() throws {
        let suite = "DuoWave.DirectStart." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let listener = TranslationViewModel(defaults: defaults)
        let coordinator = listener.dialogue
        let fresh = coordinator.startRequest
        XCTAssertFalse(fresh.needsConfirmation)
        XCTAssertTrue(DialogueCoordinator.StartRequest(profile: fresh.profile, replacing: UUID()).needsConfirmation)
        let online = TranslationProfile(connection: MeetingConnection(baseURL: "https://example.invalid/v1", model: "fast"),
                                        instructions: "", automaticFallback: true)
        XCTAssertFalse(DialogueCoordinator.StartRequest(profile: online, replacing: nil).needsConfirmation)
        XCTAssertTrue(DialogueCoordinator.StartRequest(profile: online, replacing: UUID()).needsConfirmation)
        coordinator.start(approved: fresh.profile, replacing: UUID())
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertFalse(listener.dialogueOwnsAudio)
    }

    @MainActor
    func testChangedTranslationProfileCannotReuseAnEarlierConfirmation() throws {
        let suite = "DuoWave.DialogueApproval." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let listener = TranslationViewModel(defaults: defaults)
        let coordinator = listener.dialogue
        let outdated = TranslationProfile(connection: MeetingConnection(), instructions: "旧指令", automaticFallback: true)
        coordinator.start(approved: outdated)
        XCTAssertTrue(coordinator.phase == .idle)
        XCTAssertFalse(listener.dialogueOwnsAudio)
        XCTAssertTrue(coordinator.message.contains("重新确认"))
    }
    #endif
}
