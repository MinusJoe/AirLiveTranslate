import Foundation
import XCTest
@testable import AirPodsTranslator

final class ListeningScheduleTests: XCTestCase {
    private func segment(_ text: String = "I need a room for two", duration: Double = 1.4,
                         now: Date = Date()) -> SpeechSegment {
        var part = SpeechSegment(text: text, start: 0, end: duration, receivedAt: now, committedAtUptime: 10)
        part.sourceLanguage = .english
        return part
    }

    func testFastAndDelayedSegmentsShortenOnlySoftDeadlines() {
        let usual = TranslationLatencyBudget.streaming(simultaneous: true, dialogue: false, characters: 30)
        let fast = ListeningSchedule(segment: segment(), now: 10, pending: 0, queuedAudio: 0,
                                     simultaneous: true, strategy: .catchUp)
        XCTAssertEqual(fast.pace, .fast)
        XCTAssertEqual(fast.adjust(usual).first, 2.4)
        XCTAssertEqual(fast.adjust(usual).total, usual.total)
        let behind = ListeningSchedule(segment: segment(duration: 4), now: 10, pending: 2, queuedAudio: 0,
                                       simultaneous: true, strategy: .catchUp)
        XCTAssertEqual(behind.adjust(usual).first, 1.4)
        XCTAssertEqual(behind.adjust(usual).deadline(start: 0, lastText: nil, automatic: false), usual.total)
        let full = ListeningSchedule(segment: segment(), now: 15, pending: 4, queuedAudio: 9,
                                     simultaneous: true, strategy: .complete)
        XCTAssertEqual(full.pace, .regular)
        XCTAssertEqual(full.adjust(usual).first, usual.first)
        let ordinary = TranslationLatencyBudget.streaming(simultaneous: false, dialogue: false, characters: 600, listening: true)
        XCTAssertEqual(ordinary.total, 12)
        XCTAssertEqual(TranslationLatencyBudget.streaming(simultaneous: false, dialogue: false, characters: 600).total, 120)
    }

    func testAdaptivePlaybackDoesNotChangeTheUsersFixedRate() {
        let slow = SpeechJob(id: UUID(), captionID: UUID(), language: .chinese, text: "译文", committedAtUptime: 0,
                             queuedAtUptime: 6, estimatedSeconds: 1)
        for strategy in SimultaneousPlayback.allCases {
            XCTAssertEqual(ListeningSchedule.voiceRate(job: slow, base: 0.5, following: 6,
                                                       adaptive: false, simultaneous: true, strategy: strategy), 0.5)
        }
        XCTAssertEqual(ListeningSchedule.voiceRate(job: slow, base: 0.5, following: 6,
                                                   adaptive: true, simultaneous: true, strategy: .complete), 0.5)
        let fast = ListeningSchedule.voiceRate(job: slow, base: 0.5, following: 0,
                                              adaptive: true, simultaneous: true, strategy: .catchUp)
        XCTAssertGreaterThan(fast, 0.5)
        XCTAssertLessThan(fast, 0.55)
        let rapid = SpeechJob(id: UUID(), captionID: UUID(), language: .english, text: "译文",
                              committedAtUptime: 0, queuedAtUptime: 0, estimatedSeconds: 1, sourcePace: 2)
        let rapidRate = ListeningSchedule.voiceRate(job: rapid, base: 0.5, following: 0,
                                                    adaptive: true, simultaneous: true, strategy: .catchUp)
        XCTAssertEqual(rapidRate, 0.54, accuracy: 0.001)
    }

    func testRemoteErrorsDoNotStopNormalCaptureOrSwallowCancellation() {
        let recoverable: [Error] = [URLError(.timedOut), URLError(.notConnectedToInternet),
                                    TranslationServiceIssue.interrupted, TranslationServiceIssue.unavailable(503),
                                    TranslationEndpointFailure(code: 401, hint: "Check credentials"),
                                    PipelineError.message("Incomplete provider response")]
        let cancelled: [Error] = [CancellationError(), URLError(.cancelled)]
        for mode in [false, true] {
            for error in recoverable {
                XCTAssertTrue(ListeningSchedule.keepListening(after: error, simultaneous: mode, remote: true, automaticLanguage: false))
            }
            for error in cancelled {
                XCTAssertFalse(ListeningSchedule.keepListening(after: error, simultaneous: mode, remote: true, automaticLanguage: true))
            }
        }
        for code in [400,422] {
            XCTAssertFalse(TranslationEndpointFailure(code: code, hint: "phrase length").blocksSession)
        }
        for code in [401,403,404] {
            XCTAssertTrue(TranslationEndpointFailure(code: code, hint: "configuration").blocksSession)
        }
        XCTAssertFalse(ListeningSchedule.keepListening(after: PipelineError.message("Wrong route"), simultaneous: false,
                                                       remote: false, automaticLanguage: false))
    }

    func testProviderBacklogPreservesOriginalsAndNeverPlaysStaleWork() throws {
        let now = Date()
        let older = segment("older", now: now.addingTimeInterval(-40))
        let expired = segment("expired", now: now.addingTimeInterval(-25))
        let new = segment("present", now: now)
        let oversized = segment(String(repeating: "A", count: 601))
        var queue = SegmentQueue(capacity: 2)
        var skipped: [UUID] = []
        for item in [older, expired, new, oversized] {
            try queue.appendWhileListening(item) { id, _ in skipped.append(id) }
        }
        XCTAssertEqual(skipped, [older.id, oversized.id])
        let result = try queue.nextWhileListening(now: now) { skipped.append($0) }
        XCTAssertEqual(skipped.last, expired.id)
        XCTAssertEqual(result?.id, new.id)
        XCTAssertTrue(queue.items.isEmpty)
    }

    @MainActor
    func testLateHybridResultBecomesEligibleAfterFirstDeadline() async {
        let progress = TranslationServiceProgress()
        var checks = 0
        do {
            _ = try await progress.run(budget: .init(first: 0, stall: 1, total: 2), automatic: true,
                                       awaitingLocalResult: true, canUseLocal: {
                checks += 1
                return checks > 1
            }, fetch: {
                try await Task.sleep(for: .seconds(3))
                return TranslationStreamResult(text: "late", usedEvents: false)
            })
            XCTFail("Should have used complete local result")
        } catch { XCTAssertEqual(error as? TranslationServiceIssue, .slow) }
        XCTAssertEqual(checks, 2)
    }
}
