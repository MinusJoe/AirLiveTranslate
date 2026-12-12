import Foundation
import XCTest
@testable import AirPodsTranslator

final class ListeningQuestionsTests: XCTestCase {
    private func line(_ source: String, translated: String = "") -> MeetingLine {
        MeetingLine(id: UUID(), time: Date(), original: source, translated: translated)
    }

    private func match(_ question: String, _ statement: String) -> QuestionEvidence? {
        QuestionMatcher.match(ListeningQuestion(text: question), line: line(statement))
    }

    func testPromptsCanFindDirectAnswersInEnglishOrChinese() {
        let pairs = [
            ("需要多少钱？", "It costs $12."),
            ("什么时候开始？", "It starts at noon."),
            ("在哪里见面？", "Let's meet at the lobby."),
            ("押金是多少？", "The security deposit is $150."),
            ("房费包含早餐吗？", "Breakfast is not included in the rate."),
            ("最晚几点退房？", "Check-out is at 11 a.m."),
            ("租金包含保险吗？", "Insurance is included."),
            ("在哪里还车？", "Return the car at the airport."),
            ("需要预约吗？", "Reservations are required."),
            ("有服务费吗？", "A 10% service charge applies."),
            ("一共多少钱？", "Your total is $48."),
            ("登机口是哪个？", "Your gate is A12."),
            ("几点登机？", "Boarding starts at 18:30."),
            ("行李在哪里取？", "Your baggage is at carousel five."),
            ("打折后多少钱？", "The sale price is $30."),
            ("可以退货吗？", "Returns are not accepted."),
            ("可以退税吗？", "A tax refund is available."),
            ("会议几点开始？", "The meeting starts at 3 pm."),
            ("谁负责跟进？", "Alice will follow up."),
            ("截止日期是哪天？", "The deadline is Friday."),
            ("Is breakfast included in the rate?", "房费不含早餐。"),
            ("When is checkout?", "请在中午十二点前退房。"),
            ("押金多久退？", "The deposit will be refunded within 7 days."),
            ("What time is the meeting?", "会议时间定在周一下午三点。")
        ]
        for (question, statement) in pairs {
            XCTAssertEqual(match(question, statement)?.quote, statement, question)
        }
    }

    func testExplicitNegativesAndNumbersAreNotRewritten() {
        XCTAssertEqual(match("押金是多少", "No deposit is required.")?.quote, "No deposit is required.")
        XCTAssertEqual(match("押金可退吗", "The deposit is non-refundable.")?.quote, "The deposit is non-refundable.")
        XCTAssertEqual(match("早餐包含吗", "房费不包含早餐。")?.quote, "房费不包含早餐。")
        XCTAssertEqual(match("押金金额", "The deposit is $1,250.50, not $125.")?.quote, "The deposit is $1,250.50, not $125.")
        XCTAssertNil(match("押金是多少", "The deposit isn't $100."))
        XCTAssertNil(match("早餐多少钱", "Breakfast is not free."))
    }

    func testNoQuestionsSpeculationOrUnrelatedFactsCountAsAnswers() {
        let negative = [
            ("押金多少", "Is the deposit $100"),
            ("押金多少", "押金是100元吗"),
            ("押金多少", "The deposit is $150, right?"),
            ("押金多少", "I don't know if the deposit is $150."),
            ("押金多少", "The deposit might be $200."),
            ("押金多少", "押金可能是两百元。"),
            ("押金多少", "押金。早餐是30元。"),
            ("押金多少", "The deposit is refundable and breakfast costs $20."),
            ("包含早餐吗", "Breakfast starts at 7 AM."),
            ("早餐时间", "Breakfast is included."),
            ("包含早餐吗", "早餐"),
            ("包含早餐吗", "Do you know whether breakfast is included"),
            ("几点退房", "退房时间。"),
            ("几点退房", "Check-out is tomorrow."),
            ("几点退房", "We discussed check-out at 11."),
            ("几点开会", "The meeting is not at 3 pm."),
            ("会议几点开始", "The meeting ends at 4 pm."),
            ("会议地点", "会议在下午三点。"),
            ("截止日期是哪天", "The deadline is 5 PM."),
            ("押金什么时候退", "The deposit is due at noon."),
            ("", "The deposit is $150.")
        ]
        for (question, statement) in negative {
            XCTAssertNil(match(question, statement), "\(question) / \(statement)")
        }
    }

    func testUnknownUserTopicRequiresBothTopicAndEvidence() {
        let question = "What time is the workshop?"
        XCTAssertEqual(match(question, "The workshop starts at 10:30.")?.quote, "The workshop starts at 10:30.")
        XCTAssertNil(match(question, "The keynote starts at 10:30."))
        XCTAssertNil(match(question, "Workshop."))
        XCTAssertEqual(match("演唱会几点？", "演唱会晚上八点开场。")?.quote, "演唱会晚上八点开场。")
    }

    func testTranslatedEvidenceAndOutgoingOrReplacedLines() {
        let question = ListeningQuestion(text: "押金是多少？")
        var row = line("El depósito es de 150 euros.", translated: "押金为150欧元。")
        let hit = QuestionMatcher.match(question, line: row)
        XCTAssertEqual(hit, QuestionEvidence(questionID: question.id, lineID: row.id, quote: row.translated))
        row.replacedInReading = true
        XCTAssertNil(QuestionMatcher.match(question, line: row))
        row.replacedInReading = false
        row.isIncoming = false
        XCTAssertNil(QuestionMatcher.match(question, line: row))
        XCTAssertNil(QuestionMatcher.match(question, line: line("Deposit.", translated: "押金为150欧元。")))
        XCTAssertNil(QuestionMatcher.match(question, line: line("Is the deposit $150?", translated: "押金为150欧元。")))
    }

    func testNewestExactSentenceWinsWithoutRecombiningFragments() throws {
        let a = ListeningQuestion(text: "押金多少？")
        let b = ListeningQuestion(text: "几点退房？")
        let newest = line("Hello. The deposit is $75. Thank you!")
        let checkout = line("Check out by noon.")
        let answers = try QuestionMatcher.latest(questions: [b, a], lines: [line("The deposit is $50."), checkout, newest])
        XCTAssertEqual(answers.map(\.questionID), [b.id, a.id])
        XCTAssertEqual(answers.map(\.lineID), [checkout.id, newest.id])
        XCTAssertEqual(answers.last?.quote, "The deposit is $75.")
    }

    func testSemanticPickerCanOnlyReferenceAnEligibleMatchingSentence() throws {
        let q = ListeningQuestion(text: "房费包含早餐吗")
        var ignored = line("Breakfast is included.")
        ignored.isIncoming = false
        var row = line("Breakfast comes with your room.", translated: "DO_NOT_PASS")
        row.participant = "PRIVATE_NAME"
        let batch = QuestionEvidenceBatch(questions: [q], lines: [
            ignored, line("Is breakfast included?"), line("The deposit is $50."), row
        ])
        let input = try batch.input()
        XCTAssertFalse(input.contains("DO_NOT_PASS"))
        XCTAssertFalse(input.contains("PRIVATE_NAME"))
        XCTAssertFalse(input.contains(row.id.uuidString))
        XCTAssertEqual(batch.sentences.count, 2)
        XCTAssertNil(batch.evidence(questionNumber: 0, sentenceNumber: 1))
        XCTAssertNil(batch.evidence(questionNumber: 2, sentenceNumber: 1))
        XCTAssertNil(batch.evidence(questionNumber: 1, sentenceNumber: .max))
        XCTAssertNil(batch.evidence(questionNumber: 1, sentenceNumber: 2))
        XCTAssertEqual(batch.evidence(questionNumber: 1, sentenceNumber: 1),
                       QuestionEvidence(questionID: q.id, lineID: row.id, quote: row.original))
    }

    func testDismissedMappingsAreIndexedPerQuestionAndValidatedForEverySentence() throws {
        let a = ListeningQuestion(text: "房费含早餐吗")
        let b = ListeningQuestion(text: "Is breakfast included?")
        let older = line("Breakfast is included.")
        let newer = line("Breakfast comes with your room. Breakfast is complimentary.")
        let hidden = line("Breakfast is included at PRIVATE_PLACE.")
        let ignored: [UUID: Set<UUID>] = [a.id: [newer.id, hidden.id], b.id: [older.id, hidden.id]]
        let batch = QuestionEvidenceBatch(questions: [a, b], lines: [older, newer, hidden], excluding: ignored)
        XCTAssertEqual(batch.sentences.count, 3)
        let input = try batch.input()
        XCTAssertFalse(input.contains("PRIVATE_PLACE"))
        XCTAssertFalse(input.contains(newer.id.uuidString))
        XCTAssertFalse(input.contains(a.id.uuidString))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
        XCTAssertEqual(json["excludedSentenceNumbers"] as? [[Int]], [[1, 2], [3]])
        for i in 1...2 {
            XCTAssertNil(batch.evidence(questionNumber: 1, sentenceNumber: i))
            XCTAssertEqual(batch.evidence(questionNumber: 2, sentenceNumber: i)?.lineID, newer.id)
        }
        XCTAssertEqual(batch.evidence(questionNumber: 1, sentenceNumber: 3)?.lineID, older.id)
        XCTAssertNil(batch.evidence(questionNumber: 2, sentenceNumber: 3))
        XCTAssertNil(batch.evidence(questionNumber: .min, sentenceNumber: .max))
    }

    #if os(iOS)
    func testExplicitRulesOnlyNeverRequiresIntelligence() async throws {
        let q = ListeningQuestion(text: "押金多少")
        let row = line("押金是 300 元。")
        let result = try await QuestionEvidenceService.match(questions: [q], lines: [row], useIntelligence: false)
        XCTAssertEqual(result, [QuestionEvidence(questionID: q.id, lineID: row.id, quote: row.original)])
    }

    func testSupplementSkipsAlreadyDismissedRulesWithoutRequestingIntelligence() async throws {
        let question = ListeningQuestion(text: "押金是多少")
        let row = line("押金是 300 元。")
        XCTAssertNotNil(QuestionMatcher.match(question, line: row))
        let answers = try await QuestionEvidenceService.supplement(questions: [question], lines: [row],
                                                                  excluding: [question.id: [row.id]])
        XCTAssertTrue(answers.isEmpty)
    }
    #endif
}
