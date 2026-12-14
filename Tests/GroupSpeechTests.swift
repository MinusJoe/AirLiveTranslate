import XCTest
@testable import AirPodsTranslator

final class GroupSpeechTests: XCTestCase {
    func testTwoNonChineseLanguagesKeepTheirSidesAcrossCorrectionsAndGuestChanges() throws {
        let french = try XCTUnwrap(AppLanguage(rawValue: "fr"))
        var gallery = VoiceGallery()
        let party = gallery.identify(nil, owner: [], language: .japanese, home: .japanese)
        XCTAssertEqual(party, .languageSide(.japanese))
        let outgoing = GroupDirection(source: .japanese, partner: french, party: party, enrolled: false,
                                      mixed: false, home: .japanese)
        XCTAssertEqual(outgoing.target, french)
        XCTAssertFalse(outgoing.automaticHeadphones)
        var transcript = DialogueTranscript(existing: [])
        let id = transcript.addSpoken(.init(text: "一泊", source: .japanese, embedding: nil, mixed: false),
                                      translation: "Une nuit", party: party, direction: outgoing, partner: french)
        XCTAssertEqual(transcript.editorForCorrection(of: id)?.homeLanguage, .japanese)
        XCTAssertTrue(transcript.recordCorrection(of: id, original: "二泊", translated: "Deux nuits"))
        let edited = try XCTUnwrap(transcript.entries.last)
        XCTAssertEqual(edited.sourceLanguage, .japanese)
        XCTAssertEqual(ReadingLine(entry: edited, time: nil)?.text, "二泊")
        let counter = CounterText(edited, fallbackPartner: .english)
        XCTAssertEqual(counter.home, .japanese)
        XCTAssertEqual(counter.homeText, "二泊")
        XCTAssertEqual(counter.foreign, "Deux nuits")
        let incoming = GroupDirection(source: .korean, partner: french, party: .guest(0), enrolled: false,
                                      mixed: false, automatic: true, home: .japanese)
        XCTAssertEqual(incoming.nextReplyLanguage, .korean)
        XCTAssertTrue(incoming.automaticHeadphones)
        let next = transcript.addSpoken(.init(text: "네", source: .korean, embedding: nil, mixed: false),
                                        translation: "はい", party: .guest(0), direction: incoming, partner: .korean)
        let reassigned = try XCTUnwrap(transcript.reassign(next, to: .guest(1), source: .korean, translation: "はい"))
        XCTAssertEqual(reassigned.translatedLanguage, .japanese)
        XCTAssertEqual(reassigned.playback(in: .headphones), .earpiece(.japanese))
        XCTAssertTrue(reassigned.mayAutoPlayAfterAssignment(on: .headphones))
        XCTAssertEqual(DialogueQuestion.slower.phrase(in: .chinese), "请慢一点")
    }

    func testExtendedLanguageTagsUseTheDetectedTokenAndLogProbability() throws {
        for code in ["fr", "es", "de", "ar", "th", "vi", "sw"] {
            let lang = try XCTUnwrap(AppLanguage(rawValue: code))
            XCTAssertEqual(SpokenLanguage.whisper(tag: code, logProbability: log(0.9)), lang)
            XCTAssertNil(SpokenLanguage.whisper(tag: code, logProbability: log(0.3)))
            let direction = GroupDirection(source: lang, partner: .english, party: .guest(0), enrolled: false, mixed: false, automatic: true)
            XCTAssertEqual(direction.nextReplyLanguage, lang)
            XCTAssertEqual(direction.target, .chinese)
        }
        XCTAssertNil(SpokenLanguage.whisper(tag: "en", logProbability: nil))
        XCTAssertNil(SpokenLanguage.whisper(tag: "es", logProbability: .nan))
        XCTAssertNil(SpokenLanguage.whisper(tag: "unknown", logProbability: 0))
    }

    func testAlternatingLanguagesStayWithEachQueuedUtterance() throws {
        var queue = SegmentQueue()
        let inputs = [("en", "Please sign here.", AppLanguage.english),
                      ("ja", "ここに署名してください。", .japanese), ("ko", "여기에 서명해 주세요.", .korean)]
        for (index, item) in inputs.enumerated() {
            var segment = SpeechSegment(text: item.1, start: Double(index), end: Double(index + 1))
            segment.sourceLanguage = SpokenLanguage.identify(tag: item.0, probability: 0.92)
            XCTAssertNil(SpokenLanguage.originalOnlyReason(source: segment.sourceLanguage, target: .chinese))
            try queue.append(segment)
        }
        for item in inputs {
            let segment = try XCTUnwrap(queue.pop())
            XCTAssertEqual(segment.sourceLanguage, item.2)
            XCTAssertEqual(segment.text, item.1)
        }
        for tag in ["nospeech", "yue", "unknown"] { XCTAssertNil(SpokenLanguage.identify(tag: tag, probability: 0.99)) }
        XCTAssertNil(SpokenLanguage.identify(tag: "ko", probability: 0.59))
        XCTAssertNil(SpokenLanguage.identify(tag: "ja", probability: .nan))
        XCTAssertNotNil(SpokenLanguage.originalOnlyReason(source: nil, target: .chinese))
        XCTAssertNotNil(SpokenLanguage.originalOnlyReason(source: .korean, target: .korean))
    }

    func testFastWindowTimestampsIncludeSilenceAndBoundContinuousSpeech() throws {
        var windows = UtteranceWindower(fast: true)
        XCTAssertTrue(windows.appendTimed(Array(repeating: 0, count: 16_000)).isEmpty)
        let long = windows.appendTimed(Array(repeating: 0.12, count: 80_000))
        XCTAssertEqual(long.count, 1)
        let first = try XCTUnwrap(long.first)
        XCTAssertEqual(first.start, 0.84, accuracy: 0.001)
        XCTAssertEqual(first.end - first.start, 4, accuracy: 0.001)
        let last = try XCTUnwrap(windows.finishTimed())
        XCTAssertEqual(last.start, first.end, accuracy: 0.001)
        XCTAssertEqual(last.end, 6, accuracy: 0.001)
    }

    func testDialogueRepliesFollowTheLastClearGuestAndHistoryKeepsItsLanguage() {
        var history = DialogueTranscript(existing: [])
        var replyLanguage = AppLanguage.english
        for language in [AppLanguage.english, .japanese, .korean] {
            let direction = GroupDirection(source: language, partner: replyLanguage, party: .guest(0), enrolled: true, mixed: false, automatic: true)
            XCTAssertEqual(direction.target, .chinese)
            XCTAssertTrue(direction.automaticHeadphones)
            replyLanguage = direction.nextReplyLanguage
            history.addSpoken(GroupUtterance(text: language.name, source: language, embedding: nil, mixed: false),
                              translation: "译文", party: .guest(0), direction: direction, partner: direction.partnerLanguage)
        }
        XCTAssertEqual(history.entries.map(\.partnerLanguage), [.english, .japanese, .korean])
        XCTAssertEqual(GroupDirection(source: .chinese, partner: replyLanguage, party: .wearer, enrolled: true, mixed: false, automatic: true).target, .korean)
        XCTAssertEqual(GroupDirection(source: .japanese, partner: replyLanguage, party: .unidentified, enrolled: true, mixed: true, automatic: true).nextReplyLanguage, .korean)
    }

    private func voice(_ index: Int) -> [Float] {
        var vector = [Float](repeating: 0, count: VoiceGallery.dimension)
        vector[index] = 1
        return vector
    }

    func testEnrolledWearerAcrossLanguagesAndTwoEnglishGuests() {
        let samples = [voice(0), voice(1)]
        var gallery = VoiceGallery()
        XCTAssertEqual(gallery.identify(voice(0), owner: samples, language: .chinese), .wearer)
        XCTAssertEqual(gallery.identify(voice(1), owner: samples, language: .english), .wearer)
        XCTAssertEqual(gallery.identify(voice(1), owner: samples, language: nil), .wearer)
        XCTAssertEqual(gallery.identify(voice(2), owner: samples, language: .english), .guest(0))
        XCTAssertEqual(gallery.identify(voice(3), owner: samples, language: .english), .guest(1))
        XCTAssertEqual(gallery.identify(voice(2), owner: samples, language: .chinese), .guest(0))
        var fresh = VoiceGallery()
        XCTAssertEqual(fresh.identify(voice(3), owner: samples, language: .english), .guest(0))
    }

    func testMissingUnreliableAndTiedEmbeddingsDoNotClaimIdentity() {
        var gallery = VoiceGallery()
        XCTAssertNil(VoiceGallery.unit([.nan]))
        XCTAssertNil(VoiceGallery.unit([Float](repeating: 0, count: 256)))
        XCTAssertEqual(gallery.identify(nil, owner: [], language: .chinese), .languageSide(.chinese))
        XCTAssertEqual(gallery.identify(nil, owner: [voice(0)], language: .chinese), .unidentified)
        _ = gallery.identify(voice(1), owner: [voice(0)], language: .english)
        var tied = voice(0)
        tied[1] = 1
        XCTAssertEqual(gallery.identify(tied, owner: [voice(0)], language: .english), .unidentified)
    }

    func testPublicPlaybackNeedsATapAndPrivateAudioFollowsTheForeignGuest() {
        for source in [AppLanguage.chinese, .english] {
            let mine = GroupDirection(source: source, partner: .english, party: .wearer, enrolled: true, mixed: false)
            XCTAssertEqual(mine.target, .english)
            XCTAssertTrue(mine.isOutgoingReply)
            XCTAssertFalse(mine.automaticHeadphones)
        }
        for id in 0...1 {
            let other = GroupDirection(source: .english, partner: .english, party: .guest(id), enrolled: true, mixed: false)
            XCTAssertEqual(other.target, .chinese)
            XCTAssertFalse(other.isOutgoingReply)
            XCTAssertTrue(other.automaticHeadphones)
        }
        XCTAssertFalse(GroupDirection(source: .english, partner: .english, party: .unidentified,
                                      enrolled: true, mixed: false).automaticHeadphones)
        XCTAssertFalse(GroupDirection(source: .english, partner: .english, party: .unidentified,
                                      enrolled: false, mixed: true).automaticHeadphones)
    }

    func testPhoneModeShowsBothTranslationsAndUsesTheirOwnLanguageOnTap() throws {
        var history = DialogueTranscript(existing: [])
        for (source, guest, expected) in [(AppLanguage.chinese, VoiceParty.wearer, AppLanguage.english),
                                          (.english, .guest(0), .chinese), (.english, .guest(1), .chinese)] {
            let direction = GroupDirection(source: source, partner: .english, party: guest,
                                           enrolled: true, mixed: false, device: .phone)
            XCTAssertEqual(direction.target, expected)
            XCTAssertFalse(direction.automaticHeadphones)
            let line = GroupUtterance(text: "original", source: source, embedding: nil, mixed: false)
            history.addSpoken(line, translation: "translation", party: guest, direction: direction, partner: .english)
            let row = try XCTUnwrap(history.entries.last)
            XCTAssertEqual(row.playback(in: .phone), .phoneSpeaker(expected))
            XCTAssertEqual(row.playback(in: .headphones), guest == .wearer ? .phoneSpeaker(.english) : .earpiece(.chinese))
        }
    }

    func testPlaybackUsesRecordedTargetEvenForOverlappingSpeechOrLaterLanguageChange() throws {
        var history = DialogueTranscript(existing: [])
        let mixed = GroupUtterance(text: "你好", source: .chinese, embedding: nil, mixed: true)
        let direction = GroupDirection(source: .chinese, partner: .japanese, party: .unidentified,
                                       enrolled: false, mixed: true, device: .phone)
        history.addSpoken(mixed, translation: "こんにちは", party: .unidentified, direction: direction, partner: .japanese)
        let row = try XCTUnwrap(history.entries.last)
        XCTAssertEqual(row.kind, .heard)
        XCTAssertFalse(direction.automaticHeadphones)
        XCTAssertEqual(row.playback(in: .phone), .phoneSpeaker(.japanese))
        history.addReply(original: "请再说一遍", translated: "Say that again, please.", kind: .prompt, language: .english)
        XCTAssertEqual(history.entries.last?.playback(in: .phone), .phoneSpeaker(.english))
        XCTAssertEqual(history.entries.first?.playback(in: .phone), .phoneSpeaker(.japanese))
    }

    func testObsoleteMissingAndTypedTranslationsHaveNoPlaybackButton() throws {
        var history = DialogueTranscript(existing: [])
        history.addReply(original: "三晚", translated: "Three nights.", kind: .reply(.english))
        let id = try XCTUnwrap(history.entries.first).id
        XCTAssertTrue(history.recordCorrection(of: id, original: "两晚", translated: "Two nights."))
        XCTAssertNil(history.entries.first?.playback(in: .phone))
        XCTAssertEqual(history.entries.last?.playback(in: .phone), .phoneSpeaker(.english))
        let unknown = GroupUtterance(text: "uncertain", source: nil, embedding: nil, mixed: false)
        history.addSpoken(unknown, translation: "", party: .unidentified, direction: nil, partner: .english)
        XCTAssertNil(history.entries.last?.playback(in: .phone))
        XCTAssertTrue(history.addPartnerInput("0017", editor: DialogueEditor(purpose: .partnerInput, language: .english)))
        XCTAssertNil(history.entries.last?.playback(in: .phone))
    }

    func testLocalPackBackfillsOnlyTheMatchingEntryOnceWithoutStartingAudio() throws {
        let french = try XCTUnwrap(AppLanguage(rawValue: "fr"))
        let pair = LiveLanguagePair(source: french, target: .chinese)
        var history = DialogueTranscript(existing: [])
        let line = GroupUtterance(text: "Bonjour", source: french, embedding: nil, mixed: false)
        let direction = GroupDirection(source: french, partner: french, party: .guest(0), enrolled: false, mixed: false)
        history.addSpoken(line, translation: "", party: .guest(0), direction: direction, partner: french, missingPack: pair)
        let id = try XCTUnwrap(history.entries.first?.id)
        XCTAssertFalse(history.completeLocalEntry(id, pair: LiveLanguagePair(source: .english, target: .chinese), text: "错误方向"))
        XCTAssertFalse(history.completeLocalEntry(id, pair: pair, text: ""))
        XCTAssertTrue(history.completeLocalEntry(id, pair: pair, text: "你好"))
        XCTAssertFalse(history.completeLocalEntry(id, pair: pair, text: "重复"))
        let entry = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(entry.translated, "你好")
        XCTAssertNil(entry.missingPack)
        XCTAssertFalse(entry.audioStarted)
        XCTAssertEqual(entry.playback(in: .phone), .phoneSpeaker(.chinese))
    }

    func testAcousticWindowsKeepLeadingAudioAndFinalWordsWithoutHoldingButton() {
        var gate = UtteranceWindower()
        let silence = [Float](repeating: 0, count: 320 * 12)
        let a = [Float](repeating: 0.1, count: 320 * 16)
        let b = [Float](repeating: 0.2, count: 320 * 12 + 3)
        XCTAssertTrue(gate.append(silence + a).isEmpty)
        let first = gate.append(silence + silence)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?.filter { $0 == 0.1 }.count, a.count)
        XCTAssertTrue(gate.append(b).isEmpty)
        XCTAssertEqual(gate.finish()?.filter { $0 == 0.2 }.count, b.count)
        XCTAssertNil(gate.finish())
    }

    func testEnrollingRequiresLongerSpeechAndRejectsSilence() {
        var gate = UtteranceWindower(enrollment: true)
        XCTAssertTrue(gate.append([Float](repeating: 0, count: 32_000)).isEmpty)
        XCTAssertTrue(gate.append([Float](repeating: 0.1, count: 16_000)).isEmpty)
        XCTAssertNil(gate.finish())
    }

    func testSameLanguageWearerCanShowAndPlayWithoutRetranslationOrChineseCorrection() throws {
        var history = DialogueTranscript(existing: [])
        let line = GroupUtterance(text: "Two nights.", source: .english, embedding: nil, mixed: false)
        let direction = GroupDirection(source: .english, partner: .english, party: .wearer, enrolled: true, mixed: false)
        history.addSpoken(line, translation: line.text, party: .wearer, direction: direction, partner: .english)
        let row = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(row.kind, .reply(.english))
        XCTAssertNil(row.correctionLanguage)
        var minutes = MeetingMinutes()
        minutes.recordDialogue(row)
        XCTAssertEqual(minutes.lines.first?.participant, "我")
        XCTAssertTrue(minutes.export(summary: nil).contains("· 我"))
    }
}
