import Foundation
import XCTest
@testable import AirPodsTranslator

final class RepairSelectionTests: XCTestCase {
    private func caption(_ original: String, source: AppLanguage = .english) -> Caption {
        var row = Caption(id: UUID(), original: original, sourceLanguage: source)
        row.translated = "原有译文"
        row.status = .complete
        return row
    }

    func testOnlyAdjacentFinalLinesWithMatchingDirectionAreEligible() throws {
        var previous = caption("At the front desk")
        let middle = caption("A suit for the night")
        let next = caption("Two beds please")
        let other = caption("次の駅", source: .japanese)
        func select(_ rows: [Caption]) throws -> RepairSelection {
            try XCTUnwrap(RepairSelection.select(rows, id: middle.id, tool: .live, extract: { $0.repairLine }))
        }
        let full = try select([previous, middle, next])
        XCTAssertEqual(full.previous, previous.original)
        XCTAssertEqual(full.next, next.original)
        let off = full.request(mode: .correct, edited: "", useContext: false)
        XCTAssertNil(off.previous)
        XCTAssertNil(off.next)
        previous.isProvisional = true
        let blocked = try select([next, previous, middle, other, next])
        XCTAssertNil(blocked.previous)
        XCTAssertNil(blocked.next)
        XCTAssertNil(previous.repairLine)
        for status in [CaptionStatus.waiting, .translating, .unconfirmed, .superseded] {
            var row = middle
            row.status = status
            XCTAssertNil(row.repairLine)
        }
    }

    func testAdoptingARepairDoesNotPlayItAndInvalidatesStaleResults() throws {
        var row = caption("A suit for the night")
        row.replayStatus = .completed
        row.lastReplayAt = Date()
        row.status = .speaking
        let request = try XCTUnwrap(row.repairLine)
        let result = CaptionRepairCandidate(original: "A suite for the night", translated: "住一晚套房", warnings: [])
        XCTAssertTrue(row.adopt(result, for: request))
        XCTAssertEqual(row.status, .corrected)
        XCTAssertEqual(row.replayStatus, .never)
        XCTAssertNil(row.lastReplayAt)
        XCTAssertTrue(ReplayPolicy.needsCatchUp(row))
        XCTAssertFalse(row.adopt(result, for: request))
        XCTAssertEqual(row.id, request.id)
        XCTAssertEqual(row.original, result.original)
        XCTAssertEqual(row.repairRevision, 1)
        var stale = caption("A suit for the night")
        let previous = try XCTUnwrap(stale.repairLine)
        stale.status = .superseded
        XCTAssertFalse(stale.adopt(result, for: previous))
    }

    func testMeetingRepairKeepsOrderAndTimeButRequiresANewSummary() throws {
        let origin = Date(timeIntervalSince1970: 123)
        let utterance = SpeechSegment(text: "The lobby", start: 1.5, end: 2)
        var row = Caption(id: utterance.id, original: utterance.text, sourceLanguage: .english)
        row.status = .originalOnly
        var notes = MeetingMinutes()
        notes.ingest(CommitBatch(segments: [CommittedSegment(segment: utterance, isProvisional: false,
                                                            subtitleOnly: false)]),
                     audioOrigin: origin, source: .english, target: .chinese)
        let selection = try XCTUnwrap(row.repairLine)
        let candidate = CaptionRepairCandidate(original: row.original, translated: "大堂", warnings: [])
        XCTAssertTrue(notes.adopt(candidate, for: selection))
        XCTAssertFalse(notes.adopt(candidate, for: selection))
        XCTAssertEqual(notes.lines.count, 1)
        XCTAssertEqual(notes.time(of: row.id), origin.addingTimeInterval(1.5))
        XCTAssertEqual(notes.attributionRevision, 1)
        XCTAssertTrue(notes.export(summary: nil).contains("大堂"))
    }

    func testDialogueRepairDoesNotReassignTheSpeakerOrResetPlayback() throws {
        var history = DialogueTranscript(existing: [])
        history.addReply(original: "我想退房", translated: "I want to leave", kind: .reply(.english), language: .english)
        let entry = try XCTUnwrap(history.entries.first)
        let old = try XCTUnwrap(entry.repairLine)
        XCTAssertTrue(history.markAudioStarted(entry.id))
        let suggestion = CaptionRepairCandidate(original: entry.original, translated: "I'd like to check out.", warnings: [])
        XCTAssertTrue(history.adopt(suggestion, for: old))
        let current = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(current.translated, suggestion.translated)
        XCTAssertEqual(current.kind, entry.kind)
        XCTAssertEqual(current.party, entry.party)
        XCTAssertTrue(current.audioStarted)
        XCTAssertFalse(history.adopt(suggestion, for: old))
        var pending = current
        pending.translationPending = true
        XCTAssertNil(pending.repairLine)
    }

    func testLateModelResponsesAlsoHaveAThreeSecondHandoffLimit() {
        for normal in [15.0, 100.0] {
            XCTAssertEqual(SpeechPlaybackQueue.playbackLimit(committed: 1, handoff: 7, normal: normal), 3)
            XCTAssertEqual(SpeechPlaybackQueue.playbackLimit(committed: 7, handoff: 7, normal: normal), 3)
            XCTAssertEqual(SpeechPlaybackQueue.playbackLimit(committed: 7.1, handoff: 7, normal: normal), normal)
            XCTAssertEqual(SpeechPlaybackQueue.playbackLimit(committed: 1, handoff: nil, normal: normal), normal)
        }
    }

    #if os(iOS)
    @MainActor
    func testInterpretationSpeedPersistsIndependentlyOfLiveAndReplayPreferences() throws {
        let suite = "DuoWave.Speed." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(model.interpretationSpeed, .balanced)
        model.selectTiming(.sentence)
        model.playbackStrategy = .complete
        model.replaySpeed = .slower
        model.selectInterpretationSpeed(.fast)
        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(restored.interpretationSpeed, .fast)
        XCTAssertEqual(restored.listeningTiming, .sentence)
        XCTAssertEqual(restored.playbackStrategy, .complete)
        XCTAssertEqual(restored.replaySpeed, .slower)
        XCTAssertTrue(restored.reserveDialogueAudio())
        restored.selectInterpretationSpeed(.accurate)
        XCTAssertEqual(restored.interpretationSpeed, .fast)
        restored.releaseDialogueAudio()
        restored.selectInterpretationSpeed(.accurate)
        XCTAssertEqual(restored.interpretationSpeed, .accurate)
    }
    #endif
}
