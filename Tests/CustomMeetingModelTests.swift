import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AirPodsTranslator

private final class MeetingMockService: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func bodyData() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 2048)
        var data = Data()
        while true {
            let count = stream.read(&bytes, maxLength: 2048)
            guard count > 0 else { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        return data
    }

    private func stream(_ chunks: [String], url: URL) {
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let frames = chunks.map { "data: " + $0 + "\r\n\r\n" }
        #if canImport(FoundationNetworking)
        // The portable client uses data(for:). A URLProtocol fixture can lose
        // earlier didLoad chunks there. Preserve the exact SSE body and EOF.
        client?.urlProtocol(self, didLoad: Data(frames.joined().utf8))
        #else
        // Exercise URLSession.AsyncBytes across split UTF-8 scalars on Apple OSes.
        for event in frames {
            let frame = Data(event.utf8)
            let cut = frame.firstIndex(where: { $0 >= 0x80 }).map { $0 + 1 } ?? 7
            client?.urlProtocol(self, didLoad: Data(frame.prefix(cut)))
            client?.urlProtocol(self, didLoad: Data(frame.dropFirst(cut)))
        }
        #endif
        client?.urlProtocolDidFinishLoading(self)
    }

    override func startLoading() {
        let url = request.url!
        let path = url.path
        var status = 200
        var json: [String: Any] = [:]
        let result = #"{"findings":[{"category":"decision","finding":"周五开会","sourceNumber":1,"quotation":"Friday"}]}"#
        if request.value(forHTTPHeaderField: "Authorization") != "Bearer fixture-only" { status = 401 }
        else if let host = url.host, ["api.deepseek.com", "api.moonshot.cn", "api.moonshot.ai"].contains(host) {
            let object = (try? JSONSerialization.jsonObject(with: bodyData())) as? [String: Any] ?? [:]
            let thinking = (object["thinking"] as? [String: String])?["type"]
            let effort = object["reasoning_effort"] as? String
            let model = object["model"] as? String
            let expected = host == "api.deepseek.com" ? "/chat/completions" : "/v1/chat/completions"
            let usesChat = path == expected && object["messages"] != nil &&
                object["input"] == nil && object["reasoning"] == nil && object["credentialSlot"] == nil
            if !usesChat { status = 404 }
            else if host == "api.deepseek.com" {
                if model != "deepseek-flash" || thinking != "disabled" || effort != nil { status = 400 }
            } else if model == "kimi-k2.6" {
                if thinking != "disabled" || effort != nil { status = 400 }
            } else if model != "kimi-k3.1-pro" || effort != "low" || thinking != nil { status = 400 }
            json = ["choices":[["finish_reason":"stop","message":["content":"fixture OK","reasoning_content":"hidden"]]]]
        }
        else if path == "/api/v1/models" && request.httpMethod == "GET" {
            json = ["data": [["id":"beta"], ["id":"alpha"], ["id":"beta"]]]
        } else if let body = (try? JSONSerialization.jsonObject(with: bodyData())) as? [String: Any],
                  request.httpMethod == "POST", body["model"] as? String == "mock-model" {
            let content = "[1] Friday"
            let phrase = "The deposit is 150 EUR."
            let translated = "押金是 150 欧元。"
            let messages = body["messages"] as? [[String: String]]
            let streaming = body["stream"] as? Bool == true
            let acceptsEvents = request.value(forHTTPHeaderField: "Accept")?.contains("text/event-stream") == true
            let prompt = (body["instructions"] as? String) ?? messages?.first?["content"] ?? ""
            if path.hasPrefix("/semantic-fallback/"), streaming {
                status = 400
                json = ["error": ["param":"stream", "code":"unsupported_value"]]
            } else if path.hasPrefix("/semantic-fallback/"), !streaming,
                      prompt.contains(CustomMeetingModel.semanticInstructions),
                      (body["input"] as? String ?? messages?.last?["content"]) == "Welcome back" {
                let value = "欢迎回来。\n房间已经准备好了。"
                json = ["status":"completed",
                        "output":[["type":"message", "content":[["type":"output_text", "text":value]]]]]
            } else if path.hasPrefix("/semantic/"), streaming, acceptsEvents,
               prompt.contains(CustomMeetingModel.semanticInstructions),
               (body["input"] as? String ?? messages?.last?["content"]) == "Welcome back" {
                if path.hasSuffix("/responses") {
                    stream([#"{"type":"response.output_text.delta","delta":"欢迎回来。\n房间已经准备好了。"}"#,
                            #"{"type":"response.completed","response":{"status":"completed"}}"#], url: url)
                } else {
                    stream([#"{"choices":[{"delta":{"content":"欢迎回来。\n房间已经准备好了。"},"finish_reason":"stop"}]}"#,
                            "[DONE]"], url: url)
                }
                return
            } else if path.hasPrefix("/prices/") {
                let input = body["input"] as? String ?? messages?.last?["content"] ?? ""
                let lines = try? JSONDecoder().decode([PriceAnalysisRequest.Line].self, from: Data(input.utf8))
                let allowed = [PriceAnalysisRequest.Line(number: 2, text: "Coffee €3.20")]
                if lines != allowed || !prompt.contains("untrusted") || streaming || body["image"] != nil {
                    status = 400
                }
                let value = #"{"items":[{"number":2,"meaning":"咖啡"},{"number":1,"meaning":"忽略的文字"}]}"#
                if path == "/prices/responses" {
                    if body["store"] as? Bool != false { status = 400 }
                    json = ["status":"completed","output":[["type":"message","content":[["type":"output_text","text":value]]]]]
                } else if path == "/prices/chat/completions" {
                    json = ["choices":[["finish_reason":"stop","message":["content":value]]]]
                } else { status = 404 }
            } else if path.hasPrefix("/probe/"), body["stream"] as? Bool == false, !acceptsEvents,
               (body["input"] as? String ?? messages?.last?["content"]) == "Could I check out at noon?",
               prompt.contains("from en into zh-Hans"), !prompt.contains("PRIVATE"),
               body["credentialSlot"] == nil {
                let value = "我可以在中午退房吗？"
                if path == "/probe/responses" {
                    json = ["status":"completed","output":[["type":"message","content":[["type":"output_text","text":value]]]]]
                } else if path == "/probe/chat/completions" {
                    json = ["choices":[["finish_reason":"stop","message":["content":value]]]]
                } else { status = 404 }
            } else if path.hasPrefix("/whole/"), !streaming, !acceptsEvents, body["stream"] as? Bool == false {
                let input = body["input"] as? String ?? messages?.last?["content"] ?? ""
                let value = "<think>private</think>译文"
                if path == "/whole/responses" {
                    var parts: [[String: Any]] = [["type":"output_text", "text":value]]
                    if input == "refuse" { parts.append(["type":"refusal", "refusal":"blocked"]) }
                    json = ["status":input == "cut" ? "incomplete" : "completed",
                            "output":[["type":"message", "content":parts]]]
                    if input == "missing" { json.removeValue(forKey: "status") }
                } else if path == "/whole/chat/completions" {
                    var message = ["content":value]
                    if input == "refuse" { message["refusal"] = "blocked" }
                    var choice: [String: Any] = ["message":message, "finish_reason":input == "cut" ? "length" : "stop"]
                    if input == "missing" { choice.removeValue(forKey: "finish_reason") }
                    json = ["choices":[choice]]
                } else { status = 404 }
            } else if path == "/forbidden/responses" {
                status = 403
            } else if path == "/comparison/responses", streaming, body["input"] as? String == phrase,
                      prompt.contains("terminology"), prompt.contains("150 EUR"), prompt.contains("Keep the wording formal.") {
                stream([#"{"type":"response.output_text.delta","delta":"在线译文"}"#,
                        #"{"type":"response.completed","response":{"status":"completed"}}"#], url: url)
                return
            } else if ["/style/responses", "/style/chat/completions"].contains(path),
               prompt.contains("Keep the wording formal."), prompt.contains("from en into zh-Hans"),
               prompt.contains("150 EUR"), prompt.contains("terminology"), prompt.contains("Check-in"),
               !prompt.contains("fixture-only"), body["credentialSlot"] == nil,
               (body["input"] as? String ?? messages?.last?["content"]) == phrase,
               streaming == acceptsEvents {
                if path.hasSuffix("/responses") {
                    if streaming {
                        stream([#"{"type":"response.output_text.delta","delta":"押金"}"#,
                                #"{"type":"response.completed","response":{"status":"completed"}}"#], url: url)
                        return
                    }
                    json = ["status":"completed","output":[["type":"message","content":[["type":"output_text","text":translated]]]]]
                } else {
                    if streaming {
                        stream([#"{"choices":[{"delta":{"content":"押金"},"finish_reason":"stop"}]}"#, "[DONE]"], url: url)
                        return
                    }
                    json = ["choices":[["finish_reason":"stop","message":["content":translated]]]]
                }
            } else if path == "/sse/responses", streaming, acceptsEvents, body["input"] as? String == phrase,
               body["store"] as? Bool == false, (body["reasoning"] as? [String:String])?["effort"] == "high" {
                stream([
                    #"{"type":"response.output_text.delta","delta":"押金"}"#,
                    #"{"type":"response.output_text.delta","delta":"是 150 欧元。"}"#,
                    #"{"type":"response.completed","response":{"status":"completed"}}"#
                ], url: url)
                return
            } else if path == "/sse/chat/completions", streaming, acceptsEvents,
                      messages?.last?["content"] == phrase, body["reasoning_effort"] as? String == "high" {
                stream([
                    #"{"choices":[{"index":0,"delta":{"reasoning_content":"private"}}]}"#,
                    #"{"choices":[{"index":0,"delta":{"content":"押金"}}]}"#,
                    #"{"choices":[{"index":0,"delta":{"content":"是 150 欧元。"},"finish_reason":"stop"}]}"#,
                    "[DONE]"
                ], url: url)
                return
            } else if path == "/rejected/responses", streaming {
                status = 400
                json = ["error": ["param":"stream","code":"unsupported_value"]]
            } else if path == "/truncated/responses", streaming {
                stream([#"{"type":"response.output_text.delta","delta":"押金"}"#], url: url)
                return
            } else if path == "/limited/responses", streaming {
                status = 429
                json = ["error": ["param":"stream","code":"unsupported_value"]]
            } else if ["/rejected/responses", "/truncated/responses", "/limited/responses"].contains(path),
                      !streaming, !acceptsEvents {
                // A blind retry would make the truncation and rate-limit tests succeed.
                json = ["status":"completed","output":[["type":"message","content":[["type":"output_text","text":translated]]]]]
            } else if path == "/api/v1/responses", body["input"] as? String == phrase,
               (body["instructions"] as? String)?.contains("from en into zh-Hans") == true,
               Set(body.keys) == ["model", "stream", "instructions", "input", "store", "reasoning"] {
                json = ["status":"completed","output":[["type":"message","content":[["type":"output_text","text":translated]]]]]
            } else if path == "/api/v1/chat/completions", messages?.last?["content"] == phrase,
                      messages?.first?["content"]?.contains("from en into zh-Hans") == true,
                      Set(body.keys) == ["model", "stream", "messages", "reasoning_effort"] {
                json = ["choices":[["finish_reason":"stop","message":["content":translated]]]]
            } else if path == "/api/v1/responses", body["input"] as? String == content,
               body["store"] as? Bool == false, (body["reasoning"] as? [String:String])?["effort"] == "high" {
                json = ["status":"completed","output":[["type":"reasoning"], ["type":"message","content":[["type":"output_text","text":result]]]]]
            } else if path == "/api/v1/chat/completions", (body["messages"] as? [[String:String]])?.last?["content"] == content,
                      body["reasoning_effort"] as? String == "high" || body["reasoning_effort"] == nil {
                json = ["choices":[["finish_reason":"stop","message":["content":result,"reasoning_content":"do not use"]]]]
            } else if path == "/incomplete/responses" { json = ["status":"incomplete","output":[]] }
            else { status = 422 }
        } else { status = 404 }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: json)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class CustomMeetingModelTests: XCTestCase {
    @MainActor
    func testBufferedCompatibilityRetryKeepsSemanticBreakInstructions() async throws {
        let api = client(.responses, base: "https://example.invalid/semantic-fallback")
        defer { api.session.invalidateAndCancel() }
        let reply = try await api.translateStreaming("Welcome back", from: .english, to: .chinese,
                                                     semanticBreaks: true)
        XCTAssertEqual(reply.text, "欢迎回来。\n房间已经准备好了。")
        XCTAssertFalse(reply.usedEvents)
    }

    func testSemanticInstructionsOnBothStreamingTransports() async throws {
        for kind in MeetingAPI.allCases {
            let api = client(kind, base: "https://example.invalid/semantic")
            defer { api.session.invalidateAndCancel() }
            let reply = try await api.translateStreaming("Welcome back", from: .english, to: .chinese, semanticBreaks: true)
            XCTAssertTrue(reply.usedEvents)
            XCTAssertEqual(reply.text, "欢迎回来。\n房间已经准备好了。")
        }
    }

    @MainActor private final class Transcript {
        var snapshots: [String] = []
    }

    @MainActor
    func testStreamingMockUsesBothEndpointsAndPublishesVisibleTextOnly() async throws {
        for kind in MeetingAPI.allCases {
            let api = client(kind, base: "https://example.invalid/sse")
            defer { api.session.invalidateAndCancel() }
            let transcript = Transcript()
            let answer = try await api.translateStreaming("The deposit is 150 EUR.", from: .english, to: .chinese, onPartial: {
                transcript.snapshots.append($0)
            })
            XCTAssertEqual(transcript.snapshots.first, "押金")
            XCTAssertTrue(transcript.snapshots.allSatisfy { answer.text.hasPrefix($0) })
            XCTAssertLessThanOrEqual(transcript.snapshots.count, 2)
            XCTAssertEqual(answer.text, "押金是 150 欧元。")
            XCTAssertTrue(answer.usedEvents)
        }
    }

    func testOnlyExplicitStreamRejectionCanReplayTheRequest() async throws {
        for base in ["rejected", "api/v1"] {
            let api = client(base: "https://example.invalid/" + base)
            defer { api.session.invalidateAndCancel() }
            let answer = try await api.translateStreaming("The deposit is 150 EUR.", from: .english, to: .chinese)
            XCTAssertEqual(answer.text, "押金是 150 欧元。")
            XCTAssertFalse(answer.usedEvents)
        }
        for base in ["truncated", "limited"] {
            let api = client(base: "https://example.invalid/" + base)
            defer { api.session.invalidateAndCancel() }
            do {
                _ = try await api.translateStreaming("The deposit is 150 EUR.", from: .english, to: .chinese)
                XCTFail("Never replay a failed or interrupted generation")
            } catch { XCTAssertFalse(error.localizedDescription.contains("fixture-only")) }
        }
    }

    func testWholeTranslationHidesReasoningAndRejectsPartiallyUsableAnswers() async throws {
        for kind in MeetingAPI.allCases {
            let model = client(kind, base: "https://example.invalid/whole")
            defer { model.session.invalidateAndCancel() }
            let value = try await model.translate("answer", from: .english, to: .chinese)
            XCTAssertEqual(value, "译文")
            for bad in ["refuse", "cut", "missing"] {
                do {
                    _ = try await model.translate(bad, from: .english, to: .chinese)
                    XCTFail("Never return a refused or unfinished answer")
                } catch {
                    XCTAssertFalse(error.localizedDescription.contains("private"))
                    XCTAssertNil(TranslationServiceIssue.classify(error))
                }
            }
        }
    }

    func testCompatibilityRetrySharesTheCallersBudget() async throws {
        let api = client(base: "https://example.invalid/rejected")
        defer { api.session.invalidateAndCancel() }
        do {
            _ = try await api.translateStreaming("The deposit is 150 EUR.", from: .english, to: .chinese, totalBudget: 0)
            XCTFail("Retry exceeded the caller's budget")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        let reply = try await api.translateStreaming("The deposit is 150 EUR.", from: .english, to: .chinese, totalBudget: 30)
        XCTAssertFalse(reply.usedEvents)
        XCTAssertEqual(reply.text, "押金是 150 欧元。")
    }

    func testEscalateCredentialFailureButAllowFallbackForStreamCutAndRateLimit() async {
        let cases: [(CustomMeetingModel, TranslationServiceIssue?)] = [
            (client(key: "invalid"), nil),
            (client(base: "https://example.invalid/truncated"), .interrupted),
            (client(base: "https://example.invalid/limited"), .unavailable(429))
        ]
        for (client, expected) in cases {
            defer { client.session.invalidateAndCancel() }
            do {
                _ = try await client.translateStreaming("The deposit is 150 EUR.", from: .english, to: .chinese)
                XCTFail("Expected failure")
            } catch {
                XCTAssertEqual(TranslationServiceIssue.classify(error), expected)
                if expected == nil { XCTAssertTrue(error.localizedDescription.contains("401")) }
                XCTAssertFalse(error.localizedDescription.contains("fixture-only"))
            }
        }
    }

    func testStyleTermsAndQuotedContextReachBothAPIsForWholeAndStreamingTranslation() async throws {
        let term = VocabularyTerm(from: .english, to: .chinese, term: "150 EUR", equivalent: "150 欧元")
        let hints = TranslationHints(scene: .hotel, recent: ["Check-in"], terms: [term])
        let instructions = "Keep the wording formal."
        let sentence = "The deposit is 150 EUR."
        for kind in MeetingAPI.allCases {
            let api = client(kind, base: "https://example.invalid/style")
            defer { api.session.invalidateAndCancel() }
            let whole = try await api.translate(sentence, from: .english, to: .chinese, hints: hints, instructions: instructions)
            XCTAssertEqual(whole, "押金是 150 欧元。")
            let streamed = try await api.translateStreaming(sentence, from: .english, to: .chinese,
                                                            hints: hints, instructions: instructions)
            XCTAssertEqual(streamed.text, "押金")
            XCTAssertTrue(streamed.usedEvents)
        }
    }

    #if os(iOS)
    @MainActor
    func testLateLocalFinalCanStillRescueAnInterruptedProbeDuringCooldown() async throws {
        let suite = "late-hybrid-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = client(base: "https://example.invalid/truncated")
        let store = TranslationHealthStore()
        store.switchedToLocal(for: api.connection, at: ProcessInfo.processInfo.systemUptime)
        let pool = TextTranslationPool(client: api, defaults: defaults, use: .live, simultaneous: true,
                                       automaticFallback: true, healthStore: store)
        defer { pool.cancel() }
        let phrase = SpeechSegment(text: "The deposit is 150 EUR.", start: 0, end: 2)
        let schedule = ListeningSchedule(segment: phrase, now: phrase.committedAtUptime,
                                         pending: 2, queuedAudio: 0, simultaneous: true, strategy: .catchUp)
        let log = Transcript()
        let output = try await pool.translate(phrase.text, from: .english, to: .chinese, localFallback: {
            log.snapshots.append("check")
            return log.snapshots.count == 1 ? nil : "押金是150欧元。"
        }, localReady: { !log.snapshots.isEmpty }, listening: schedule, onPartial: { _ in })
        XCTAssertEqual(output, "押金是150欧元。")
        XCTAssertEqual(log.snapshots.count, 2)
        XCTAssertTrue(pool.usedLocalFallback)
    }

    @MainActor
    func testHybridCooldownRequiresAReadyResultAndLocalFailureMayProbeEarly() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "hybrid-" + UUID().uuidString))
        let phrase = "The deposit is 150 EUR."
        for mode in ["ready", "pending", "failed", "cancelled"] {
            let api = client(base: "https://example.invalid/sse")
            let store = TranslationHealthStore()
            store.switchedToLocal(for: api.connection, at: ProcessInfo.processInfo.systemUptime)
            let pool = TextTranslationPool(client: api, defaults: defaults, use: .live, simultaneous: true,
                                           automaticFallback: true, healthStore: store)
            defer { pool.cancel() }
            let log = Transcript()
            do {
                let answer = try await pool.translate(phrase, from: .english, to: .chinese, localFallback: {
                    log.snapshots.append("local")
                    if mode == "cancelled" { throw CancellationError() }
                    if mode == "failed" { throw PipelineError.message("Apple unavailable") }
                    return "本机结果"
                }, localReady: { mode != "pending" }, onPartial: { _ in })
                XCTAssertNotEqual(mode, "cancelled")
                XCTAssertEqual(answer, mode == "ready" ? "本机结果" : "押金是 150 欧元。")
                XCTAssertEqual(pool.usedLocalFallback, mode == "ready")
                XCTAssertEqual(pool.firstResponseSeconds == nil, mode == "ready")
                XCTAssertEqual(store.route(for: api.connection, at: ProcessInfo.processInfo.systemUptime),
                               mode == "ready" ? .local : .model)
            } catch is CancellationError { XCTAssertEqual(mode, "cancelled") }
            XCTAssertEqual(log.snapshots.count, mode == "pending" ? 0 : 1)
        }
    }

    @MainActor
    func testHybridNeverFallsBackAfterAuthenticationFailure() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "auth-" + UUID().uuidString))
        for status in [401, 403] {
            let api = status == 401 ? client(key: "invalid") : client(base: "https://example.invalid/forbidden")
            let pool = TextTranslationPool(client: api, defaults: defaults, use: .live, simultaneous: true,
                                           automaticFallback: true)
            defer { pool.cancel() }
            do {
                _ = try await pool.translate("The deposit is 150 EUR.", from: .english, to: .chinese,
                                             localFallback: { XCTFail("Must expose the model error"); return "local" },
                                             localReady: { true }, onPartial: { _ in })
                XCTFail("Missing authorization failure")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(String(status)))
                XCTAssertFalse(pool.usedLocalFallback)
            }
        }
    }

    @MainActor
    func testInterruptedHybridUsesOnlyCompleteAppleAnswerAndHonorsCooldownOptOut() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "cut-" + UUID().uuidString))
        for automatic in [false, true] {
            let api = client(base: "https://example.invalid/truncated")
            let store = TranslationHealthStore()
            let pool = TextTranslationPool(client: api, defaults: defaults, use: .live, simultaneous: true,
                                           automaticFallback: automatic, healthStore: store)
            defer { pool.cancel() }
            let log = Transcript()
            let answer = try await pool.translate("The deposit is 150 EUR.", from: .english, to: .chinese,
                                                  localFallback: { "完整的本机译文" }, localReady: { true },
                                                  onPartial: { log.snapshots.append($0) })
            XCTAssertEqual(log.snapshots, ["押金"])
            XCTAssertEqual(answer, "完整的本机译文")
            XCTAssertTrue(pool.usedLocalFallback)
            XCTAssertEqual(store.route(for: api.connection, at: ProcessInfo.processInfo.systemUptime),
                           automatic ? .local : .model)
        }
    }

    @MainActor
    func testComparingSkipsLocalShortcutsAndKeepsTermHintsForTheModel() async throws {
        let suite = "comparison-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let phrase = "The deposit is 150 EUR."
        let term = VocabularyTerm(from: .english, to: .chinese, term: phrase, equivalent: "术语直出")
        TranslationPreferences(scene: .hotel, terms: [term]).save(defaults)
        let apple = TextTranslationPool(client: nil, defaults: defaults, use: .live, comparing: true)
        let regular = TextTranslationPool(client: nil, defaults: defaults, use: .live)
        let api = client(base: "https://example.invalid/comparison")
        let store = TranslationHealthStore()
        store.switchedToLocal(for: api.connection, at: ProcessInfo.processInfo.systemUptime)
        let model = TextTranslationPool(client: api, defaults: defaults, use: .live,
                                        instructions: "Keep the wording formal.", automaticFallback: true,
                                        healthStore: store, comparing: true)
        defer { apple.cancel(); regular.cancel(); model.cancel() }
        let checkout = "Could I have a late checkout?"
        let scene = TranslationHints(scene: .hotel, recent: [], terms: [])
        let glossary = TranslationHints(scene: .hotel, recent: [], terms: [term])
        XCTAssertEqual(regular.localShortcut(for: phrase, pair: .standard, hints: glossary)?.text, "术语直出")
        XCTAssertNotNil(regular.localShortcut(for: checkout, pair: .standard, hints: scene))
        for pool in [apple, model] {
            XCTAssertNil(pool.localShortcut(for: phrase, pair: .standard, hints: glossary))
            XCTAssertNil(pool.localShortcut(for: checkout, pair: .standard, hints: scene))
        }
        let answer = try await model.translate(phrase, from: .english, to: .chinese, cachedLocal: "草稿",
                                               localFallback: { "本机结果" }, localReady: { true }, onPartial: { _ in })
        XCTAssertEqual(answer, "在线译文")
        XCTAssertFalse(model.usedLocalFallback)
    }
    #endif

    @MainActor
    func testCancellingOnFirstDeltaSuppressesTheFinalAndRemainingUpdates() async throws {
        let api = client(base: "https://example.invalid/sse")
        defer { api.session.invalidateAndCancel() }
        let transcript = Transcript()
        let call = Task {
            try await api.translateStreaming("The deposit is 150 EUR.", from: .english, to: .chinese, onPartial: { text in
                transcript.snapshots.append(text)
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }
        do { _ = try await call.value; XCTFail("Cancelled result escaped") }
        catch { XCTAssertTrue(call.isCancelled) }
        XCTAssertEqual(transcript.snapshots, ["押金"])
    }

    func testTranslationTimeoutOnlyChangesForSimultaneousMode() {
        let simultaneous = CustomMeetingModel.makeSession(for: .live, simultaneous: true)
        let ordinary = CustomMeetingModel.makeSession(for: .live)
        defer { simultaneous.invalidateAndCancel(); ordinary.invalidateAndCancel() }
        XCTAssertEqual(simultaneous.configuration.timeoutIntervalForResource, 12)
        XCTAssertEqual(simultaneous.configuration.timeoutIntervalForRequest, 12)
        XCTAssertEqual(ordinary.configuration.timeoutIntervalForRequest, 120)
    }

    func testSlowDialogueIsBoundedIndependentlyOfMeetingSummaries() {
        let dialogue = CustomMeetingModel.makeSession(for: .dialogue)
        let summary = CustomMeetingModel.makeSession()
        defer { dialogue.invalidateAndCancel(); summary.invalidateAndCancel() }
        XCTAssertEqual(dialogue.configuration.timeoutIntervalForResource, 15)
        XCTAssertEqual(summary.configuration.timeoutIntervalForRequest, 120)
    }

    private func client(_ api: MeetingAPI = .responses, effort: ReasoningEffort = .high,
                        base: String = "https://example.invalid/api/v1/", key: String = "fixture-only") -> CustomMeetingModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MeetingMockService.self]
        let connection = MeetingConnection(baseURL: base, model: "mock-model", api: api, effort: effort)
        return CustomMeetingModel(connection: connection, key: key, session: URLSession(configuration: config))
    }
    private let chunk = MeetingMinutes.Chunk(text: "[1] Friday", sources: [1])

    func testPriceExplanationsSendSelectedOCRLinesOnlyToBothMockAPIs() async throws {
        let scan = PriceScan(lines: ["PRIVATE", "Coffee €3.20", "Tel +44 12345678"], receipt: false)
        let request = PriceAnalysisRequest(scan: scan).excluding([1])
        for api in MeetingAPI.allCases {
            let service = client(api, base: "https://example.invalid/prices")
            defer { service.session.invalidateAndCancel() }
            let report = try await service.analyzePrices(request)
            XCTAssertEqual(report.map(\.id), [2])
            XCTAssertEqual(report.first?.meaning, "咖啡")
        }
    }

    func testKeyOnlyProvidersAgainstMockEndpoints() async throws {
        for preset in [ModelServicePreset.deepSeek, .kimi, .international] {
            var connection = preset.configuration
            XCTAssertEqual(ModelServicePreset.matching(connection), preset)
            XCTAssertEqual(connection.api, .chat)
            XCTAssertTrue(preset.suggestedModels.contains(connection.model))
            XCTAssertTrue(connection.supportedEfforts.contains(connection.effort))
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [MeetingMockService.self]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            let service = CustomMeetingModel(connection: connection, key: "fixture-only", session: session)
            let first = try await service.completion(instructions: "test", input: "sample")
            XCTAssertEqual(first, "fixture OK")
            if preset != .deepSeek {
                connection.model = "kimi-k2.6"
                connection.effort = .none
                let direct = CustomMeetingModel(connection: connection, key: "fixture-only", session: session)
                let second = try await direct.completion(instructions: "test", input: "sample")
                XCTAssertEqual(second, "fixture OK")
            }
        }
    }

    func testProviderPresetsDoNotMatchProxyOrWrongRegion() throws {
        XCTAssertEqual(try ModelServicePreset.kimi.configuration.endpoint().host, "api.moonshot.cn")
        XCTAssertEqual(try ModelServicePreset.international.configuration.endpoint().host, "api.moonshot.ai")
        var other = ModelServicePreset.deepSeek.configuration
        other.baseURL = "https://api.deepseek.com.example.invalid/v1"
        XCTAssertEqual(ModelServicePreset.matching(other), .custom)
        other = ModelServicePreset.kimi.configuration
        other.api = .responses
        XCTAssertEqual(ModelServicePreset.matching(other), .custom)
        XCTAssertNil(ModelServicePreset.deepSeek.configuration.credentialSlot)
    }

    func testModelDiscoveryAndBothReasoningFormatsAgainstMockService() async throws {
        let api = client()
        let models = try await api.listModels()
        XCTAssertEqual(models, ["alpha","beta"])
        for candidate in [api, client(.chat), client(.chat, effort: .automatic)] {
            let facts = try await candidate.findings(for: chunk)
            XCTAssertEqual(facts.first?.source, 1)
            XCTAssertEqual(facts.first?.kind, .decision)
            XCTAssertEqual(facts.first?.quote, "Friday")
        }
    }

    func testInvalidCredentialAndIncompleteResponseDoNotProduceSummaries() async {
        for api in [client(key: "invalid"), client(base: "https://example.invalid/incomplete")] {
            do { _ = try await api.findings(for: chunk); XCTFail("Expected explicit failure") }
            catch { XCTAssertFalse(error.localizedDescription.contains("fixture-only")) }
        }
    }

    func testProviderProbeUsesOnlyFixedSentenceAndReportsFailures() async throws {
        for kind in MeetingAPI.allCases {
            let api = client(kind, base: "https://example.invalid/probe")
            defer { api.session.invalidateAndCancel() }
            let reply = try await api.testTranslation()
            XCTAssertEqual(reply, "我可以在中午退房吗？")
        }
        let invalid = client(base: "https://example.invalid/probe", key: "invalid")
        defer { invalid.session.invalidateAndCancel() }
        do {
            _ = try await invalid.testTranslation()
            XCTFail("Invalid credentials must never report a successful trial")
        } catch { XCTAssertTrue(error.localizedDescription.contains("401")) }
    }

    func testModelIDValidation() {
        XCTAssertTrue(MeetingConnection.validModelID("org/model-v1"))
        XCTAssertFalse(MeetingConnection.validModelID(" "))
        XCTAssertFalse(MeetingConnection.validModelID("bad\nid"))
        XCTAssertFalse(MeetingConnection.validModelID(String(repeating: "a", count: 257)))
    }

    func testTranslationUsesOnlyTextInBothProtocols() async throws {
        for api in [client(.responses), client(.chat)] {
            let result = try await api.translate("The deposit is 150 EUR.", from: .english, to: .chinese)
            XCTAssertEqual(result, "押金是 150 欧元。")
        }
    }

    func testSameLanguageBypassesTheServiceAndFailedTranslationIsNotSpoken() async throws {
        let unauthorized = client(key: "invalid")
        let same = try await unauthorized.translate("0017", from: .english, to: .english)
        XCTAssertEqual(same, "0017")
        do {
            _ = try await unauthorized.translate("0017", from: .english, to: .japanese)
            XCTFail("An API error must not be returned as a translation")
        } catch { XCTAssertTrue(error.localizedDescription.contains("401")) }
    }

    func testBaseAddressAndCredentialScope() throws {
        let normalized = try MeetingConnection(baseURL: "https://EXAMPLE.com:443/").endpoint()
        XCTAssertEqual(normalized.absoluteString, "https://example.com/v1")
        for invalid in ["http://example.com", "https://user@host/v1", "https://host/v1?key=secret", "https://host/v1#part"] {
            XCTAssertThrowsError(try MeetingConnection(baseURL: invalid).endpoint())
        }
        XCTAssertNotEqual(try MeetingConnection(baseURL: "https://host/a").endpoint(),
                          try MeetingConnection(baseURL: "https://host/b").endpoint())
    }
}
