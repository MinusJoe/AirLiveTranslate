import Foundation
import XCTest
@testable import AirPodsTranslator

final class SpeechLanguageSwitchTests: XCTestCase {
    private let left = "Your room is ready."
    private let right = "明日は何時ですか。"
    private var phrase: String { left + " " + right }

    private func switchFor(_ text: String, left: AppLanguage, right: AppLanguage,
                           acoustic: AppLanguage? = .english, score: Double = 0.98,
                           alternative: Double = 0.01) -> SpeechLanguageSwitch? {
        SpeechLanguageSwitch.detect(text, acoustic: acoustic) { part in
            .init(language: text.hasPrefix(part) ? left : right, probability: score, runnerUp: alternative)
        }
    }

    func testLocalEvidencePreservesWordsAndPunctuationForOneClearSwitch() throws {
        let spanish = try XCTUnwrap(AppLanguage(rawValue: "es"))
        let examples: [(String, AppLanguage, String, AppLanguage)] = [
            (left, .english, right, .japanese),
            ("我想办理入住，", .chinese, "Could you help me?", .english),
            ("Welcome to our hotel", .english, "예약을 확인해 주세요", .korean),
            ("这是您的房卡。", .chinese, "どうもありがとうございます。", .japanese),
            ("The restaurant opens tomorrow.", .english, "El desayuno está incluido.", spanish)
        ]
        for (a, from, b, to) in examples {
            let original = a + " " + b
            let split = try XCTUnwrap(switchFor(original, left: from, right: to, acoustic: to), original)
            XCTAssertEqual(split.first, .init(text: a, source: from))
            XCTAssertEqual(split.second, .init(text: b, source: to))
        }
    }

    func testUncertainConflictingOrSameLanguageEvidenceLeavesOneUtterance() {
        XCTAssertNil(switchFor(phrase, left: .english, right: .japanese, acoustic: nil))
        XCTAssertNil(switchFor(phrase, left: .english, right: .japanese, acoustic: .korean))
        XCTAssertNil(switchFor(phrase, left: .english, right: .japanese, score: 0.74))
        XCTAssertNil(switchFor(phrase, left: .english, right: .japanese, score: 0.84, alternative: 0.49))
        XCTAssertNil(switchFor(phrase, left: .english, right: .japanese, score: .nan))
        XCTAssertNil(switchFor(phrase, left: .english, right: .chinese))
        XCTAssertNil(switchFor(phrase, left: .english, right: .english))
        let latin = "Your room is ready. El desayuno está incluido."
        XCTAssertNil(switchFor(latin, left: .english, right: .init(rawValue: "es") ?? .english, score: 0.87))
    }

    func testTinyAnswersNamesContactDetailsAndThreeRunsDoNotTriggerModelWork() {
        for text in ["OK 明天早上出发", "Thank you 你好", "这里是 New York", "请问有 Apple Watch 吗",
                     "We leave at 12:30 明天出发", "Email team@example.com 谢谢大家",
                     "Please visit https://example.com 谢谢大家", "Good morning 欢迎光临 Have a seat",
                     "Thank you very much", String(repeating: "Hello ", count: 100) + "明天出发"] {
            var calls = 0
            let split = SpeechLanguageSwitch.detect(text, acoustic: .english) { _ in
                calls += 1
                return nil
            }
            XCTAssertNil(split, text)
            XCTAssertEqual(calls, 0, text)
        }
    }

    private func recording() -> TimedSpeechClip {
        TimedSpeechClip(samples: [Float](repeating: 0.02, count: 64_000), endFrame: 128_000)
    }

    private func final(_ split: SpeechLanguageSwitch, cut: Double = 1.62) -> TimedHypothesis {
        TimedHypothesis(text: phrase, source: .english, boundaries: [
            .init(characterOffset: left.count, audioEnd: cut),
            .init(characterOffset: phrase.count, audioEnd: 3.8)
        ], nextLanguageHint: nil, languageSwitch: split)
    }

    func testARealWordBoundaryIsRequiredAndTheTwoAudioRangesAreDisjoint() throws {
        let split = try XCTUnwrap(switchFor(phrase, left: .english, right: .japanese))
        let clip = recording()
        let results = try XCTUnwrap(split.finals(for: final(split), clip: clip, captured: 8.2))
        XCTAssertEqual(results.map(\.source), [.english, .japanese])
        XCTAssertEqual(results.map(\.update.text), [left, right])
        XCTAssertEqual(results.first?.update.start, clip.start)
        XCTAssertEqual(results[0].update.end, clip.start + 1.62, accuracy: 0.001)
        XCTAssertEqual(results[0].update.end, results[1].update.start)
        XCTAssertEqual(results.last?.update.end, clip.end)
        XCTAssertTrue(results.allSatisfy { $0.update.isFinal && $0.update.capturedSeconds == 8.2 })
        for cut in [0.1, 3.7, .infinity, .nan] {
            XCTAssertNil(split.finals(for: final(split, cut: cut), clip: clip, captured: 8))
        }
        for boundaries: [TextAudioBoundary] in [
            [], [.init(characterOffset: left.count, audioEnd: 1.6)],
            [.init(characterOffset: 4, audioEnd: 0.3), .init(characterOffset: phrase.count, audioEnd: 3.5)],
            [.init(characterOffset: left.count, audioEnd: 1.6), .init(characterOffset: phrase.count, audioEnd: 1.2)],
            [.init(characterOffset: left.count, audioEnd: 1.6), .init(characterOffset: phrase.count + 1, audioEnd: 3.5)]
        ] {
            XCTAssertNil(split.cutTime(boundaries: boundaries, duration: 4))
        }
    }

    func testDialogueVoiceStaysWithTheUtteranceAndOverlappingSpeechIsNeverSeparated() throws {
        let split = try XCTUnwrap(switchFor(phrase, left: .english, right: .japanese))
        let voice: [Float] = [0.1, 0.2]
        let row = GroupUtterance(text: phrase, source: .english, embedding: voice, mixed: false)
        let parts = split.dialogueParts(of: row)
        XCTAssertEqual(parts.map(\.text), [left, right])
        XCTAssertEqual(parts.compactMap(\.source), [.english, .japanese])
        XCTAssertTrue(parts.allSatisfy { $0.embedding == voice })
        let overlap = GroupUtterance(text: phrase, source: .english, embedding: nil, mixed: true)
        XCTAssertEqual(split.dialogueParts(of: overlap).map(\.text), [phrase])
        let amended = GroupUtterance(text: left + " extra " + right, source: .english, embedding: nil, mixed: false)
        XCTAssertEqual(split.dialogueParts(of: amended).map(\.text), [amended.text])
    }

    func testOptionalAlignmentHasABoundedBudgetAndDoesNotCompeteWithASecondPass() {
        XCTAssertTrue(SpeechLanguageSwitch.mayAlign(duration: 3.8, elapsed: 0.2, lag: 0.15, alreadyRetried: false))
        XCTAssertFalse(SpeechLanguageSwitch.mayAlign(duration: 0.8, elapsed: 0.2, lag: 0.15, alreadyRetried: false))
        XCTAssertFalse(SpeechLanguageSwitch.mayAlign(duration: 3.8, elapsed: 0.5, lag: 0.15, alreadyRetried: false))
        XCTAssertFalse(SpeechLanguageSwitch.mayAlign(duration: 3.8, elapsed: 0.2, lag: 0.31, alreadyRetried: false))
        XCTAssertFalse(SpeechLanguageSwitch.mayAlign(duration: 3.8, elapsed: 0.2, lag: 0.15, alreadyRetried: true))
    }

    @MainActor
    func testWorkerChecksTheCommitterAtDeliveryAndFallsBackToWholeTextWhenNeeded() async throws {
        let split = try XCTUnwrap(switchFor(phrase, left: .english, right: .japanese))
        for (permit, timed) in [(true, true), (false, true), (true, false)] {
            let result = timed ? final(split) : TimedHypothesis(text: phrase, source: .english,
                boundaries: [], nextLanguageHint: nil, languageSwitch: split)
            var events: [RecognitionUpdate] = []
            var languages: [AppLanguage?] = []
            var windows: [Bool] = []
            let worker = SpeechPreviewWorker(decodeLive: { _, _, _, _ in result }, captured: { 8 },
                                             canSplit: { permit }, onWindow: { windows.append($0) },
                                             receive: { update, source in events.append(update); languages.append(source) })
            try await worker.ingest([recording()], partial: nil, windowLimit: 4)
            try await worker.finish()
            XCTAssertEqual(windows, [true])
            XCTAssertEqual(events.map(\.text), permit && timed ? [left, right] : [phrase])
            XCTAssertEqual(languages.compactMap { $0 }, permit && timed ? [.english, .japanese] : [.english])
            XCTAssertEqual(events.first?.start, 4)
            XCTAssertEqual(events.last?.end, 8)
        }
    }

    @MainActor
    func testPreviouslyCommittedPrefixIsConfirmedOnceAndOnlyTheUnspokenTailIsEmitted() async throws {
        let prefix = "The room is ready"
        let remaining = "but breakfast starts at seven."
        let head = prefix + " " + remaining
        let text = head + " " + right
        let split = try XCTUnwrap(switchFor(text, left: .english, right: .japanese))
        let result = TimedHypothesis(text: text, source: .english, boundaries: [
            .init(characterOffset: head.count, audioEnd: 2.9), .init(characterOffset: text.count, audioEnd: 3.9)
        ], nextLanguageHint: nil, languageSwitch: split)
        var stream = AutomaticInterpretationStream()
        var committed: [UUID] = []
        for end in [5.8, 6.2] {
            let input = RecognitionUpdate(text: head, isFinal: false, start: 4, end: end,
                                          boundaries: [.init(characterOffset: prefix.count, audioEnd: 5)])
            let batch = stream.process(input, source: .english, target: .chinese, now: end)
            committed += batch.segments.map(\.segment.id)
        }
        XCTAssertEqual(committed.count, 1)
        var deliveries: [CommitBatch] = []
        let worker = SpeechPreviewWorker(decodeLive: { _, _, _, _ in result }, captured: { 8 },
                                         canSplit: { stream.pendingIDs.isEmpty }, onWindow: { _ in },
                                         receive: { update, source in
            deliveries.append(stream.process(update, source: source, target: .chinese, now: 8))
        })
        try await worker.ingest([recording()], partial: nil, windowLimit: 4)
        try await worker.finish()
        XCTAssertEqual(deliveries.count, 1)
        XCTAssertEqual(deliveries.first?.confirmedIDs, committed)
        XCTAssertEqual(deliveries.first?.segments.map(\.segment.text), [remaining + " " + right])
        XCTAssertTrue(stream.pendingIDs.isEmpty)
    }
}
