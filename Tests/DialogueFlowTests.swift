import XCTest
@testable import AirPodsTranslator

final class DialogueFlowTests: XCTestCase {
    private func enqueue(_ text: String, source: AppLanguage = .english, partner: AppLanguage = .english,
                         capture: UUID, history: inout DialogueTranscript, minutes: inout MeetingMinutes) -> DialogueTranslationJob {
        let party: VoiceParty = source == .chinese ? .wearer : .guest(0)
        let direction = GroupDirection(source: source, partner: partner, party: party, enrolled: true, mixed: false, automatic: true)
        let line = GroupUtterance(text: text, source: source, embedding: nil, mixed: false)
        let id = history.addSpoken(line, translation: "", party: party, direction: direction,
                                   partner: direction.partnerLanguage, pending: true)
        if let row = history.entries.last { minutes.recordDialogue(row) }
        return .init(id: id, original: text, pair: .init(source: source, target: direction.target), capture: capture,
                     automaticHeadphones: direction.automaticHeadphones, queuedAt: 100)
    }

    func testSlowFirstTranslationDoesNotDelayNextOriginalOrStealItsLanguage() throws {
        var history = DialogueTranscript(existing: [])
        var minutes = MeetingMinutes()
        var queue = DialogueTranslationQueue()
        let token = UUID()
        let first = enqueue("Good morning", capture: token, history: &history, minutes: &minutes)
        XCTAssertNil(queue.append(first))
        let inFlight = try XCTUnwrap(queue.next())
        let second = enqueue("こんにちは", source: .japanese, capture: token, history: &history, minutes: &minutes)
        let reply = enqueue("你好", source: .chinese, partner: .japanese, capture: token, history: &history, minutes: &minutes)
        XCTAssertNil(queue.append(second))
        XCTAssertNil(queue.append(reply))
        XCTAssertEqual(history.entries.map(\.original), ["Good morning", "こんにちは", "你好"])
        XCTAssertEqual(minutes.lines.map(\.original), history.entries.map(\.original))
        XCTAssertTrue(history.entries.allSatisfy { $0.translationPending && $0.playback(in: .phone) == nil })
        XCTAssertEqual(inFlight.pair, .standard)
        let next = try XCTUnwrap(queue.next())
        XCTAssertEqual(next.pair, LiveLanguagePair(source: .japanese, target: .chinese))
        let last = try XCTUnwrap(queue.next())
        XCTAssertEqual(last.pair, LiveLanguagePair(source: .chinese, target: .japanese))
        XCTAssertNil(queue.next())
        for (job, translated) in [(inFlight, "早上好"), (next, "你好"), (last, "こんにちは")] {
            XCTAssertTrue(history.finishTranslation(job, text: translated))
            minutes.completeDialogueTranslation(job, text: translated)
        }
        XCTAssertEqual(history.entries.map(\.translated), ["早上好", "你好", "こんにちは"])
        XCTAssertEqual(minutes.lines.map(\.translated), history.entries.map(\.translated))
        XCTAssertEqual(minutes.lines.map(\.id), [first.id, second.id, reply.id])
        XCTAssertEqual(history.entries.last?.playback(in: .headphones), .phoneSpeaker(.japanese))
        XCTAssertTrue(first.canAutoPlay(during: token, device: .headphones, now: 101))
        XCTAssertFalse(first.canAutoPlay(during: UUID(), device: .headphones, now: 101))
        XCTAssertFalse(first.canAutoPlay(during: token, device: .phone, now: 101))
        XCTAssertFalse(first.canAutoPlay(during: token, device: .headphones, now: 116))
        XCTAssertFalse(reply.canAutoPlay(during: token, device: .headphones, now: 101))
    }

    func testSpeakerEditAndCorrectionTakePrecedenceOverDelayedTranslation() throws {
        var history = DialogueTranscript(existing: [])
        var minutes = MeetingMinutes()
        let token = UUID()
        let job = enqueue("Hi", capture: token, history: &history, minutes: &minutes)
        let revised = try XCTUnwrap(history.reassign(job.id, to: .wearer, source: .english, translation: "Hi"))
        minutes.updateAttribution(revised)
        XCTAssertFalse(revised.translationPending)
        XCTAssertFalse(history.finishTranslation(job, text: "你好"))
        minutes.completeDialogueTranslation(job, text: "你好")
        XCTAssertEqual(minutes.lines.first?.translated, "Hi")
        let correction = enqueue("三晚", source: .chinese, capture: token, history: &history, minutes: &minutes)
        XCTAssertTrue(history.recordCorrection(of: correction.id, original: "两晚", translated: "Two nights"))
        minutes.recordDialogue(try XCTUnwrap(history.entries.last))
        XCTAssertFalse(history.finishTranslation(correction, text: "Three nights"))
        minutes.completeDialogueTranslation(correction, text: "Three nights")
        XCTAssertEqual(minutes.lines.map(\.translated), ["Hi", "", "Two nights"])
        XCTAssertTrue(history.entries.allSatisfy { !$0.translationPending })
    }

    func testFailedOrSkippedLinesKeepOriginalAndLateWorkCannotOverwriteRepair() throws {
        var history = DialogueTranscript(existing: [])
        var minutes = MeetingMinutes()
        var queue = DialogueTranslationQueue(capacity: 2)
        let token = UUID()
        let a = enqueue("A", capture: token, history: &history, minutes: &minutes)
        let b = enqueue("B", capture: token, history: &history, minutes: &minutes)
        let c = enqueue("C", capture: token, history: &history, minutes: &minutes)
        XCTAssertNil(queue.append(a))
        XCTAssertNil(queue.append(b))
        let skipped = try XCTUnwrap(queue.append(c))
        XCTAssertEqual(skipped.id, a.id)
        XCTAssertTrue(history.finishTranslation(skipped, notice: "积压"))
        XCTAssertEqual(queue.next()?.id, b.id)
        XCTAssertTrue(history.finishTranslation(b, missingPack: b.pair))
        XCTAssertTrue(history.completeLocalEntry(b.id, pair: b.pair, text: "乙"))
        minutes.setTranslation("乙", for: b.id)
        XCTAssertFalse(history.finishTranslation(b, text: "过期"))
        minutes.completeDialogueTranslation(b, text: "过期")
        XCTAssertEqual(minutes.lines[1].translated, "乙")
        queue.remove(c.id)
        XCTAssertNil(queue.next())
        history.cancelPendingTranslations()
        XCTAssertFalse(history.finishTranslation(c, text: "旧会话"))
        XCTAssertTrue(history.entries.allSatisfy { !$0.translationPending })
        XCTAssertEqual(history.entries.map(\.original), ["A", "B", "C"])
        XCTAssertEqual(history.entries.map(\.translated), ["", "乙", ""])
        XCTAssertEqual(history.entries.first?.translationNotice, "积压")
        history = DialogueTranscript(existing: [])
        minutes = MeetingMinutes()
        XCTAssertFalse(history.finishTranslation(a, text: "旧会话"))
        minutes.completeDialogueTranslation(a, text: "旧会话")
        XCTAssertTrue(minutes.lines.isEmpty)
    }

    func testArchivedLineCanCompleteAfterScrollingWindowEvictsIt() {
        var history = DialogueTranscript(existing: [])
        var minutes = MeetingMinutes()
        let ticket = enqueue("first", capture: UUID(), history: &history, minutes: &minutes)
        for _ in 0..<200 { history.addReply(original: "你好", translated: "Hello", kind: .prompt) }
        XCTAssertEqual(history.entries.count, 200)
        XCTAssertFalse(history.finishTranslation(ticket, text: "首句"))
        minutes.completeDialogueTranslation(ticket, text: "首句")
        XCTAssertEqual(minutes.lines.first?.translated, "首句")
    }

    func testPlaybackHandsOffOnceAndRejectsASecondReplyWhileBusy() throws {
        var handoff = DialogueHandoff()
        XCTAssertFalse(handoff.wantsListener)
        handoff.listen()
        let turn = try XCTUnwrap(handoff.beginReply())
        XCTAssertFalse(handoff.wantsListener)
        XCTAssertNil(handoff.beginReply())
        XCTAssertTrue(handoff.finishPlayback(turn))
        XCTAssertTrue(handoff.wantsListener)
        XCTAssertFalse(handoff.finishPlayback(turn))
        handoff.failedReply(turn)
        XCTAssertTrue(handoff.wantsListener)
    }

    func testLateCallbacksCannotReopenMicrophoneAfterPauseFailureOrNextTurn() throws {
        var handoff = DialogueHandoff()
        let paused = try XCTUnwrap(handoff.beginReply())
        handoff.pause()
        XCTAssertFalse(handoff.finishPlayback(paused))
        XCTAssertFalse(handoff.wantsListener)
        let failed = try XCTUnwrap(handoff.beginReply())
        handoff.failedReply(failed)
        XCTAssertFalse(handoff.finishPlayback(failed))
        let next = try XCTUnwrap(handoff.beginReply())
        handoff.failedReply(paused)
        XCTAssertFalse(handoff.finishPlayback(failed))
        XCTAssertFalse(handoff.wantsListener)
        XCTAssertTrue(handoff.finishPlayback(next))
        XCTAssertTrue(handoff.wantsListener)
    }

    func testContextualQuestionUsesTheSpokenAmountInBothLanguages() throws {
        let question = try XCTUnwrap(DialogueQuestion.contextual(in: "The refundable deposit is $50."))
        let english = try XCTUnwrap(question.phrase(in: .english))
        let japanese = try XCTUnwrap(question.phrase(in: .japanese))
        XCTAssertTrue(english.contains("$50"))
        XCTAssertTrue(japanese.contains("$50"))
        XCTAssertNotEqual(english, japanese)
        XCTAssertNil(DialogueQuestion.contextual(in: "It is $50 per day with a $200 deposit."))
        XCTAssertNil(DialogueQuestion.contextual(in: "Could you sign here?"))
    }

    func testGeneralPromptsRemainAvailableWithoutRecognizedSpeech() throws {
        for question in [DialogueQuestion.repeatLast, .slower, .writeNumber] {
            let english = try XCTUnwrap(question.phrase(in: .english))
            let japanese = try XCTUnwrap(question.phrase(in: .japanese))
            XCTAssertFalse(english.isEmpty)
            XCTAssertFalse(japanese.isEmpty)
            XCTAssertNotEqual(english, japanese)
        }
    }

    func testEnglishSpokenAmountWithoutDigitsProducesAClarification() throws {
        let question = try XCTUnwrap(DialogueQuestion.contextual(in: "The deposit is fifty dollars."))
        let prompt = try XCTUnwrap(question.phrase(in: .english)).lowercased()
        XCTAssertTrue(prompt.contains("fifty") || prompt.contains("50"))
        XCTAssertTrue(prompt.contains("dollar") || prompt.contains("$"))
        XCTAssertNil(DialogueQuestion.contextual(in: "The room has a wonderful view."))
    }

    func testTravelShortcutsFollowThePartnerLanguageAndUseTranslationForOtherLanguages() throws {
        let general = DialogueQuestion.allCases
        XCTAssertEqual(general, [.repeatLast, .slower, .writeNumber])
        for code in ["en", "ja", "ko", "es", "fr", "de", "it", "pt"] {
            let lang = try XCTUnwrap(AppLanguage(rawValue: code))
            let phrases = try general.map { try XCTUnwrap($0.phrase(in: lang)) }
            XCTAssertEqual(Set(phrases).count, 3)
            XCTAssertTrue(phrases.allSatisfy { !$0.isEmpty })
        }
        let swahili = try XCTUnwrap(AppLanguage(rawValue: "sw"))
        for question in general {
            XCTAssertNil(question.phrase(in: swahili))
            XCTAssertEqual(question.prompt, question.label)
        }
    }

    func testAnExplicitSpokenAlternativeCarriesBothNumbers() throws {
        let english = try XCTUnwrap(DialogueQuestion.contextual(in: "Was that fifteen or fifty?"))
        let englishText = try XCTUnwrap(english.phrase(in: .english)).lowercased()
        XCTAssertTrue(englishText.contains("fifteen") || englishText.contains("15"))
        XCTAssertTrue(englishText.contains("fifty") || englishText.contains("50"))

        let japanese = try XCTUnwrap(DialogueQuestion.contextual(in: "15または50ですか。"))
        let japaneseText = try XCTUnwrap(japanese.phrase(in: .japanese))
        XCTAssertTrue(japaneseText.contains("15"))
        XCTAssertTrue(japaneseText.contains("50"))
    }

    func testSeparateChargesMustNotBeOfferedAsAChoice() {
        XCTAssertNil(DialogueQuestion.contextual(in: "Fifteen dollars per day, plus fifty dollars as a deposit."))
        XCTAssertNil(DialogueQuestion.contextual(in: "料金は1500円、保証金は5000円です。"))
    }

    private func caption(_ original: String, translated: String) -> Caption {
        var caption = Caption(id: UUID(), original: original)
        caption.translated = translated
        caption.status = .complete
        return caption
    }

    func testTranscriptUpdatesInPlaceAndPreservesDialogueOrder() {
        let earlier = caption("Previous conversation", translated: "先前会话")
        var timeline = DialogueTranscript(existing: [earlier])
        var payment = caption("The deposit is $50.", translated: "")
        timeline.observe([earlier, payment])
        payment.translated = "押金是 50 美元。"
        timeline.observe([earlier, payment])
        timeline.addReply(original: "押金什么时候退？", translated: "When is it refunded?", kind: .reply(.english))
        let refund = caption("On checkout.", translated: "退房时。")
        timeline.observe([payment, refund])
        timeline.observe([payment, refund])
        XCTAssertEqual(timeline.entries.map(\.original), [payment.original, "押金什么时候退？", refund.original])
        XCTAssertEqual(timeline.entries.map(\.translated), [payment.translated, "When is it refunded?", refund.translated])
    }

    func testRevisionRemovesTheSupersededPriceFromCurrentConversation() {
        var timeline = DialogueTranscript(existing: [])
        var oldPrice = caption("The deposit is $15.", translated: "押金是 15 美元。")
        oldPrice.isProvisional = true
        timeline.observe([oldPrice])
        oldPrice.status = .superseded
        var newPrice = caption("The deposit is $50.", translated: "押金是 50 美元。")
        newPrice.status = .corrected
        timeline.observe([oldPrice, newPrice])
        timeline.observe([oldPrice, newPrice])
        XCTAssertEqual(timeline.entries.map(\.original), [newPrice.original])
    }
}
