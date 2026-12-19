import XCTest
@testable import AirPodsTranslator

final class SessionCoreTests: XCTestCase {
    func testAutomaticDirectionUsesEitherSideOfEverySupportedCombination() {
        for home in AppLanguage.allCases {
            for other in AppLanguage.allCases where other != home {
                let direction = LiveDirection.automatic(other, home: home)
                XCTAssertEqual(direction.destination(for: home), other)
                XCTAssertEqual(direction.destination(for: other), home)
                XCTAssertEqual(direction.storedPair(previous: .standard), .init(source: home, target: other))
                XCTAssertEqual(direction.suggestedPacks, [.init(source: home, target: other),
                                                          .init(source: other, target: home)])
            }
        }
        let inbound = LiveDirection.automatic(.japanese, home: .japanese)
        XCTAssertEqual(inbound.destination(for: .korean), .japanese)
        XCTAssertTrue(inbound.suggestedPacks.isEmpty)
        XCTAssertEqual(LiveDirection.automatic(.korean, home: .japanese).destination(for: .english), .korean)
    }

    func testAutomaticDirectionReturnsForeignRepliesInChinese() throws {
        for language in AppLanguage.allCases where language != .chinese {
            let choice = LiveDirection.automatic(language)
            XCTAssertEqual(choice.destination(for: .chinese), language)
            XCTAssertEqual(choice.destination(for: language), .chinese)
            XCTAssertEqual(choice.suggestedPacks, [LiveLanguagePair(source: .chinese, target: language),
                                                    LiveLanguagePair(source: language, target: .chinese)])
            let third: AppLanguage = language == .japanese ? .korean : .japanese
            XCTAssertEqual(choice.destination(for: third), language)
            XCTAssertNotEqual(choice.storedPair(previous: .standard).source, language)
            XCTAssertNotNil(SpokenLanguage.originalOnlyReason(source: nil, target: choice.destination(for: nil)))
        }
        let chinese = LiveDirection.automatic(.chinese)
        XCTAssertTrue(chinese.suggestedPacks.isEmpty)
        XCTAssertEqual(chinese.destination(for: .english), .chinese)
        XCTAssertEqual(chinese.destination(for: .japanese), .chinese)
        XCTAssertNotNil(SpokenLanguage.originalOnlyReason(source: .chinese, target: chinese.destination(for: .chinese)))
        let fixed = LiveDirection.fixed(LiveLanguagePair(source: .chinese, target: .english))
        XCTAssertTrue(fixed.suggestedPacks.isEmpty)
        XCTAssertEqual(fixed.destination(for: .english), .english)
    }

    func testFreshDirectionDefaultsToEnglishButRespectsExplicitSettings() throws {
        let suite = "live-directions-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(LiveDirection.restored(from: defaults), .fixed(.standard))
        defaults.set(["zh-Hans", "en"], forKey: "live.languagePair")
        XCTAssertEqual(LiveDirection.restored(from: defaults), .fixed(.init(source: .chinese, target: .english)))
        defaults.set(true, forKey: "live.automaticSource")
        XCTAssertEqual(LiveDirection.restored(from: defaults), .automatic(.english))
        defaults.set(false, forKey: "live.automaticSource")
        XCTAssertEqual(LiveDirection.restored(from: defaults), .fixed(.init(source: .chinese, target: .english)))
    }

    func testTimingDefaultsAndMigratesWithoutChangingExplicitChoices() throws {
        let suite = "listening-timing-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ListeningTiming.restored(from: defaults), .clause)
        defaults.set("live", forKey: "live.interpretationMode")
        defaults.set(false, forKey: "live.lowLatency")
        XCTAssertEqual(ListeningTiming.restored(from: defaults), .sentence)
        defaults.set("simultaneous", forKey: "live.interpretationMode")
        XCTAssertEqual(ListeningTiming.restored(from: defaults), .clause)
        defaults.set(ListeningTiming.sentence.rawValue, forKey: ListeningTiming.key)
        XCTAssertEqual(ListeningTiming.restored(from: defaults), .sentence)
    }

    func testAlternatingSpeechPreservesEachDestinationInMinutesPlaybackReplayAndLockScreen() throws {
        let direction = LiveDirection.automatic(.english)
        let rows: [(AppLanguage, String, String, AppLanguage)] = [
            (.chinese, "几点退房？", "What time is check-out?", .english),
            (.english, "Before noon.", "中午之前。", .chinese),
            (.japanese, "ありがとう。", "Thank you.", .english)
        ]
        var queue = SegmentQueue()
        var speech = SpeechPlaybackQueue()
        var captions: [Caption] = []
        var minutes = MeetingMinutes()
        var stream = AutomaticInterpretationStream()
        let origin = Date(timeIntervalSince1970: 500)
        for (i, row) in rows.enumerated() {
            let target = direction.destination(for: row.0)
            let start = Double(i)
            let update = RecognitionUpdate(text: row.1, isFinal: true, start: start, end: start + 1)
            let batch = stream.process(update, source: row.0, target: target, now: start + 1)
            minutes.ingest(batch, audioOrigin: origin, source: row.0, target: target)
            var segment = try XCTUnwrap(batch.segments.first?.segment)
            segment.sourceLanguage = row.0
            segment.targetLanguage = target
            try queue.append(segment)
        }
        for row in rows {
            let segment = try XCTUnwrap(queue.pop())
            let target = try XCTUnwrap(segment.targetLanguage)
            XCTAssertEqual(target, row.3)
            var caption = Caption(id: segment.id, original: segment.text, targetLanguage: target, sourceLanguage: row.0)
            caption.detectedLanguage = row.0
            caption.translated = row.2
            caption.status = .unspoken
            captions.append(caption)
            minutes.setTranslation(row.2, for: segment.id)
            let job = SpeechJob(id: UUID(), captionID: segment.id, language: target, text: row.2,
                                committedAtUptime: 1, queuedAtUptime: 1, estimatedSeconds: 1)
            XCTAssertTrue(speech.append(job).isEmpty)
            let lock = try XCTUnwrap(LockScreenCaptions.bilingual.preview(
                in: captions, expiresByID: [segment.id: origin.addingTimeInterval(45)], now: origin))
            XCTAssertEqual(lock.source, row.0)
            XCTAssertEqual(lock.target, row.3)
        }
        let destinations: [AppLanguage] = [.english, .chinese, .english]
        XCTAssertEqual(minutes.lines.compactMap(\.targetLanguage), destinations)
        XCTAssertEqual(speech.items.map(\.language), destinations)
        XCTAssertEqual(ReplayPlan.make(from: captions).items.map(\.language), destinations)
    }

    func testWhisperBaseLanguagesHaveStableUniqueIDsAndRestoreSupportedPairs() throws {
        XCTAssertEqual(Set(AppLanguage.allCases.map(\.rawValue)).count, 99)
        for language in AppLanguage.allCases where language != .chinese {
            let pair = LiveLanguagePair(source: language, target: .chinese)
            XCTAssertEqual(LiveLanguagePair.restore([pair.source.rawValue, pair.target.rawValue]), pair)
        }
        XCTAssertEqual(AppLanguage(rawValue: "zh"), .chinese)
        XCTAssertEqual(AppLanguage(rawValue: "jw")?.rawValue, "jv")
        XCTAssertEqual(AppLanguage(rawValue: "tl")?.rawValue, "fil")
        XCTAssertNil(AppLanguage(rawValue: "yue")) // not in multilingual Base
        let french = try XCTUnwrap(AppLanguage(rawValue: "fr"))
        XCTAssertEqual(LanguageSearch("法").languages(in: [french]), [french])
        XCTAssertEqual(LanguageSearch("fran").languages(in: [french]), [french])
        XCTAssertEqual(SpeechVariant.supported(for: french, identifiers: ["fr_CA","en-US","fr-FR","fr_CA"]).count, 2)
        let invalid: [[String]?] = [nil, [], ["en"], ["ja", "ja"], ["unknown", "en"]]
        for saved in invalid {
            XCTAssertEqual(LiveLanguagePair.restore(saved), .standard)
        }
    }

    func testLanguageSearchAcceptsNamesCodesAndPinyinWithinTheAvailableChoices() throws {
        let french = try XCTUnwrap(AppLanguage(rawValue: "fr"))
        let spanish = try XCTUnwrap(AppLanguage(rawValue: "es"))
        let visible = [spanish, french, .japanese]
        for query in ["法语", "French", "francais", "FRANÇAIS", " ＦＲ ", "fayu", "fa yu"] {
            XCTAssertEqual(LanguageSearch(query).languages(in: visible).first, french, query)
        }
        XCTAssertEqual(LanguageSearch("Spanish").languages(in: visible), [spanish])
        XCTAssertEqual(LanguageSearch("日本語").languages(in: visible), [.japanese])
        XCTAssertTrue(LanguageSearch("German").languages(in: visible).isEmpty)
        XCTAssertTrue(LanguageSearch("xyzxyz").languages(in: visible).isEmpty)
        XCTAssertEqual(LanguageSearch("  \n").languages(in: visible), visible)
        XCTAssertEqual(LanguageSearch("en").languages(in: [french, .english]).first, .english)
        XCTAssertEqual(LanguageSearch("tl").languages(in: AppLanguage.allCases).first?.rawValue, "fil")
        XCTAssertTrue(LanguageSearch("auto").matchesAutomatic)
        XCTAssertFalse(LanguageSearch("French").matchesAutomatic)
    }

    func testRegionSearchKeepsRegionalResultsDistinct() {
        let offered: [SpeechVariant] = [.englishUS, .englishUK, .japaneseJapan]
        for query in ["英国", "United Kingdom", " en_GB "] {
            XCTAssertEqual(LanguageSearch(query).regions(in: offered), [.englishUK], query)
        }
        XCTAssertEqual(LanguageSearch("英语").regions(in: offered), [.englishUS, .englishUK])
        XCTAssertTrue(LanguageSearch("en-AU").regions(in: offered).isEmpty)
        XCTAssertEqual(LanguageSearch("").regions(in: offered), offered)
    }

    func testEndingSessionRejectsLateTranslation() {
        var epoch = SessionEpoch()
        let first = epoch.advance()
        XCTAssertTrue(epoch.accepts(first))
        epoch.advance()
        XCTAssertFalse(epoch.accepts(first))
        let next = epoch.advance()
        XCTAssertTrue(epoch.accepts(next))
        XCTAssertFalse(epoch.accepts(first))
    }

    func testFinalizationDeduplicatesRangesButPreservesRepeatedSpeech() {
        var ledger = FinalizationLedger()
        XCTAssertNotNil(ledger.accept(text: "谢谢", start: 0, end: 1))
        XCTAssertNil(ledger.accept(text: "谢谢", start: 0, end: 1))
        XCTAssertNil(ledger.accept(text: "修订", start: 0.5, end: 1.5))
        XCTAssertNotNil(ledger.accept(text: "谢谢", start: 1, end: 2))
        XCTAssertNil(ledger.accept(text: "bad", start: .nan, end: 3))
    }

    func testBacklogDoesNotSilentlyDiscardAcceptedSpeech() throws {
        var queue = SegmentQueue(capacity: 1)
        let accepted = SpeechSegment(text: "hello", start: 0, end: 1)
        try queue.append(accepted)
        XCTAssertThrowsError(try queue.append(SpeechSegment(text: "later", start: 1, end: 2))) {
            XCTAssertEqual($0 as? PipelineError, .backlog)
        }
        XCTAssertEqual(try queue.pop()?.id, accepted.id)
        XCTAssertNil(try queue.pop())
    }

    func testStaleQueuePausesInsteadOfSpeakingOldText() throws {
        let date = Date(timeIntervalSince1970: 100)
        var queue = SegmentQueue()
        try queue.append(SpeechSegment(text: "old", start: 0, end: 1, receivedAt: date))
        XCTAssertThrowsError(try queue.pop(now: date.addingTimeInterval(21))) {
            XCTAssertEqual($0 as? PipelineError, .staleSegment)
        }
        XCTAssertEqual(queue.items.count, 1)
    }

    func testMonoAndUnknownLayoutsCannotClaimSingleEarSupport() {
        var capability = OutputCapability(channelCount: 1, hasLeftRightLabels: false,
                                          systemMono: false, isHeadphones: true)
        XCTAssertTrue(capability.permits(.both))
        XCTAssertFalse(capability.permits(.right))
        capability.channelCount = 2
        XCTAssertFalse(capability.permits(.left))
        capability.hasLeftRightLabels = true
        XCTAssertTrue(capability.permits(.left))
        capability.systemMono = true
        XCTAssertFalse(capability.permits(.left))
        capability.systemMono = false
        capability.isHeadphones = false
        XCTAssertFalse(capability.permits(.both))
    }

    func testQueueCharacterBudgetAndOversizedInput() throws {
        var queue = SegmentQueue(characterLimit: 5)
        try queue.append(SpeechSegment(text: "12345", start: 0, end: 1))
        XCTAssertThrowsError(try queue.append(SpeechSegment(text: "6", start: 1, end: 2)))
        var large = SegmentQueue()
        XCTAssertThrowsError(try large.append(SpeechSegment(text: String(repeating: "a", count: 601), start: 0, end: 1))) {
            XCTAssertEqual($0 as? PipelineError, .oversizedSegment)
        }
    }
}
