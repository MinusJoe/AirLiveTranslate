import Foundation
import XCTest
@testable import AirPodsTranslator

final class TranslationToolsTests: XCTestCase {
    func testMeetingClassroomAndTransportHaveReversiblePhrasesAndQuestions() throws {
        for (scene, text) in [(TranslationScene.meeting, "请分享会议纪要"),
                              (.classroom, "作业什么时候交"), (.transit, "在哪一站换乘")] {
            let en = try XCTUnwrap(scene.expression(text, from: .chinese, to: .english))
            XCTAssertEqual(scene.expression(en, from: .english, to: .chinese), text)
            XCTAssertNil(scene.expression("不要" + text, from: .chinese, to: .english))
            XCTAssertEqual(scene.listeningPrompts.count, 3)
        }
    }

    private let phrase = VocabularyTerm(from: .english, to: .chinese, term: "AirLive", equivalent: "听译", alias: "air life")

    func testAliasMatchesOriginalOnceAndRequiresTheSourceLanguage() {
        let collision = VocabularyTerm(from: .english, to: .chinese, term: "Airline", equivalent: "航空公司", alias: "AirLive")
        let prefs = TranslationPreferences(terms: [collision, phrase])
        let sample = "🌟 Air life and AIR LIFE; chair life costs $12."
        XCTAssertEqual(prefs.corrected(sample, source: .english), "🌟 AirLive and AirLive; chair life costs $12.")
        XCTAssertEqual(prefs.corrected(sample, source: .japanese), sample)
        XCTAssertEqual(prefs.corrected(sample, source: nil), sample)
    }

    func testConflictingAliasesStayUnchanged() {
        let other = VocabularyTerm(from: .english, to: .japanese, term: "Airline", equivalent: "航空会社", alias: "Air Life")
        let prefs = TranslationPreferences(terms: [phrase, other])
        XCTAssertEqual(prefs.corrected("air life", source: .english), "air life")
    }

    func testTerminologyStaysWithinTheSelectedPairAndOnlySendsMatches() {
        let other = VocabularyTerm(from: .english, to: .chinese, term: "Confidential", equivalent: "私人")
        let terms = TranslationPreferences(terms: [phrase, other])
        let text = "AirLive is ready."
        XCTAssertEqual(terms.matches(text, pair: .standard), [phrase])
        XCTAssertTrue(terms.matches(text, pair: .init(source: .english, target: .japanese)).isEmpty)
        let hints = TranslationMemory().hints(for: text, pair: .standard, preferences: terms)
        XCTAssertTrue(hints.extraInstructions.contains("AirLive"))
        XCTAssertFalse(hints.extraInstructions.contains("Confidential"))
        XCTAssertFalse(hints.extraInstructions.contains("air life"))
    }

    func testPreviousTwoSourcesOnlyAndNoCrossLanguageContext() {
        var memory = TranslationMemory()
        let prefs = TranslationPreferences()
        for item in ["One", "Two", "Three"] { memory.add(item, pair: .standard) }
        let match = memory.hints(for: "it", pair: .standard, preferences: prefs)
        XCTAssertEqual(match.recent, ["Two", "Three"])
        XCTAssertTrue(memory.hints(for: "it", pair: .standard, preferences: .init(usesContext: false)).recent.isEmpty)
        let reverse = LiveLanguagePair(source: .chinese, target: .english)
        XCTAssertTrue(memory.hints(for: "它", pair: reverse, preferences: prefs).recent.isEmpty)
        memory.add("它在这儿", pair: reverse)
        XCTAssertTrue(memory.hints(for: "it", pair: .standard, preferences: prefs).recent.isEmpty)
    }

    func testLocalContextIsSeparatedFromCurrentTextAndMarkersMustSurvive() {
        let hints = TranslationHints(scene: .automatic, recent: ["I reserved a room."], terms: [phrase])
        let request = LocalTranslationInput(original: "Is it on AirLive?", hints: hints)
        XCTAssertTrue(request.text.contains("⟦ALCTX⟧"))
        XCTAssertEqual(request.unpack("我预订了房间。\n⟦ALCTX⟧\n它在⟦ALT0⟧上吗？"), "它在听译上吗？")
        XCTAssertNil(request.unpack("我预订了房间。"))
        XCTAssertNil(request.unpack("上一句⟦ALCTX⟧缺少术语"))
        XCTAssertNil(request.unpack("a⟦ALCTX⟧b⟦ALCTX⟧c"))
        XCTAssertEqual(LocalTranslationInput(original: "⟦ALCTX⟧ it", hints: hints).text, "⟦ALCTX⟧ it")
    }

    func testScenesUseExactMatchesNotUnsafePartialReplacement() {
        XCTAssertEqual(TranslationScene.shopping.expression("能不能便宜一点？", from: .chinese, to: .english),
                       "Would you be able to offer a better price?")
        XCTAssertNil(TranslationScene.shopping.expression("能不能便宜一点到 15 美元？", from: .chinese, to: .english))
        XCTAssertNil(TranslationScene.hotel.expression("包含早餐吗？", from: .chinese, to: .japanese))
        XCTAssertNil(TranslationScene.automatic.expression("包含早餐吗？", from: .chinese, to: .english))
    }

    func testJournalDeduplicatesAndPreservesStarsAndExamples() throws {
        var history = TranslationJournal()
        let item = TranslationRecord(kind: .text, source: "en", target: "zh-Hans", original: "room", translated: "房间",
                                     starred: true, example: "My room is ready.")
        history.add(item)
        history.add(TranslationRecord(kind: .text, source: "en", target: "zh-Hans", original: "room", translated: "房间"))
        XCTAssertEqual(history.items.count, 1)
        XCTAssertEqual(history.items.first?.id, item.id)
        for number in 0..<205 {
            history.add(TranslationRecord(kind: .text, source: "en", target: "zh-Hans", original: "Item \(number)", translated: "第\(number)条"))
        }
        let data = try JSONEncoder().encode(history)
        let decoded = try JSONDecoder().decode(TranslationJournal.self, from: data)
        XCTAssertEqual(decoded.items.count, 201)
        XCTAssertEqual(decoded.items.last?.example, item.example)
        XCTAssertEqual(decoded.items.last?.starred, true)
    }

    func testPreferencesPersistInTheirOwnSuite() throws {
        let name = "translationPreferences." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let input = TranslationPreferences(scene: .hotel, usesContext: false, terms: [phrase])
        input.save(defaults)
        XCTAssertEqual(TranslationPreferences.load(defaults), input)
    }
}
