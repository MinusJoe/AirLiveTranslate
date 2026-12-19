import Foundation
import XCTest
@testable import AirPodsTranslator

final class LiveReplayQueueTests: XCTestCase {
    private func job(_ at: Double, duration: Double = 0.7, caption: UUID? = UUID(),
                     queued: Double? = nil) -> SpeechJob {
        SpeechJob(id: UUID(), captionID: caption, language: .english, text: "A short sentence", committedAtUptime: at,
                  queuedAtUptime: queued ?? at, estimatedSeconds: duration)
    }

    func testLeaseRejectsDifferentOutputEngineSideMonoAndOlderReplay() {
        let route = UUID()
        let lease = LiveReplayLease(route: route, outputUID: "ears", side: .right, speed: .slower)
        var output = OutputCapability(channelCount: 2, hasLeftRightLabels: true,
                                      systemMono: false, isHeadphones: true)
        func authorized(_ id: UUID?, generation: UUID, uid: String?, side: OutputSide) -> Bool {
            lease.accepts(id, route: generation, outputUID: uid, selected: side, output: output)
        }
        XCTAssertTrue(authorized(lease.id, generation: route, uid: "ears", side: .right))
        XCTAssertFalse(authorized(nil, generation: route, uid: "ears", side: .right))
        XCTAssertFalse(authorized(UUID(), generation: route, uid: "ears", side: .right))
        XCTAssertFalse(authorized(lease.id, generation: UUID(), uid: "ears", side: .right))
        XCTAssertFalse(authorized(lease.id, generation: route, uid: "other", side: .right))
        XCTAssertFalse(authorized(lease.id, generation: route, uid: nil, side: .right))
        XCTAssertFalse(authorized(lease.id, generation: route, uid: "ears", side: .left))
        output.systemMono = true
        XCTAssertFalse(authorized(lease.id, generation: route, uid: "ears", side: .right))
        let both = LiveReplayLease(route: route, outputUID: "ears", side: .both, speed: .faster)
        XCTAssertTrue(both.accepts(both.id, route: route, outputUID: "ears", selected: .both, output: output))
        output.isHeadphones = false
        XCTAssertFalse(both.accepts(both.id, route: route, outputUID: "ears", selected: .both, output: output))
    }

    func testShortUnscheduledSentenceResumesInOrderWithoutSelectedOrAlreadyAudibleJobs() throws {
        let interrupted = job(10), selected = job(10.1), fresh = job(10.2)
        let selectedID = try XCTUnwrap(selected.captionID)
        let audibleID = try XCTUnwrap(interrupted.captionID)
        var queue = SpeechPlaybackQueue()
        _ = queue.append(selected)
        _ = queue.append(fresh)
        let dropped = queue.holdForLiveReplay(interrupted: interrupted, now: 10.5, excluding: [selectedID])
        XCTAssertEqual(dropped.map(\.id), [selected.id])
        XCTAssertEqual(queue.items.map(\.id), [interrupted.id, fresh.id])
        let latest = job(10.6)
        let excluded = queue.holdForLiveReplay(latest, now: 10.7, excluding: [selectedID, audibleID])
        XCTAssertEqual(excluded.map(\.id), [interrupted.id])
        XCTAssertEqual(queue.items.map(\.id), [fresh.id, latest.id])
    }

    func testLongReplayRetainsOnlyFreshSuffixEvenWithCompletePlaybackPolicy() {
        var queue = SimultaneousPlayback.complete.queue
        let jobs = (0..<32).map { job(Double($0), duration: 1.0) }
        for (i, item) in jobs.enumerated() {
            queue.holdForLiveReplay(item, now: Double(i), excluding: [])
            XCTAssertLessThanOrEqual(queue.estimatedDuration, 3)
            XCTAssertLessThanOrEqual(queue.items.count, 3)
        }
        XCTAssertEqual(queue.items.map(\.id), jobs.suffix(3).map(\.id))
        queue.holdForLiveReplay(now: 33.5, excluding: [])
        XCTAssertEqual(queue.items.map(\.id), [jobs[31].id])
        queue.holdForLiveReplay(now: 35, excluding: [])
        XCTAssertTrue(queue.items.isEmpty)
    }

    func testEstimatedStartAndLateTranslationsRespectTimeHorizonAndSkipCutoff() {
        var queue = SpeechPlaybackQueue()
        let slow = job(17.1, duration: 1.8), later = job(17.2, duration: 0.8)
        _ = queue.append(slow)
        queue.holdForLiveReplay(later, now: 20, excluding: [])
        XCTAssertEqual(queue.items.map(\.id), [later.id])
        let late = job(14, queued: 20.1)
        XCTAssertEqual(queue.holdForLiveReplay(late, now: 20.1, excluding: []).map(\.id), [late.id])
        queue.holdForLiveReplay(job(20.5), now: 20.5, excluding: [], cutoff: 20.4)
        XCTAssertEqual(queue.items.map(\.committedAtUptime), [20.5])
    }

    func testDuplicatesCorrectionsAndInvalidTimingNeverGrowOrReviveExpiredJobs() {
        var queue = SpeechPlaybackQueue()
        let caption = UUID()
        let first = job(10, caption: caption), replacement = job(10.1, caption: caption)
        queue.holdForLiveReplay(first, interrupted: job(9.9, caption: nil), now: 10, excluding: [])
        XCTAssertEqual(queue.items.map(\.id), [first.id])
        let dropped = queue.holdForLiveReplay(replacement, now: 10.1, excluding: [])
        XCTAssertTrue(dropped.isEmpty)
        let correction = job(10.2, caption: nil)
        queue.holdForLiveReplay(correction, now: 10.2, excluding: [])
        let latestCorrection = job(10.3, caption: nil)
        queue.holdForLiveReplay(latestCorrection, now: 10.3, excluding: [])
        XCTAssertEqual(queue.items.map(\.id), [latestCorrection.id, replacement.id])
        for invalid in [job(.nan), job(11), job(10, duration: .infinity), job(10, duration: 3.1)] {
            XCTAssertEqual(queue.holdForLiveReplay(invalid, now: 10.5, excluding: []).map(\.id), [invalid.id])
        }
        queue.holdForLiveReplay(now: 14, excluding: [])
        XCTAssertTrue(queue.items.isEmpty)
    }

    #if os(iOS)
    @MainActor
    func testNoSessionCannotStartLiveReplayOrConsumeStaleLease() async {
        let audio = AudioController()
        XCTAssertThrowsError(try audio.beginLiveReplay(side: .both, speed: .normal))
        let old = UUID()
        do {
            try await audio.playOriginal([1, 2, 3], liveReplayID: old)
            XCTFail("A stale lease cannot own an output")
        } catch { XCTAssertTrue(error is CancellationError) }
        do {
            try await audio.speak("hello", language: .english, rate: 0.5, liveReplayID: old)
            XCTFail("A stale lease cannot synthesize")
        } catch { XCTAssertTrue(error is CancellationError) }
        audio.endLiveReplay(old)
        XCTAssertFalse(audio.snapshot.hasBeenChecked)
    }
    #endif
}
