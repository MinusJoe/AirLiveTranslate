import Foundation
import XCTest
@testable import AirPodsTranslator

final class SpokenRevisionTests: XCTestCase {
    private func line(_ original: String, _ language: AppLanguage? = .english,
                      speaker: String? = nil, at offset: TimeInterval = 0) -> MeetingLine {
        MeetingLine(id: UUID(), time: Date(timeIntervalSince1970: 100 + offset), original: original,
                    participant: speaker, sourceLanguage: language)
    }

    func testExplicitSingleLineChangesUseOriginalSpellingAndCurrentID() throws {
        let examples: [(AppLanguage, String, String, String, KeyInformationKind)] = [
            (.english, "three sorry actually four", "three", "four", .number),
            (.english, "We need three nights, sorry, four nights.", "three nights", "four nights", .number),
            (.english, "At 3pm, actually 4pm.", "3pm", "4pm", .dateTime),
            (.english, "Sorry, it is 3pm, actually 4pm.", "3pm", "4pm", .dateTime),
            (.english, "We start at 3:15 p.m., I meant 4:30 p.m.", "3:15 p.m.", "4:30 p.m.", .dateTime),
            (.english, "Friday, sorry, Saturday", "Friday", "Saturday", .dateTime),
            (.english, "May 12th, correction: May 13th", "May 12th", "May 13th", .dateTime),
            (.english, "Not June 3 but June 5", "June 3", "June 5", .dateTime),
            (.english, "Gate B12, sorry, B13", "B12", "B13", .number),
            (.english, "The deposit is $1,200.50, actually $1,250.", "$1,200.50", "$1,250", .amount),
            (.english, "Thirty-five dollars, I mean forty dollars", "Thirty-five dollars", "forty dollars", .amount),
            (.chinese, "我们住三晚，不对，是四晚。", "三晚", "四晚", .number),
            (.chinese, "房号是301，不对，是305。", "301", "305", .number),
            (.chinese, "明天下午三点，不对，是四点", "下午三点", "四点", .dateTime),
            (.chinese, "我们三点出发，不对，四点出发。", "三点", "四点", .dateTime),
            (.chinese, "单价三点五元，口误，四点五元。", "三点五元", "四点五元", .amount),
            (.chinese, "不是三点是四点", "三点", "四点", .dateTime),
            (.chinese, "不是十五元，是五十元。", "十五元", "五十元", .amount),
            (.chinese, "押金不是50美元，而是150美元。", "50美元", "150美元", .amount),
            (.chinese, "三月二日，不对，三月三日", "三月二日", "三月三日", .dateTime),
            (.chinese, "明天3:30，改为4:15。", "3:30", "4:15", .dateTime),
            (.japanese, "午後３時です。いや、４時です。", "午後３時", "４時", .dateTime),
            (.japanese, "予約は二泊ではなく三泊です。", "二泊", "三泊", .number),
            (.japanese, "料金は千円、すみません、二千円です。", "千円", "二千円", .amount),
            (.japanese, "火曜日、訂正します、水曜日です。", "火曜日", "水曜日", .dateTime)
        ]
        for (language, original, from, to, kind) in examples {
            var current = line(original, language)
            current.translated = "Nothing in this translation should affect the result."
            let change = try XCTUnwrap(SpokenRevision.detect(previous: nil, current: current), original)
            XCTAssertEqual(change.id, current.id)
            XCTAssertEqual(change.previousID, current.id)
            XCTAssertTrue(change.sameLine)
            XCTAssertEqual(change.oldValue, from, original)
            XCTAssertEqual(change.newValue, to, original)
            XCTAssertEqual(change.kind, kind)
            XCTAssertTrue(original.contains(change.marker))
        }
    }

    func testAdjacentConfirmedLinesKeepBothReferencesWithoutInventingCurrencyOrTimeOfDay() throws {
        let pairs: [(AppLanguage, String, String, String, String)] = [
            (.english, "The room is $130.", "Sorry, actually 140.", "$130", "140"),
            (.english, "The room is $130.", "Actually, the room is $145.", "$130", "$145"),
            (.english, "At 3pm, sorry.", "4pm.", "3pm", "4pm"),
            (.chinese, "下午三点。", "不对，四点。", "下午三点", "四点"),
            (.japanese, "午後３時です。", "すみません、４時です。", "午後３時", "４時")
        ]
        for (language, first, next, from, to) in pairs {
            let earlier = line(first, language, speaker: "对方 A")
            let latest = line(next, language, speaker: "对方 A", at: 4)
            let change = try XCTUnwrap(SpokenRevision.detect(previous: earlier, current: latest), next)
            XCTAssertEqual(change.id, latest.id)
            XCTAssertEqual(change.previousID, earlier.id)
            XCTAssertFalse(change.sameLine)
            XCTAssertEqual(change.oldValue, from)
            XCTAssertEqual(change.newValue, to)
            XCTAssertTrue(first.contains(change.oldValue))
            XCTAssertTrue(next.contains(change.newValue))
        }
    }

    func testAdjacentRequiresKnownMatchingSourceAndChronologicalNeighbour() {
        let first = line("The fee is $20.")
        let next = "Sorry, $30."
        XCTAssertNotNil(SpokenRevision.detect(previous: first, current: line(next, at: 10)))
        XCTAssertNil(SpokenRevision.detect(previous: first, current: line(next, at: 10.1)))
        XCTAssertNil(SpokenRevision.detect(previous: first, current: line(next, at: -1)))
        XCTAssertNil(SpokenRevision.detect(previous: first, current: line(next, .japanese)))
        XCTAssertNil(SpokenRevision.detect(previous: first, current: line(next, nil)))
        XCTAssertNil(SpokenRevision.detect(previous: line("$20", nil), current: line(next, nil)))
        XCTAssertNil(SpokenRevision.detect(previous: first, current: line(next, speaker: "对方 A")))
        XCTAssertNil(SpokenRevision.detect(previous: first, current: line("$30.")))
        var withdrawn = first
        withdrawn.replacedInReading = true
        XCTAssertNil(SpokenRevision.detect(previous: withdrawn, current: line(next)))
        let duplicate = MeetingLine(id: first.id, time: first.time, original: next, sourceLanguage: .english)
        XCTAssertNil(SpokenRevision.detect(previous: first, current: duplicate))
    }

    func testDialogueExcludesDifferentUnverifiedAndOutgoingSpeakers() {
        for (first, next) in [("对方 A", "对方 B"), ("对方", "对方"), ("我", "我"),
                              ("说话人待确认", "说话人待确认"), ("多人发言 · 待确认", "多人发言 · 待确认")] {
            XCTAssertNil(SpokenRevision.detect(previous: line("three", speaker: first),
                                              current: line("actually four", speaker: next, at: 1)))
        }
        var outgoing = line("three, sorry, four", speaker: "对方 A")
        outgoing.isIncoming = false
        XCTAssertNil(SpokenRevision.detect(previous: nil, current: outgoing))
        outgoing.isIncoming = true
        outgoing.separateReadingTurn = true
        XCTAssertNil(SpokenRevision.detect(previous: nil, current: outgoing))
        outgoing.separateReadingTurn = false
        outgoing.replacedInReading = true
        XCTAssertNil(SpokenRevision.detect(previous: nil, current: outgoing))
    }

    func testQuestionsListsEquivalentSpellingsAndDifferentFactsDoNotProduceHints() {
        for original in [
            "Three or four?", "Three, sorry, actually four?", "Is it three, actually four",
            "Three and four, actually five.", "Between 3 and 4, actually 5.", "3pm actually 4pm or 5pm",
            "The price is $20, actually check-in is at 4pm.", "Room 3, actually 4 nights.",
            "The flight is at 3pm. Actually the train is at 4pm.", "The fee is $20, actually the tax is $5.",
            "The appointment is three days, sorry four hours.", "We have 3 but 4 arrived.",
            "Three, actually 3.", "3 pm, sorry 15:00.", "$30.00, sorry 30 dollars.",
            "周三还是周四？", "三点，不对，四点吗", "三晚，不对，四个人", "三点到四点，不对，五点",
            "三点出发，不对，四点到达。", "十五元，不对，15元。", "Three, sorry four, actually five.",
            "3時、いや4時ですか", "火曜日と水曜日、訂正します木曜日", "午後三時、いや、15:00です。"
        ] {
            XCTAssertNil(SpokenRevision.detect(previous: nil, current: line(original)), original)
        }
        let first = line("The room costs $100.")
        for next in ["Actually, breakfast costs $30.", "The taxi is $20.", "Sorry, 4pm.", "Actually $90?"] {
            XCTAssertNil(SpokenRevision.detect(previous: first, current: line(next, at: 1)), next)
        }
    }

    func testTranslatedTextAndMissingOrOversizedInputNeverSupplyDetails() {
        var neutral = line("Please wait at reception.")
        neutral.translated = "三点，不对，四点"
        XCTAssertNil(SpokenRevision.detect(previous: nil, current: neutral))
        XCTAssertNil(SpokenRevision.detect(previous: nil, current: line("Actually four")))
        XCTAssertNil(SpokenRevision.detect(previous: nil, current: line("Sorry, no problem.")))
        XCTAssertNil(SpokenRevision.detect(previous: nil, current: line(String(repeating: " ", count: 801) + "3pm actually 4pm")))
    }

    #if os(iOS)
    @MainActor
    func testVerifierRejectsAnObsoleteCandidateBeforeModelAccess() async throws {
        var current = line("three sorry actually four")
        let change = try XCTUnwrap(SpokenRevision.detect(previous: nil, current: current))
        current.original = "That is correct."
        let answer = await SpokenRevisionVerifier.verify(change, previous: nil, current: current)
        XCTAssertNil(answer)
    }
    #endif
}
