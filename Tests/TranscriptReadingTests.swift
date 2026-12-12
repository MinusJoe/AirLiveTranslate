import XCTest
@testable import AirPodsTranslator

final class TranscriptReadingTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1000)

    private func caption(_ text: String, at second: Double = 0, from: AppLanguage = .english,
                         to: AppLanguage = .chinese, status: CaptionStatus = .complete) -> Caption {
        var row = Caption(id: UUID(), original: "original", targetLanguage: to, sourceLanguage: from,
                          speechTime: origin.addingTimeInterval(second))
        row.translated = text
        row.status = status
        return row
    }

    func testLiveReadingPreservesOrderAndSplitsAtPausesLanguagesAndRevisions() {
        let a = caption("房间准备好了。"), b = caption("早餐七点开始。", at: 2)
        let stale = caption("旧译文", at: 3, status: .superseded)
        let c = caption("欢迎。", at: 26), d = caption("谢谢。", at: 27, from: .japanese)
        var draft = caption("暂译", at: 28, from: .japanese)
        draft.isProvisional = true
        let pending = caption("", at: 29, from: .japanese, status: .translating)
        let result = ReadingParagraph.group([a, b, stale, c, d, draft, pending], line: ReadingLine.init(caption:))
        XCTAssertEqual(result.map(\.text), ["房间准备好了。早餐七点开始。", "欢迎。", "谢谢。", "暂译", "original"])
        XCTAssertEqual(result[0].id, a.id)
        XCTAssertEqual(result[0].rows.map(\.id), [a.id, b.id])
        XCTAssertEqual(result.suffix(2).compactMap(\.note), ["暂译 · 可能修订", "待译原文"])
    }

    func testContinuedSpeechWrapsIntoReadableParagraphsWithoutDroppingOrInsertingWords() {
        let words = ["Please", "keep", "the", "receipt", "with", "you", "tomorrow."]
        let rows = words.map { caption($0, from: .chinese, to: .english) }
        let result = ReadingParagraph.group(rows, line: ReadingLine.init(caption:))
        XCTAssertEqual(result.map(\.text), ["Please keep the receipt with you", "tomorrow."])
        XCTAssertEqual(result.flatMap(\.rows).map(\.id), rows.map(\.id))
    }

    func testConversationAndArchiveReflectSpeakerChangesAndDisplayChineseForBothSides() {
        let a = DialogueEntry(id: UUID(), original: "Breakfast?", translated: "早餐？", party: .guest(0),
                              sourceLanguage: .english, translatedLanguage: .chinese)
        var b = DialogueEntry(id: UUID(), original: "What time?", translated: "几点？", party: .guest(0),
                              sourceLanguage: .english, translatedLanguage: .chinese)
        let mine = DialogueEntry(id: UUID(), original: "七点。", translated: "At seven.", kind: .reply(.english),
                                 party: .wearer, sourceLanguage: .chinese, translatedLanguage: .english)
        var archive = MeetingMinutes()
        for row in [a, b, mine] { archive.recordDialogue(row, at: origin) }
        let live = ReadingParagraph.group([a, b, mine]) { ReadingLine(entry: $0, time: origin) }
        XCTAssertEqual(live.map(\.text), ["早餐？几点？", "七点。"])
        b.party = .guest(1)
        archive.updateAttribution(b)
        let corrected = DialogueEntry(id: UUID(), original: "七点半。", translated: "At seven thirty.",
                                     kind: .correction(.english, replaces: mine.id), sourceLanguage: .chinese,
                                     translatedLanguage: .english)
        archive.recordDialogue(corrected, at: origin)
        let history = ReadingParagraph.group(archive.lines, line: ReadingLine.init(record:))
        XCTAssertEqual(history.map(\.text), ["早餐？", "几点？", "七点半。"])
        XCTAssertEqual(history.compactMap(\.speaker), ["对方 A", "对方 B", "我 · 更正"])
        XCTAssertEqual(archive.index(of: corrected.id), 3)
        XCTAssertTrue(archive.export(summary: nil).contains("At seven."))
    }

    func testUnknownSpeakersAndOriginalOnlyContentRemainDistinct() {
        let rows = ["First.", "Second."].map { text in
            DialogueEntry(id: UUID(), original: text, translated: "", party: .unidentified, sourceLanguage: .english)
        }
        let paragraphs = ReadingParagraph.group(rows) { ReadingLine(entry: $0, time: origin) }
        XCTAssertEqual(paragraphs.map(\.text), ["First.", "Second."])
        XCTAssertEqual(paragraphs.compactMap(\.note), ["原文", "原文"])
    }

    func testEndingRecognitionLeavesProvisionalTextReadableWithoutCallingItPendingOrReplayingItAutomatically() {
        var early = caption("早餐在七点。")
        early.isProvisional = true
        early.finishUnconfirmed()
        XCTAssertFalse(early.isProvisional)
        XCTAssertEqual(early.status, .unconfirmed)
        XCTAssertEqual(ReadingLine(caption: early)?.note, "未定稿")
        XCTAssertFalse(ReplayPolicy.needsCatchUp(early))
        XCTAssertTrue(ReplayPolicy.canReplay(early))
        var pending = caption("", status: .translating)
        XCTAssertFalse(pending.displaysOriginalAsPrimary)
        pending.status = .interrupted
        XCTAssertTrue(pending.displaysOriginalAsPrimary)
        var confirmed = caption("确认的译文。")
        confirmed.finishUnconfirmed()
        XCTAssertEqual(confirmed.status, .complete)
    }

    func testFullRecordStillContainsOlderRowsAndTheirReferenceNumbers() throws {
        var minutes = MeetingMinutes()
        for i in 0..<240 {
            let row = DialogueEntry(id: UUID(), original: "Room \(i)", translated: "房间 \(i)。", party: .guest(0),
                                    sourceLanguage: .english, translatedLanguage: .chinese)
            minutes.recordDialogue(row, at: origin.addingTimeInterval(Double(i)))
        }
        let paragraphs = ReadingParagraph.group(minutes.lines, line: ReadingLine.init(record:))
        XCTAssertEqual(paragraphs.flatMap(\.rows).map(\.id), minutes.lines.map(\.id))
        let first = try XCTUnwrap(paragraphs.first?.rows.first)
        let last = try XCTUnwrap(paragraphs.last?.rows.last)
        XCTAssertEqual(minutes.index(of: first.id), 0)
        XCTAssertEqual(minutes.index(of: last.id), 239)
    }
}
