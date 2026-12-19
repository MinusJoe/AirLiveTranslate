import Foundation
import XCTest
@testable import AirPodsTranslator

final class TranslationServiceHealthTests: XCTestCase {
    func testRetryEligibilityExcludesAuthCancellationAndConfiguration() {
        for status in [301, 400, 401, 403, 404, 409, 422, 451] {
            XCTAssertNil(TranslationServiceIssue.temporaryHTTP(status))
        }
        for status in [408, 429, 500, 502, 503, 504] {
            XCTAssertEqual(TranslationServiceIssue.temporaryHTTP(status), .unavailable(status))
        }
        XCTAssertNil(TranslationServiceIssue.classify(CancellationError()))
        XCTAssertNil(TranslationServiceIssue.classify(PipelineError.message("HTTP 503")))
        for code in [URLError.Code.cancelled, .userAuthenticationRequired, .badURL, .secureConnectionFailed,
                     .serverCertificateUntrusted, .clientCertificateRequired] {
            XCTAssertNil(TranslationServiceIssue.classify(URLError(code)))
        }
        XCTAssertEqual(TranslationServiceIssue.classify(URLError(.networkConnectionLost)), .interrupted)
        XCTAssertEqual(TranslationServiceIssue.classify(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(TranslationServiceIssue.classify(URLError(.timedOut)), .slow)
    }

    func testRefusalsAndProtocolErrorsAreDifferentFromTransportLoss() {
        let cases: [(MeetingAPI, String, TranslationServiceIssue?)] = [
            (.responses, #"{"type":"response.output_text.delta","delta":"第一"}"#, .interrupted),
            (.chat, #"{"choices":[{"delta":{"content":"第一"}}]}"#, .interrupted),
            (.responses, #"{"type":"response.refusal.delta","delta":"No"}"#, nil),
            (.responses, #"{"type":"response.content_part.added","part":{"type":"refusal"}}"#, nil),
            (.responses, #"{"type":"response.output_item.done","item":{"content":[{"type":"refusal"}]}}"#, nil),
            (.responses, #"{"type":"response.failed"}"#, nil),
            (.responses, #"{"type":"response.incomplete"}"#, nil),
            (.chat, #"{"choices":[{"delta":{"refusal":"blocked"}}]}"#, nil),
            (.chat, #"{"choices":[{"delta":{},"finish_reason":"content_filter"}]}"#, nil),
            (.chat, #"{"error":{"code":"invalid_api_key"}}"#, nil),
            (.responses, "<html>denied</html>", nil)
        ]
        for (api, frame, expected) in cases {
            var decoder = TranslationStreamDecoder(api: api)
            do {
                for byte in ("data: " + frame + "\n\n").utf8 { _ = try decoder.append(byte) }
                _ = try decoder.finish()
                XCTFail("An unfinished or refused answer must not become a final translation")
            } catch { XCTAssertEqual(TranslationServiceIssue.classify(error), expected) }
        }
    }

    @MainActor
    func testIndependentServicesCooldownRecoveryAndRepeatedFailures() async {
        let store = TranslationHealthStore()
        let a = MeetingConnection(baseURL: "https://example.invalid/v1", model: "a")
        var b = a
        b.model = "b"
        var c = a
        c.credentialSlot = .profile(UUID())
        XCTAssertEqual(store.route(for: a, at: 5), .model)
        store.switchedToLocal(for: a, at: 10)
        XCTAssertEqual(store.route(for: a, at: 29.99), .local)
        XCTAssertEqual(store.route(for: b, at: 15), .model)
        XCTAssertEqual(store.route(for: c, at: 15), .model)
        XCTAssertEqual(store.route(for: a, at: 30), .probe)
        store.switchedToLocal(for: a, at: 31)
        XCTAssertEqual(store.route(for: a, at: 50), .local)
        XCTAssertEqual(store.route(for: a, at: 51), .probe)
        store.reset(a)
        XCTAssertEqual(store.route(for: a, at: 52), .model)
        for n in 1...9 {
            b.model = "service-\(n)"
            store.switchedToLocal(for: b, at: 60)
        }
        XCTAssertEqual(store.route(for: b, at: 61), .local)
        b.model = "service-1"
        XCTAssertEqual(store.route(for: b, at: 61), .model)
    }

    func testDeadlinesTrackVisibleTextAndRespectHardLimitAndOptOut() {
        let live = TranslationLatencyBudget.streaming(simultaneous: true, dialogue: false, characters: 100)
        XCTAssertEqual(live.deadline(start: 20, lastText: nil, automatic: true), 24.5)
        XCTAssertEqual(live.deadline(start: 20, lastText: 23.5, automatic: true), 28.5)
        XCTAssertEqual(live.deadline(start: 20, lastText: 30, automatic: true), 32)
        XCTAssertEqual(live.deadline(start: 20, lastText: nil, automatic: false), 32)
        let dialogue = TranslationLatencyBudget.streaming(simultaneous: false, dialogue: true, characters: 80)
        XCTAssertEqual(dialogue.first, 6)
        XCTAssertEqual(dialogue.total, 15)
        let longerText = TranslationLatencyBudget.streaming(simultaneous: false, dialogue: false, characters: 600)
        XCTAssertEqual(longerText.first, 12)
        XCTAssertEqual(longerText.total, 120)
    }

    @MainActor
    func testSlowServiceCancelsTheOutstandingRequest() async {
        let progress = TranslationServiceProgress()
        let budget = TranslationLatencyBudget(first: 0, stall: 2, total: 4)
        do {
            _ = try await progress.run(budget: budget, automatic: true, canUseLocal: { true }, fetch: {
                try await Task.sleep(for: .seconds(5))
                return TranslationStreamResult(text: "late", usedEvents: false)
            })
            XCTFail("A slow response should have yielded to an installed pack")
        } catch { XCTAssertEqual(error as? TranslationServiceIssue, .slow) }
        XCTAssertNil(progress.firstResponseSeconds)
    }

    @MainActor
    func testDisabledOrMissingFallbackKeepsUsableModelResponse() async throws {
        for automatic in [false, true] {
            let progress = TranslationServiceProgress()
            let budget = TranslationLatencyBudget(first: 0, stall: 2, total: 4)
            let answer = try await progress.run(budget: budget, automatic: automatic, canUseLocal: {
                XCTAssertTrue(automatic)
                return false
            }, fetch: {
                try await Task.sleep(for: .milliseconds(20))
                return TranslationStreamResult(text: "complete", usedEvents: false)
            })
            XCTAssertEqual(answer.text, "complete")
        }
    }

    @MainActor
    func testVisibleDeltaDuringAssetCheckExtendsDeadlineAndFirstResponseIsStable() async throws {
        let progress = TranslationServiceProgress()
        let budget = TranslationLatencyBudget(first: 0, stall: 2, total: 4)
        let answer = try await progress.run(budget: budget, automatic: true, canUseLocal: {
            progress.receivedText()
            return true
        }, fetch: {
            try await Task.sleep(for: .milliseconds(20))
            progress.receivedText()
            return TranslationStreamResult(text: "complete", usedEvents: true)
        })
        XCTAssertTrue(answer.usedEvents)
        let first = try XCTUnwrap(progress.firstResponseSeconds)
        progress.receivedText()
        XCTAssertEqual(first, progress.firstResponseSeconds)
    }
}
