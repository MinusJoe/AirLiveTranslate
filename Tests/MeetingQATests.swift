import Foundation
import XCTest
@testable import AirPodsTranslator

final class MeetingQATests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1000)
    private func part(_ text: String, _ offset: Double = 0, provisional: Bool = false) -> CommittedSegment {
        CommittedSegment(segment: SpeechSegment(text: text, start: offset, end: offset + 1),
                         isProvisional: provisional, subtitleOnly: false)
    }

    func testOnlyExplicitlySelectedOriginalAndNumberAreSerialized() throws {
        var minutes = MeetingMinutes()
        minutes.ingest(CommitBatch(segments: [part("PRIVATE_OTHER"), part("The budget is $150. PRIVATE_OTHER."),
                                             part("Draft budget $400.", provisional: true)]),
                       audioOrigin: start, source: .english, target: .chinese)
        minutes.setTranslation("私人译文", for: minutes.lines[1].id)
        var index = ListeningIndex()
        try index.save("私人关注问题")
        _ = index.synchronize(minutes, retainingQuestions: true)
        let frozen = minutes.including(ListeningSnapshot(index: index, pending: IndexSet()))
        let snapshot = MeetingQASnapshot(minutes: frozen)
        let hits = try snapshot.search("预算是多少？")
        XCTAssertEqual(hits.map(\.id), [2])
        XCTAssertEqual(hits.first?.source.quote, "The budget is $150.")
        let job = try MeetingQARequest(question: "预算是多少？", references: hits)
        let input = try job.input()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["question", "sources"])
        let rows = try XCTUnwrap(json["sources"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(Set(rows[0].keys), ["number", "quote"])
        XCTAssertEqual(rows[0]["number"] as? Int, 2)
        for privateValue in ["PRIVATE_OTHER", "私人译文", "私人关注问题", "$400", minutes.lines[1].id.uuidString] {
            XCTAssertFalse(input.contains(privateValue))
        }
    }

    func testSnapshotUnaffectedByNewEditsAndReplacedDialogueIsExcluded() throws {
        var minutes = MeetingMinutes()
        let previous = DialogueEntry(id: UUID(), original: "预算 100 元。", translated: "Old.",
                                     kind: .reply(.english), sourceLanguage: .chinese, translatedLanguage: .english)
        minutes.recordDialogue(previous, at: start)
        let frozen = MeetingQASnapshot(minutes: minutes)
        minutes.recordDialogue(DialogueEntry(id: UUID(), original: "预算 200 元。", translated: "New.",
                                             kind: .correction(.english, replaces: previous.id),
                                             sourceLanguage: .chinese, translatedLanguage: .english), at: start.addingTimeInterval(1))
        let updated = MeetingQASnapshot(minutes: minutes)
        XCTAssertNotEqual(frozen.version, updated.version)
        XCTAssertEqual(try frozen.search("预算").map(\.id), [1])
        XCTAssertEqual(try updated.search("预算").map(\.id), [2])
        XCTAssertThrowsError(try MeetingQARequest(question: "预算", references: []))
        XCTAssertThrowsError(try updated.search("   "))
        XCTAssertThrowsError(try updated.search(String(repeating: "问", count: 181)))
    }

    func testCorrectedAmountMustCiteLatestLineAndPreviewBoth() throws {
        var minutes = MeetingMinutes()
        minutes.ingest(CommitBatch(segments: [part("The deposit is $50."), part("Sorry, $100.", 1)]),
                       audioOrigin: start, source: .english, target: .chinese)
        let hits = try MeetingQASnapshot(minutes: minutes).search("押金")
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual(hit.citations.map(\.number), [1, 2])
        XCTAssertEqual(hit.source.quote, "Sorry, $100.")
        let job = try MeetingQARequest(question: "押金", references: [hit])
        XCTAssertNil(job.verified(answer: "$50", number: 1, quote: "The deposit is $50."))
        XCTAssertNil(job.verified(answer: "$50", number: 2, quote: hit.source.quote))
        XCTAssertNotNil(job.verified(answer: "$100", number: 2, quote: hit.source.quote))
    }

    func testUncitedMismatchedOrRepeatedConclusionsNeverAppear() throws {
        var minutes = MeetingMinutes()
        minutes.ingest(CommitBatch(segments: [part("李明负责项目跟进。")]), audioOrigin: start, source: .chinese)
        let hits = try MeetingQASnapshot(minutes: minutes).search("谁负责跟进？")
        let job = try MeetingQARequest(question: "谁负责跟进？", references: hits)
        let response = #"{"answers":[{"number":1,"quote":"李明负责项目跟进。","answer":"李明负责项目跟进。"},{"number":1,"quote":"李明负责项目跟进。","answer":"李明"},{"number":9,"quote":"李明负责项目跟进。","answer":"李明"}]}"#
        XCTAssertEqual(try job.decode(response).map(\.answer), ["李明负责项目跟进。"])
        XCTAssertNil(job.verified(answer: "王五负责", number: 1, quote: "李明负责项目跟进。"))
        XCTAssertNil(job.verified(answer: "李明", number: 1, quote: "李明"))
        XCTAssertNil(job.verified(answer: "李明", number: 4, quote: "李明负责项目跟进。"))
        XCTAssertNil(job.verified(answer: "李明。另有未经证实的结论。", number: 1, quote: "李明负责项目跟进。"))
        XCTAssertThrowsError(try job.decode(#"{"answers":[{"answer":"无引用"}]}"#))
        XCTAssertTrue(try job.decode(#"{"answers":[]}"#).isEmpty)
        XCTAssertThrowsError(try MeetingQARequest(question: "谁负责？", references: hits + hits))
    }

    func testNumericalAndNegativeDriftIsRejectedEvenWithTheCorrectCitation() throws {
        var minutes = MeetingMinutes()
        let quote = "The deposit is not $50."
        minutes.ingest(CommitBatch(segments: [part(quote)]), audioOrigin: start, source: .english)
        let hits = try MeetingQASnapshot(minutes: minutes).search("deposit")
        let request = try MeetingQARequest(question: "deposit", references: hits)
        XCTAssertNil(request.verified(answer: "押金是50美元", number: 1, quote: quote))
        XCTAssertNil(request.verified(answer: "押金不是500美元", number: 1, quote: quote))
        XCTAssertNil(request.verified(answer: "押金不是50欧元", number: 1, quote: quote))
    }

    func testLongMeetingIsSearchedFromBeginningWithBoundedOriginalResults() throws {
        var minutes = MeetingMinutes()
        minutes.ingest(CommitBatch(segments: [part("The licence is valid.")]), audioOrigin: start)
        for n in 1...500 {
            minutes.ingest(CommitBatch(segments: [part("Item \(n) is still pending.")]), audioOrigin: start)
        }
        let snapshot = MeetingQASnapshot(minutes: minutes)
        XCTAssertEqual(try snapshot.search("licence").map(\.id), [1])
        let many = try snapshot.search("pending")
        XCTAssertEqual(many.count, MeetingQARequest.maximumSources)
        XCTAssertEqual(many.first?.id, 501)
        XCTAssertTrue(try snapshot.search("unrelated").isEmpty)
    }

    func testArchivedRecordIgnoresSummaryAndMetadataWhilePreservingOriginalNumber() throws {
        let transcript = "会议纪要\n\n会议记录 · 已定稿\n\n[3] 12:30 · PRIVATE_PERSON\nThe budget was approved.\nPRIVATE_TRANSLATION"
        let record = TranslationRecord(kind: .meeting, target: "zh-Hans", original: transcript, translated: "PRIVATE_SUMMARY",
                                       starred: true, example: "PRIVATE_NOTE")
        let snapshot = MeetingQASnapshot(record: record)
        XCTAssertTrue(snapshot.archived)
        let hits = try snapshot.search("预算")
        XCTAssertEqual(hits.first?.id, 3)
        XCTAssertEqual(hits.first?.source.quote, "The budget was approved.")
        let data = try MeetingQARequest(question: "预算", references: hits).input()
        XCTAssertFalse(data.contains("PRIVATE"))
        var truncated = record
        truncated.truncated = true
        XCTAssertTrue(try MeetingQASnapshot(record: truncated).search("预算").isEmpty)
    }

    #if os(iOS)
    @MainActor
    func testOfflineAndChangedDestinationBothRejectBeforeKeychainOrNetworking() async throws {
        let suite = "meeting-qa-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MeetingModelPreferences(defaults: defaults)
        let service = SavedModelService(id: UUID(), name: "Mock",
                                        config: MeetingConnection(baseURL: "https://qa.invalid/v1", model: "fixture"),
                                        models: [])
        try preferences.saveService(service, key: "")
        try preferences.select(.init(serviceID: service.id, model: nil), for: .summary)
        let accepted = try XCTUnwrap(preferences.remote(for: .summary))
        var minutes = MeetingMinutes()
        minutes.ingest(CommitBatch(segments: [part("预算确定了。")]), audioOrigin: start)
        let refs = try MeetingQASnapshot(minutes: minutes).search("预算")
        let request = try MeetingQARequest(question: "预算", references: refs)
        for local in [true, false] {
            try preferences.setTravelLocalOnly(local)
            if !local { try preferences.select(nil, for: .summary) }
            do {
                _ = try await MeetingQAService.online(request, confirmed: accepted, preferences: preferences)
                XCTFail("A stale confirmation must not be used")
            } catch { XCTAssertTrue(error.localizedDescription.contains("重新确认")) }
        }
    }

    func testCancelledSearchYieldsNoResult() async throws {
        var minutes = MeetingMinutes()
        minutes.ingest(CommitBatch(segments: [part("预算确定了。")]), audioOrigin: start)
        let snapshot = MeetingQASnapshot(minutes: minutes)
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await MeetingQAService.search("预算", snapshot: snapshot)
        }
        do { _ = try await job.value; XCTFail("A cancelled result escaped") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
    #endif
}
