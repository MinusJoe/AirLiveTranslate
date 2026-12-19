import Foundation
import XCTest
@testable import AirPodsTranslator

final class MeetingFollowUpTests: XCTestCase {
    func testDraftContainsOnlyNumberedSummaryPoints() throws {
        let text = "The report is owned by Alice, due Friday."
        let segment = SpeechSegment(text: text, start: 0, end: 2)
        var minutes = MeetingMinutes()
        minutes.ingest(CommitBatch(segments: [CommittedSegment(segment: segment, isProvisional: false, subtitleOnly: false)]),
                       audioOrigin: Date(timeIntervalSince1970: 1))
        let report = MeetingFollowUp(minutes: minutes, summary: "待办事项\n• 提交报告 [1]\n• 不存在的发言 [7]\n私人备注")
        XCTAssertEqual(report.tasks.count, 1)
        let row = try XCTUnwrap(report.tasks.first)
        XCTAssertEqual(row.owner, "Alice")
        XCTAssertEqual(row.deadline, "Friday")
        XCTAssertEqual(row.original, text)
        XCTAssertTrue(report.body.contains("提交报告"))
        XCTAssertFalse(report.body.contains("私人备注"))
        XCTAssertFalse(report.body.contains("不存在的发言"))
        XCTAssertFalse(report.body.contains(text))
    }

    func testUnconfirmedAssigneeIsNotInvented() {
        let row = MeetingFollowUp.Action(id: 0, number: 1, text: "提交报告", original: "Prepare the report.")
        XCTAssertNil(row.deadline)
        XCTAssertNil(row.owner)
        let chinese = MeetingFollowUp.Action(id: 1, number: 2, text: "发出邀请", original: "由小张负责，截止周五。")
        XCTAssertEqual(chinese.owner, "小张")
        XCTAssertEqual(chinese.deadline, "周五")
        XCTAssertTrue(MeetingFollowUp(minutes: MeetingMinutes(), summary: "待办事项\n• 脱离原文 [1]").tasks.isEmpty)
    }

    func testMemoryCorrectionKeepsPendingRecognitionOutOfTheMinutes() throws {
        var minutes = MeetingMinutes()
        let draft = SpeechSegment(text: "Visit Smyth", start: 1, end: 2)
        let batch = CommitBatch(segments: [CommittedSegment(segment: draft, isProvisional: true, subtitleOnly: false)])
        let origin = Date(timeIntervalSince1970: 1)
        minutes.ingest(batch, audioOrigin: origin)
        minutes.setTranslation("拜访史密斯", for: draft.id, replacingOriginalWith: "Visit Smith")
        XCTAssertTrue(minutes.lines.isEmpty)
        minutes.ingest(.init(confirmedIDs: [draft.id]), audioOrigin: origin)
        XCTAssertEqual(minutes.lines.first?.original, "Visit Smith")
        XCTAssertEqual(minutes.lines.first?.translated, "拜访史密斯")
        XCTAssertEqual(minutes.lines.first?.time, origin.addingTimeInterval(1))
        let revision = minutes.attributionRevision
        minutes.setTranslation("拜访斯密斯", for: draft.id, replacingOriginalWith: "Visit Smith")
        XCTAssertEqual(minutes.attributionRevision, revision)
    }
}
