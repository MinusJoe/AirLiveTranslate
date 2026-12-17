import XCTest
import Foundation
@testable import AirPodsTranslator

final class AssistantConversationTests: XCTestCase {
    private let service = MeetingConnection(baseURL: "https://mock.invalid/v1", model: "assistant-A")

    #if os(iOS)
    func testAssistantIconDefaultsAndRetiredChoices() {
        XCTAssertEqual(AssistantIcon.allCases, [.ink, .tingTing])
        XCTAssertEqual(AssistantIcon.standard, .tingTing)
        XCTAssertEqual(AssistantIcon.resolve("AssistantWave"), .tingTing)
        XCTAssertEqual(AssistantIcon.resolve("AssistantBot"), .tingTing)
        for icon in AssistantIcon.allCases {
            XCTAssertEqual(AssistantIcon.resolve(icon.rawValue), icon)
        }
    }
    #endif

    func testBoundsReserveControlsAndRestoreRelativePosition() {
        let bounds = AssistantOrbBounds(size: CGSize(width: 390, height: 844),
                                        topInset: 59, bottomInset: 34, dockTop: 590)
        let start = bounds.center(trailing: true, fraction: 0.68)
        let dragged = bounds.center(trailing: true, fraction: 0.68, offset: CGSize(width: -450, height: 900))
        XCTAssertGreaterThan(start.x, 195)
        XCTAssertGreaterThanOrEqual(dragged.x, 22)
        XCTAssertLessThan(dragged.y + 22, 590)
        let snap = bounds.snap(dragged, previous: 0.68)
        XCTAssertFalse(snap.trailing)
        XCTAssertEqual(snap.fraction, 1)
        let rotated = AssistantOrbBounds(size: CGSize(width: 844, height: 390),
                                         topInset: 0, bottomInset: 21, dockTop: nil)
        let restored = rotated.center(trailing: snap.trailing, fraction: snap.fraction)
        XCTAssertEqual(restored.x, rotated.left)
        XCTAssertLessThan(restored.y, 300)
        let short = AssistantOrbBounds(size: CGSize(width: 320, height: 280),
                                       topInset: 60, bottomInset: 40, dockTop: 110)
        XCTAssertEqual(short.snap(.zero, previous: 0.4).fraction, 0.4)
    }

    func testSingleFlightAndStaleCompletions() throws {
        var chat = AssistantConversation()
        let (first, a) = try chat.begin(question: "one", reference: "", service: service)
        XCTAssertThrowsError(try chat.begin(question: "two", reference: "", service: service))
        chat.cancel()
        let (second, b) = try chat.begin(question: "two", reference: "", service: service)
        chat.finish(first, request: a, answer: "stale", service: service)
        XCTAssertEqual(chat.pending, second)
        XCTAssertTrue(chat.turns.isEmpty)
        chat.finish(second, request: b, answer: "new", service: service)
        XCTAssertEqual(chat.turns.map(\.answer), ["new"])
    }

    func testProviderCannotInheritTheConversation() throws {
        var chat = AssistantConversation()
        let (id, request) = try chat.begin(question: "hi", reference: "", service: service)
        var other = service
        other.model = "assistant-B"
        chat.finish(id, request: request, answer: "wrong", service: other)
        XCTAssertTrue(chat.turns.isEmpty)
        chat.finish(id, request: request, answer: "hello", service: service)
        XCTAssertThrowsError(try chat.begin(question: "again", reference: "", service: other))
        chat = AssistantConversation()
        let (_, fresh) = try chat.begin(question: "again", reference: "", service: other)
        XCTAssertTrue(fresh.history.isEmpty)
    }

    func testOnlyExplicitReferenceAndThreeRecentExchanges() throws {
        var chat = AssistantConversation()
        let snippet = AssistantConversation.excerpt([("drop", ""), ("a", "A"), (" b ", ""), ("c", "C")])
        XCTAssertEqual(snippet, "a\nA\n\nb\n\nc\nC")
        for index in 0..<5 {
            let (id, input) = try chat.begin(question: "Q\(index)", reference: "private-quote", service: service)
            chat.finish(id, request: input, answer: "A\(index)", service: service)
        }
        let (_, request) = try chat.begin(question: "next", reference: "", service: service)
        XCTAssertEqual(request.history.map(\.question), ["Q2","Q3","Q4"])
        let payload = try request.encoded()
        for secret in ["private-quote", "mock.invalid", "credentialSlot", "assistant-A"] {
            XCTAssertFalse(payload.contains(secret))
        }
    }

    func testQuoteSkipsRevisionsAndUnconfirmedRowsBeforeSelectingThree() {
        var old = Caption(id: UUID(), original: "obsolete")
        old.translated = "wrong"
        old.status = .superseded
        var unfinished = Caption(id: UUID(), original: "unconfirmed")
        unfinished.isProvisional = true
        unfinished.finishUnconfirmed()
        var draft = Caption(id: UUID(), original: "temporary")
        draft.isProvisional = true
        var confirmed = Caption(id: UUID(), original: "correct")
        confirmed.translated = "正确"
        let rows = [Caption(id: UUID(), original: "outside"), Caption(id: UUID(), original: "first"),
                    Caption(id: UUID(), original: "second"), old, confirmed, unfinished, draft]
        XCTAssertEqual(AssistantConversation.listeningExcerpt(rows), "first\n\nsecond\n\ncorrect\n正确")
        XCTAssertTrue(AssistantConversation.listeningExcerpt([old, unfinished, draft]).isEmpty)
    }

    func testDialogueExcerptPreservesSpeakersAndExcludesReplacedLines() {
        let a = DialogueEntry(id: UUID(), original: "hello", translated: "你好", party: .guest(0))
        let b = DialogueEntry(id: UUID(), original: "bye", translated: "再见", party: .guest(1))
        var replaced = DialogueEntry(id: UUID(), original: "old", translated: "")
        replaced.supersededBy = b.id
        var draft = a
        draft.isProvisional = true
        XCTAssertEqual(AssistantConversation.dialogueExcerpt([a, replaced, b, draft]),
                       "对方 A · hello\n你好\n\n对方 B · bye\n再见")
    }

    func testSuggestionReplacesOnlyPrefixAndNeedsContentForFirstTurn() throws {
        typealias Action = AssistantConversation.Suggestion
        let draft = "How much?\nTomorrow"
        let once = Action.reply.applying(to: draft)
        XCTAssertEqual(Action.reply.applying(to: once), once)
        XCTAssertEqual(Action.explain.applying(to: once), Action.explain.applying(to: draft))
        var chat = AssistantConversation()
        for action in Action.allCases {
            let bare = action.applying(to: "")
            XCTAssertThrowsError(try chat.begin(question: bare, reference: "  ", service: service))
            XCTAssertNil(chat.pending)
            XCTAssertFalse(Action.needsText(bare, reference: "selected"))
        }
        let (_, request) = try chat.begin(question: Action.reply.applying(to: ""), reference: "selected", service: service)
        XCTAssertEqual(request.reference, "selected")
    }

    func testHidesInsteadOfCoveringOversizedControls() {
        let size = CGSize(width: 320, height: 480)
        XCTAssertFalse(AssistantOrbBounds(size: size, topInset: 44, bottomInset: 34, dockTop: 154).fits)
        let safe = AssistantOrbBounds(size: size, topInset: 44, bottomInset: 34, dockTop: 275)
        XCTAssertTrue(safe.fits)
        XCTAssertLessThan(safe.center(trailing: true, fraction: 1).y + 22, 275)
    }

    func testRejectInvalidDraftWithoutStarting() {
        var chat = AssistantConversation()
        XCTAssertThrowsError(try chat.begin(question: " \n", reference: "a", service: service))
        XCTAssertThrowsError(try chat.begin(question: "hi", reference: String(repeating: "a", count: 4001), service: service))
        XCTAssertNil(chat.pending)
        XCTAssertNil(chat.destination)
    }

    func testLocalToolsUnderstandExamplesAndNeverRunFromArbitraryInstructions() {
        typealias Query = AssistantTravelQuery
        let cities = ["东京": "Asia/Tokyo", "北京": "Asia/Shanghai", "伦敦": "Europe/London"]
        let expected: [Query] = [
            .exchange(10000, "JPY", "CNY"), .split(120, "USD", 15, 3),
            .tax(11000, "JPY", 10, 100, 300), .unit(86, .temperature, false),
            .time("Asia/Tokyo", nil), .time("Asia/Shanghai", "Europe/London"),
            .expense(1200, "JPY", "午餐"), .map("东京站附近的药店"), .reminder("退房")
        ]
        XCTAssertEqual(Query.examples.compactMap { Query.parse($0, cities: cities) }, expected)
        XCTAssertEqual(Query.parse("1,200 USD to CNY"), .exchange(1200, "USD", "CNY"))
        XCTAssertEqual(Query.parse("20 公里换算成英里"), .unit(20, .distance, true))
        XCTAssertEqual(Query.parse("-10°C转°F"), .unit(-10, .temperature, true))
        XCTAssertEqual(Query.parse("请问100日元等于多少美元？"), .exchange(100, "JPY", "USD"))
        XCTAssertEqual(Query.parse("地图搜索 Grand Central Station"), .map("Grand Central Station"))
        for text in ["¥100换美元", "1,2美元换日元", "5美元0人平分", "USD1203人平分",
                     "退税 120美元 税率110%", "翻译这句话：记账 200美元", "记账 30美元 20日元"] {
            XCTAssertNil(Query.parse(text), text)
        }
        XCTAssertTrue(Query.expectsLocalInput("记账 30"))
        XCTAssertFalse(Query.expectsLocalInput("帮我用英语问一下如何记账"))
    }

    func testEditedQuestionDoesNotSendTheOldAnswerOrLaterMessages() throws {
        var chat = AssistantConversation()
        for index in 0..<4 {
            let (id, input) = try chat.begin(question: "q\(index)", reference: "r\(index)", service: service)
            chat.finish(id, request: input, answer: "a\(index)", service: service)
        }
        var edited = try XCTUnwrap(chat.branch(before: chat.turns[1].id))
        XCTAssertNotEqual(chat.id, edited.id)
        let (id, next) = try edited.begin(question: "corrected", reference: "updated", service: service)
        XCTAssertEqual(next.history.map(\.answer), ["a0"])
        XCTAssertEqual(next.reference, "updated")
        edited.finish(id, request: next, answer: "new", service: service)
        XCTAssertEqual(edited.turns.map(\.question), ["q0", "corrected"])
        XCTAssertEqual(chat.turns.map(\.question), ["q0","q1","q2","q3"])
        edited.removeTurn(edited.turns[0].id)
        XCTAssertEqual(edited.context.map(\.answer), ["new"])
        XCTAssertNil(edited.branch(before: UUID()))
    }

    func testHistoryRoundTripOmitsSecretsAndIsolatesProviders() throws {
        var chat = AssistantConversation()
        let (id, input) = try chat.begin(question: "question", reference: "selected", service: service)
        chat.finish(id, request: input, answer: "answer", service: service)
        let saved = AssistantConversation.Record(id: chat.id, updated: Date(), model: service.model,
                                                scope: "scope-A", turns: chat.turns)
        let data = try JSONEncoder().encode(saved)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("mock.invalid"))
        XCTAssertFalse(text.contains("credentialSlot"))
        let item = try JSONDecoder().decode(AssistantConversation.Record.self, from: data)
        XCTAssertThrowsError(try AssistantConversation(record: item, service: service, scope: "scope-B"))
        XCTAssertThrowsError(try AssistantConversation(record: item, service: nil, scope: nil))
        let resumed = try AssistantConversation(record: item, service: service, scope: "scope-A")
        XCTAssertEqual(resumed.id, chat.id)
        XCTAssertEqual(resumed.turns, chat.turns)
    }

    func testLocalTurnsStayOutOfFollowUpPayloadAndHistoryDoesNotDropEarlierTurns() throws {
        var chat = AssistantConversation()
        for i in 0..<25 { chat.appendLocal(question: "local-\(i)", tool: "地图翻译", answer: "private place") }
        XCTAssertEqual(chat.turns.count, 25)
        let (_, followUp) = try chat.begin(question: "new question", reference: "", service: service)
        XCTAssertTrue(followUp.history.isEmpty)
        XCTAssertFalse(try followUp.encoded().contains("private place"))
    }

    #if os(iOS)
    func testArchiveUpdatesAndDeletesByConversationWithoutOverwritingCorruptData() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("history.json")
        let archive = AssistantArchive(location: url)
        let a = UUID(), b = UUID()
        func item(_ id: UUID, _ q: String) -> AssistantConversation.Record {
            .init(id: id, updated: Date(), model: nil, scope: nil,
                  turns: [.init(question: q, reference: "", answer: "ok", tool: "时差")])
        }
        try await archive.save(item(a, "one"))
        try await archive.save(item(b, "two"))
        try await archive.save(item(a, "updated"))
        let reloaded = try await AssistantArchive(location: url).read()
        XCTAssertEqual(reloaded.map(\.id), [a, b])
        XCTAssertEqual(reloaded.first?.turns.first?.question, "updated")
        let remaining = try await archive.delete([a])
        XCTAssertEqual(remaining.map(\.id), [b])
        let empty = try await archive.delete([b])
        XCTAssertTrue(empty.isEmpty)
        try Data("broken".utf8).write(to: url)
        do { try await archive.save(item(a, "new")); XCTFail("Corrupt store must not be overwritten") }
        catch { XCTAssertEqual(try Data(contentsOf: url), Data("broken".utf8)) }
    }
    #endif
}
