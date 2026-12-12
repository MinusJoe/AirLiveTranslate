import Foundation
import XCTest
@testable import AirPodsTranslator

final class ListeningReportTests: XCTestCase {
    private let clock = Date(timeIntervalSince1970: 1000)
    private let deposit = "押金是多少？"

    @discardableResult
    private func append(_ text: String, to minutes: inout MeetingMinutes, at second: Double = 0,
                        provisional: Bool = false) -> UUID {
        let segment = SpeechSegment(text: text, start: second, end: second + 1)
        let part = CommittedSegment(segment: segment, isProvisional: provisional, subtitleOnly: false)
        minutes.ingest(CommitBatch(segments: [part]), audioOrigin: clock, source: .english, target: .chinese)
        return segment.id
    }

    private func ingest(_ minutes: MeetingMinutes, into index: inout ListeningIndex) throws {
        for i in index.synchronize(minutes) {
            let row = try XCTUnwrap(index.row(at: i))
            let result = row.evaluate(index.questions)
            index.receive(result)
        }
    }

    func testTrimDuplicatesEditRemoveAndBoundTheQuestionList() throws {
        var index = ListeningIndex()
        try index.save("  " + deposit + "\n")
        XCTAssertEqual(index.questions.first?.text, deposit)
        XCTAssertThrowsError(try index.save("押金是多少?"))
        XCTAssertThrowsError(try index.save("  "))
        XCTAssertThrowsError(try index.save(String(repeating: "a", count: 121)))
        for number in 1..<5 { try index.save("关注 \(number)") }
        XCTAssertThrowsError(try index.save("Sixth question"))
        let id = try XCTUnwrap(index.questions.first?.id)
        try index.save("会议几点开始？", replacing: id)
        XCTAssertEqual(index.questions.count, 5)
        XCTAssertEqual(index.questions.first?.id, id)
        index.remove(id)
        XCTAssertEqual(index.questions.count, 4)
        XCTAssertThrowsError(try index.save(deposit, replacing: id))
    }

    func testNoProvisionalMatchesAndNoQuestionsInMinutesOrAISummary() throws {
        var index = ListeningIndex(), minutes = MeetingMinutes()
        try index.save(deposit)
        let id = append("The security deposit is $150.", to: &minutes, provisional: true)
        try ingest(minutes, into: &index)
        XCTAssertEqual(index.report().answered, 0)
        minutes.ingest(CommitBatch(confirmedIDs: [id]), audioOrigin: clock)
        try ingest(minutes, into: &index)
        let report = index.report()
        XCTAssertEqual(report.answered, 1)
        XCTAssertEqual(report.items.first?.line?.id, id)
        XCTAssertEqual(report.items.first?.line?.time, clock)
        let attached = minutes.including(ListeningSnapshot(index: index, pending: IndexSet()))
        XCTAssertNotNil(attached.listeningSnapshot)
        XCTAssertFalse(attached.export(summary: nil).contains(deposit))
        XCTAssertFalse(attached.summaryChunks().contains { $0.text.contains(deposit) })
    }

    func testLatestMatchCanBeIgnoredAndRestoredWithoutRemovingTheRecord() throws {
        var index = ListeningIndex(), minutes = MeetingMinutes()
        try index.save(deposit)
        let first = append("The deposit is $100.", to: &minutes)
        let last = append("The deposit is $200.", to: &minutes, at: 3)
        try ingest(minutes, into: &index)
        let id = try XCTUnwrap(index.questions.first?.id)
        XCTAssertEqual(index.report().items.first?.line?.id, last)
        index.dismiss(question: id, line: last)
        XCTAssertEqual(index.report().items.first?.line?.id, first)
        index.restoreDismissed()
        XCTAssertEqual(index.report().items.first?.line?.id, last)
        XCTAssertEqual(minutes.lines.count, 2)
        try index.save("最晚几点退房？", replacing: id)
        XCTAssertEqual(index.report().answered, 0)
    }

    func testAdjacentCorrectionCanBeDismissedAndDoesNotRewriteTheSource() throws {
        var index = ListeningIndex(), minutes = MeetingMinutes()
        try index.save(deposit)
        let earlier = append("The deposit is $130.", to: &minutes)
        let revised = append("Sorry, actually 140.", to: &minutes, at: 4)
        try ingest(minutes, into: &index)
        let item = try XCTUnwrap(index.report().items.first)
        let change = try XCTUnwrap(item.change)
        XCTAssertEqual(item.line?.id, earlier)
        XCTAssertEqual(change.earlier?.id, earlier)
        XCTAssertEqual(change.current.id, revised)
        XCTAssertEqual(change.revision.oldValue, "$130")
        XCTAssertEqual(change.revision.newValue, "140")
        index.dismiss(change: revised)
        XCTAssertNil(index.report().items.first?.change)
        XCTAssertTrue(index.report().changes.isEmpty)
        XCTAssertEqual(minutes.lines.first?.original, "The deposit is $130.")
    }

    func testUnrelatedCorrectionCannotReplaceTheBreakfastAnswer() throws {
        for text in ["Breakfast is included. The deposit is $90, sorry, $99.",
                     "Breakfast is included, the deposit is $90, sorry, $99."] {
            var index = ListeningIndex(), minutes = MeetingMinutes()
            try index.save("房费包含早餐吗？")
            append(text, to: &minutes)
            try ingest(minutes, into: &index)
            let answer = try XCTUnwrap(index.report().items.first)
            XCTAssertTrue(try XCTUnwrap(answer.quote).hasPrefix("Breakfast is included"))
            XCTAssertNil(answer.change)
        }
    }

    func testRevisedPriceInSameWindowRemainsLinkedButDoesNotOverwriteQuote() throws {
        var index = ListeningIndex(), minutes = MeetingMinutes()
        try index.save(deposit)
        append("The deposit is $90. Sorry, $99.", to: &minutes)
        try ingest(minutes, into: &index)
        let answer = try XCTUnwrap(index.report().items.first)
        XCTAssertEqual(answer.quote, "The deposit is $90.")
        XCTAssertEqual(answer.change?.revision.newValue, "$99")
    }

    func testOldDismissalDoesNotHideANewSourceCorrection() throws {
        var index = ListeningIndex(), minutes = MeetingMinutes()
        try index.save(deposit)
        let first = append("The deposit is $130.", to: &minutes)
        let second = append("Sorry, actually 140.", to: &minutes, at: 4)
        try ingest(minutes, into: &index)
        index.dismiss(change: second)
        minutes.setTranslation("押金是130美元。", for: first)
        try ingest(minutes, into: &index)
        XCTAssertEqual(index.report().totalChanges, 0)
        let snapshot = RepairLine(id: first, original: "The deposit is $130.", translated: "押金是130美元。",
                                  source: .english, target: .chinese)
        let edit = CaptionRepairCandidate(original: "The deposit is $120.", translated: "押金是120美元。", warnings: [])
        XCTAssertTrue(minutes.adopt(edit, for: snapshot))
        try ingest(minutes, into: &index)
        XCTAssertEqual(index.report().changes.first?.revision.oldValue, "$120")
    }

    func testModelLookupAcceptsAnUnchangedSourceWhenTheTranslationArrives() throws {
        var index = ListeningIndex(), minutes = MeetingMinutes()
        try index.save(deposit)
        let id = append("The deposit is $150.", to: &minutes)
        _ = index.synchronize(minutes)
        let source = minutes.lines[0]
        let key = try XCTUnwrap(index.questions.first?.id)
        let hit = QuestionEvidence(questionID: key, lineID: id, quote: source.original)
        minutes.setTranslation("押金是150美元。", for: id)
        _ = index.synchronize(minutes)
        index.accept(hit, from: source, byModel: true)
        XCTAssertEqual(index.report().answered, 1)
        XCTAssertEqual(index.report().items.first?.line?.translated, "押金是150美元。")
    }

    func testDelayedNeighbourTranslationRetainsCitedOriginalAndRejectsStaleResults() throws {
        var index = ListeningIndex(), minutes = MeetingMinutes()
        try index.save(deposit)
        let first = append("Hello.", to: &minutes)
        let second = append("The deposit is $150.", to: &minutes, at: 2)
        try ingest(minutes, into: &index)
        let question = try XCTUnwrap(index.questions.first)
        let original = minutes.lines[1]
        let valid = QuestionEvidence(questionID: question.id, lineID: second, quote: original.original)
        var semantic = ListeningIndex()
        try semantic.save(deposit)
        _ = semantic.synchronize(minutes)
        let q = try XCTUnwrap(semantic.questions.first)
        semantic.accept(QuestionEvidence(questionID: q.id, lineID: second, quote: "$500"), from: original, byModel: true)
        XCTAssertEqual(semantic.report().answered, 0)
        semantic.accept(QuestionEvidence(questionID: q.id, lineID: second, quote: original.original), from: original, byModel: true)
        minutes.setTranslation("你好", for: first)
        _ = semantic.synchronize(minutes)
        XCTAssertTrue(semantic.report().items.first?.byModel == true)
        let before = try XCTUnwrap(index.row(at: 1))
        let snapshot = RepairLine(id: second, original: original.original, translated: "", source: .english, target: .chinese)
        let new = CaptionRepairCandidate(original: "Breakfast is included.", translated: "含早", warnings: [])
        XCTAssertTrue(minutes.adopt(new, for: snapshot))
        try ingest(minutes, into: &index)
        index.receive(before.evaluate(index.questions))
        index.accept(valid, from: original, byModel: true)
        XCTAssertEqual(index.report().answered, 0)
    }

    func testOwnReplyCannotBecomeAnAnswerAndSpeakerEditsRevokeIt() throws {
        var minutes = MeetingMinutes(), index = ListeningIndex()
        try index.save(deposit)
        var entry = DialogueEntry(id: UUID(), original: "The deposit is $150.", translated: "押金是150美元。",
                                  party: .guest(0), sourceLanguage: .english, translatedLanguage: .chinese)
        minutes.recordDialogue(entry)
        try ingest(minutes, into: &index)
        XCTAssertEqual(index.report().answered, 1)
        entry.party = .wearer
        minutes.updateAttribution(entry)
        try ingest(minutes, into: &index)
        XCTAssertEqual(index.report().answered, 0)
    }

    func testArchivedPendingScanIsCompleteAndIsolatedFromTheNextSession() async throws {
        var index = ListeningIndex(), meeting = MeetingMinutes()
        try index.save(deposit)
        let firstID = append("The deposit is $150.", to: &meeting)
        for second in 1...52 { append("Next item.", to: &meeting, at: Double(second)) }
        let pending = index.synchronize(meeting)
        let snapshot = ListeningSnapshot(index: index, pending: pending)
        let next = MeetingMinutes()
        _ = index.synchronize(next)
        XCTAssertTrue(index.questions.isEmpty)
        XCTAssertFalse(index.report().hasContent)
        XCTAssertNil(next.including(snapshot).listeningSnapshot)
        let archived = try await snapshot.resolve()
        XCTAssertEqual(archived.session, meeting.id)
        XCTAssertEqual(archived.items.first?.line?.id, firstID)
    }

    func testCarryingQuestionsToNewSessionNeverCarriesOldEvidence() throws {
        var index = ListeningIndex(), meeting = MeetingMinutes()
        try index.save(deposit)
        append("The deposit is $150.", to: &meeting)
        try ingest(meeting, into: &index)
        let next = MeetingMinutes()
        _ = index.synchronize(next, retainingQuestions: true)
        XCTAssertEqual(index.questions.map(\.text), [deposit])
        XCTAssertEqual(index.report().answered, 0)
        XCTAssertTrue(index.report().changes.isEmpty)
    }

    #if os(iOS)
    @MainActor
    func testSnapshotCanFinishOlderMatchesAfterTheLiveOwnerIsReset() async throws {
        let notebook = ListeningNotebook()
        var minutes = MeetingMinutes()
        notebook.observe(minutes)
        let first = append("The deposit is $150.", to: &minutes)
        for second in 1...65 { append("Next item.", to: &minutes, at: Double(second)) }
        notebook.observe(minutes)
        try notebook.save(deposit)
        try notebook.save("退房时间？")
        let snapshot = try XCTUnwrap(notebook.snapshot(minutes).listeningSnapshot)
        notebook.observe(MeetingMinutes())
        let resolved = try await snapshot.resolve()
        XCTAssertEqual(resolved.items.first?.line?.id, first)
        XCTAssertEqual(resolved.answered, 1)
        XCTAssertFalse(notebook.report.hasContent)
    }
    #endif
}
