import Foundation
import XCTest
@testable import AirPodsTranslator

final class CaptionRepairTests: XCTestCase {
    private func plan(_ text: String, previous: String? = nil, next: String? = nil,
                      mode: CaptionRepairMode = .correct, edited: String? = nil,
                      terms: [VocabularyTerm] = []) throws -> CaptionRepairPlan {
        let request = CaptionRepairRequest(original: text, source: .english, target: .chinese,
                                           previous: previous, next: next, mode: mode, edited: edited)
        return try CaptionRepairPlan(request, preferences: TranslationPreferences(terms: terms))
    }

    func testOnlyChosenNeighbourWindowsAndMatchingTermsAreSent() throws {
        let name = VocabularyTerm(from: .english, to: .chinese, term: "Smith", equivalent: "史密斯", alias: "Smyth")
        let other = VocabularyTerm(from: .english, to: .chinese, term: "unused", equivalent: "SECRET")
        let wrongPair = VocabularyTerm(from: .english, to: .japanese, term: "Smyth", equivalent: "SECRET")
        let before = "SECRET" + String(repeating: "a", count: 180)
        let after = String(repeating: "b", count: 180) + "SECRET"
        let data = try plan("SECRET", previous: before, next: after, mode: .manual,
                            edited: "Please ask Smyth.", terms: [name, other, wrongPair])
        XCTAssertEqual(data.request.previous, String(repeating: "a", count: 180))
        XCTAssertEqual(data.request.next, String(repeating: "b", count: 180))
        XCTAssertEqual(data.terms, [name])
        let input = try data.encodedInput()
        XCTAssertFalse(input.contains("SECRET"))
        XCTAssertFalse(input.contains(name.id.uuidString))
        XCTAssertTrue(input.contains("Smith"))
        let isolated = try plan("Hello.", previous: " \n", next: nil, mode: .retranslate)
        let isolatedInput = try isolated.encodedInput()
        XCTAssertFalse(isolatedInput.contains("previous"))
        XCTAssertFalse(isolatedInput.contains("next"))
        XCTAssertFalse(isolatedInput.contains("style"))
    }

    func testCorroboratedNamesAndRegisteredAliasesCanBeCorrected() throws {
        let data = try plan("Ask Smyth about the booking.", previous: "Smith is our manager.")
        let proposal = try data.candidate(original: "Ask Smith about the booking.", translated: "请询问史密斯预订情况。")
        XCTAssertEqual(proposal.original, "Ask Smith about the booking.")
        XCTAssertFalse(proposal.warnings.isEmpty)
        let term = VocabularyTerm(from: .english, to: .chinese, term: "OpenAI", equivalent: "OpenAI", alias: "open eye")
        let alias = try plan("I use open eye.", terms: [term])
        let corrected = try alias.candidate(original: "I use OpenAI.", translated: "我使用 OpenAI。")
        XCTAssertEqual(corrected.original, "I use OpenAI.")
    }

    func testCriticalSourceFactsCannotBeSilentlyChanged() throws {
        for (source, altered) in [
            ("Pay USD 150.", "Pay USD 15."),
            ("Pay USD 150.", "Pay EUR 150."),
            ("Room A103 is ready.", "Room B103 is ready."),
            ("Pay fifteen euros.", "Pay fifty euros."),
            ("It is not included.", "It is included."),
            ("We cannot confirm.", "We can confirm."),
            ("I will not check in but I will pay.", "I will check in but I will not pay."),
            ("Meet on Monday.", "Meet on Tuesday."),
            ("Book 2, not 3.", "Book 3, not 2."),
            ("Do not pay $80.", "Do not pay -$80.")
        ] {
            let data = try plan(source, previous: altered)
            XCTAssertThrowsError(try data.candidate(original: altered, translated: "修改"), source)
        }
        let chinese = CaptionRepairRequest(original: "不收押金五十元", source: .chinese, target: .english,
                                           previous: "收押金五十元", mode: .correct)
        let data = try CaptionRepairPlan(chinese, preferences: .init())
        XCTAssertThrowsError(try data.candidate(original: "收押金五十元", translated: "Deposit required."))
    }

    func testNeighbourCannotAuthorizeAChangeOfTimeGateCurrencyOrNegativeScope() throws {
        // Short clues would satisfy the word-edit guard and do not trigger
        // the separate full-neighbour copying check.
        let cases = [
            ("Pickup at 3 PM.", "Pickup at 3 AM.", "AM."),
            ("Pickup at 12 p.m.", "Pickup at 12 a.m.", "a"),
            ("Pickup at 3 p m.", "Pickup at 3 a m.", "a"),
            ("Collect the car this morning.", "Collect the car this evening.", "evening"),
            ("Meet at gate B 7.", "Meet at gate C 7.", "C"),
            ("Take flight UA-17.", "Take flight BA-17.", "BA"),
            ("Board at gate B.", "Board at gate C.", "C"),
            ("Pay HKD 80 at reception.", "Pay CAD 80 at reception.", "CAD"),
            ("The balance is - $80.", "The balance is + $80.", ""),
            ("Not tax, only insurance.", "Not insurance, only tax.", "")
        ]
        for (before, after, context) in cases {
            let data = try plan(before, previous: context)
            XCTAssertThrowsError(try data.candidate(original: after, translated: "结果"), before) { error in
                XCTAssertTrue(error.localizedDescription.contains("AI 改动了"), before)
            }
        }
        let good = try plan("Ask Smyth at gate B 7 at 3 PM.", previous: "Smith.")
        let result = try good.candidate(original: "Ask Smith at gate B 7 at 3 PM.", translated: "下午3点在B7登机口问史密斯。")
        XCTAssertEqual(result.original, "Ask Smith at gate B 7 at 3 PM.")
        let punctuation = try plan("Pickup at 3 PM")
        XCTAssertNoThrow(try punctuation.candidate(original: "Pickup at 3 P.M.", translated: "下午3点接车。"))
    }

    func testPeriodAndTravelCodeProtectionsAcrossScripts() throws {
        let cases: [(AppLanguage, String, String, String)] = [
            (.chinese, "请在下午3:30接我", "请在上午3:30接我", "上"),
            (.chinese, "请去登机口Ｂ７", "请去登机口Ｃ７", "C"),
            (.chinese, "押金为80港元", "押金为80澳元", "澳"),
            (.japanese, "午後３：３０に来て", "午前３：３０に来て", "前"),
            (.korean, "오후 3시에 만나요", "오전 3시에 만나요", "전")
        ]
        for (language, before, after, context) in cases {
            let request = CaptionRepairRequest(original: before, source: language, target: .english,
                                               previous: context, mode: .correct)
            let data = try CaptionRepairPlan(request, preferences: .init())
            XCTAssertThrowsError(try data.candidate(original: after, translated: "Result"), before) { error in
                XCTAssertTrue(error.localizedDescription.contains("AI 改动了"), before)
            }
        }
        let manual = try plan("Pickup at 3 PM.", mode: .manual, edited: "Pickup at 3 AM.")
        let result = try manual.candidate(original: "Pickup at 3 AM.", translated: "凌晨3点接车。")
        XCTAssertTrue(result.warnings.contains { $0.contains("手动修改") })
    }

    func testOnlyTranslationAndManualEditsKeepExactlyTheSelectedSource() throws {
        let unchanged = try plan("Deposit is 50 USD.", mode: .retranslate)
        XCTAssertThrowsError(try unchanged.candidate(original: "Deposit is 60 USD.", translated: "押金六十美元。"))
        let manual = try plan("Deposit is 50 USD.", mode: .manual, edited: "Deposit is 60 USD.")
        let value = try manual.candidate(original: "Deposit is 60 USD.", translated: "押金为 60 美元。")
        XCTAssertTrue(value.warnings.contains { $0.contains("手动修改") })
        XCTAssertEqual(value.original, "Deposit is 60 USD.")
        XCTAssertThrowsError(try plan("Text", mode: .manual, edited: "   "))
        XCTAssertThrowsError(try plan(String(repeating: "a", count: 601)))
    }

    func testTranslationWarningsAreRetainedEvenWhenSourceIsLocked() throws {
        let original = "Do not pay 150 USD."
        let data = try plan(original, mode: .retranslate)
        let value = try data.candidate(original: original, translated: "请支付 15 欧元。")
        XCTAssertTrue(value.warnings.contains(TranslationCheck.Concern.money.rawValue))
        XCTAssertTrue(value.warnings.contains(TranslationCheck.Concern.negative.rawValue))
        XCTAssertEqual(value.original, original)
    }

    func testManualShorteningUsesTextToolLimitOnlyForThePrivateOldVersion() throws {
        let old = String(repeating: "旧", count: 3998) + "99"
        XCTAssertEqual(old.count, 4000)
        XCTAssertGreaterThan(old.utf8.count, 4096)
        let request = CaptionRepairRequest(original: old, source: .chinese, target: .english,
                                           mode: .manual, edited: "房间 98")
        let data = try CaptionRepairPlan(request, preferences: .init())
        let input = try data.encodedInput()
        XCTAssertFalse(input.contains("旧"))
        XCTAssertFalse(input.contains("99"))
        let result = try data.candidate(original: "房间 98", translated: "Room 98")
        XCTAssertTrue(result.warnings.contains { $0.contains("手动修改") })
        XCTAssertThrowsError(try plan(old, mode: .retranslate))
        XCTAssertThrowsError(try plan(old, mode: .manual, edited: String(repeating: "x", count: 601)))
        XCTAssertThrowsError(try plan(old + "x", mode: .manual, edited: "short"))
    }

    func testMalformedUnverifiedOrCopiedRepliesAreRejected() throws {
        let data = try plan("Ask Smyth about the booking.", next: "The checkout is tomorrow.")
        XCTAssertThrowsError(try data.candidate(original: "Ask Smith about the booking.", translated: "请询问史密斯。"))
        XCTAssertThrowsError(try data.candidate(original: "A room has already been booked.", translated: "预订成功。"))
        XCTAssertThrowsError(try data.candidate(original: data.request.original, translated: "The checkout is tomorrow."))
        XCTAssertThrowsError(try data.candidate(original: data.request.original, translated: "请访问 https://example.invalid 预订。"))
        XCTAssertThrowsError(try data.candidate(original: data.request.original, translated: String(repeating: "长", count: 300)))
        for response in [
            "not JSON", #"{"translated":"译文"}"#, #"{"original":"old","translated":"new","extra":"noise"}"#,
            #"{"original":"Ask Smyth about the booking.","translated":"<think>secret</think>"}"#
        ] { XCTAssertThrowsError(try data.decode(response)) }
    }

    func testLocalContextMarkersMustSurviveInOrder() throws {
        let term = VocabularyTerm(from: .english, to: .chinese, term: "deposit", equivalent: "押金")
        let input = CaptionRepairLocalInput(plan: try plan("Pay the deposit.", previous: "Room 1.",
                                                         next: "Please confirm.", mode: .retranslate, terms: [term]))
        XCTAssertTrue(input.text.contains("⟦ALT0⟧"))
        XCTAssertEqual(input.unpack("房间 1。\n⟦ALBEGIN⟧请付⟦ALT0⟧。⟦ALEND⟧\n请确认。"), "请付押金。")
        XCTAssertNil(input.unpack("请支付⟦ALT0⟧。"))
        XCTAssertNil(input.unpack("⟦ALEND⟧混入⟦ALBEGIN⟧请付⟦ALT0⟧。"))
        XCTAssertNil(input.unpack("⟦ALBEGIN⟧请付款。⟦ALEND⟧"))
        XCTAssertNil(input.unpack("⟦ALBEGIN⟧⟦ALBEGIN⟧请付⟦ALT0⟧。⟦ALEND⟧"))
    }
}
