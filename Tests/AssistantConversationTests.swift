import XCTest
import Foundation
@testable import AirPodsTranslator

final class AssistantConversationTests: XCTestCase {
    private let service = MeetingConnection(baseURL: "https://mock.invalid/v1", model: "assistant-A")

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
}
