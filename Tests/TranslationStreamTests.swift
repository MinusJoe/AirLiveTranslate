import Foundation
import XCTest
@testable import AirPodsTranslator

final class TranslationStreamTests: XCTestCase {
    private func feed(_ wire: String, to decoder: inout TranslationStreamDecoder) throws -> [String] {
        // Intentionally divide even each Chinese character across network reads.
        try wire.utf8.compactMap { try decoder.append($0) }
    }

    private func decode(_ wire: String, api: MeetingAPI = .responses) throws -> TranslationStreamResult {
        var decoder = TranslationStreamDecoder(api: api)
        _ = try feed(wire, to: &decoder)
        return try decoder.finish()
    }

    func testResponsesYieldBeforeCompletionWithoutReasoningOrDuplicateEvents() throws {
        var decoder = TranslationStreamDecoder(api: .responses)
        let hello = "\u{FEFF}: heartbeat\r\nevent: response.output_text.delta\r\ndata: {\"sequence_number\":1,\r\ndata: \"delta\":\"早\"}\r\n\r\n"
        XCTAssertEqual(try feed(hello, to: &decoder), ["早"])
        XCTAssertFalse(decoder.isComplete)
        let replay = #"data: {"type":"response.output_text.delta","sequence_number":1,"delta":"早"}"#
        let thought = #"data: {"type":"response.reasoning_summary_text.delta","sequence_number":2,"delta":"private"}"#
        let answer = #"data: {"type":"response.output_text.delta","sequence_number":3,"delta":"上好🌤️"}"#
        let snapshot = #"data: {"type":"response.output_text.done","sequence_number":4,"text":"早上好🌤️"}"#
        XCTAssertEqual(try feed([replay, thought, answer, snapshot, ""].joined(separator: "\n\n"), to: &decoder),
                       ["早上好🌤️"])
        XCTAssertFalse(decoder.isComplete)
        let done = #"data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"早上好！"}]}]}}"#
        XCTAssertTrue(try feed(done + "\n\n", to: &decoder).isEmpty)
        XCTAssertTrue(decoder.isComplete)
        let final = try decoder.finish()
        XCTAssertEqual(final.text, "早上好！")
        XCTAssertTrue(final.usedEvents)
    }

    func testResponsesHandleMultiplePartsAndAnExplicitTerminalAtEOF() throws {
        let data = [
            #"data: {"type":"response.output_text.delta","content_index":0,"delta":"五"}"#,
            #"data: {"type":"response.output_text.done","content_index":0,"text":"五点"}"#,
            #"data: {"type":"response.output_text.delta","content_index":1,"delta":"半"}"#,
            #"data: {"type":"response.completed","response":{"status":"completed"}}"#
        ]
        XCTAssertEqual(try decode(data.joined(separator: "\r\r")).text, "五点半")
    }

    func testChatSeparatesEventIDsFromCompletionIDsAndHidesReasoning() throws {
        var decoder = TranslationStreamDecoder(api: .chat)
        let hidden = #"data: {"id":"c1","choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"private"}}]}"#
        let first = "id: abc\n" + #"data: {"id":"c1","choices":[{"index":0,"delta":{"content":"谢"}},{"index":1,"delta":{"content":"ignore"}}]}"#
        let second = "id: def\n" + #"data: {"id":"c1","choices":[{"index":0,"delta":{"content":"谢"}}]}"#
        let stop = #"data: {"id":"c1","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#
        let usage = #"data: {"id":"c1","choices":[],"usage":{"completion_tokens":2}}"#
        let values = try feed([hidden, first, first, second, stop, usage, "data: [DONE]", ""].joined(separator: "\n\n"), to: &decoder)
        XCTAssertEqual(values, ["谢", "谢谢"])
        XCTAssertEqual(try decoder.finish().text, "谢谢")
    }

    func testEmbeddedReasoningTagsCanSpanDeltas() throws {
        var decoder = TranslationStreamDecoder(api: .chat)
        var values: [String] = []
        for token in ["<th", "ink>", "hidden text", "</thi", "nk>", "您", "好"] {
            values += try feed("data: {\"choices\":[{\"delta\":{\"content\":\"\(token)\"}}]}\n\n", to: &decoder)
        }
        XCTAssertEqual(values, ["您", "您好"])
        XCTAssertThrowsError(try TranslationStreamDecoder.visible("<analysis>private", final: true))
        XCTAssertEqual(try TranslationStreamDecoder.visible("<THINK>hidden</THINK> 30 < 50", final: true), "30 < 50")
    }

    func testRefusalErrorTruncationAndNonterminalEOFDoNotPublishFinals() {
        let part = #"data: {"type":"response.output_text.delta","delta":"partial"}"# + "\n\n"
        for end in ["", "data: [DONE]", "data: invalid", "event: error\n",
                    #"data: {"type":"response.incomplete"}"#,
                    #"data: {"type":"response.failed","response":{"status":"failed"}}"#,
                    #"data: {"type":"response.refusal.delta","delta":"no"}"#,
                    #"data: {"type":"response.output_text.done","text":"partial"}"#,
                    #"data: {"type":"response.completed","response":{"status":"incomplete"}}"#,
                    #"data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"message","content":[{"type":"refusal"}]}]}}"#] {
            XCTAssertThrowsError(try decode(part + end), end)
        }
        let chatPart = #"data: {"choices":[{"delta":{"content":"text"}}]}"# + "\n\n"
        for end in ["", "data: [DONE]", #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#,
                    #"data: {"choices":[{"delta":{"refusal":"cannot"}}]}"#,
                    #"data: {"choices":[{"delta":{"tool_calls":[{}]}}]}"#,
                    #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#,
                    #"data: {"choices":[{"delta":{},"finish_reason":"content_filter"}]}"#] {
            XCTAssertThrowsError(try decode(chatPart + end, api: .chat), end)
        }
    }

    func testPlainJSONAnswerInOriginalResponseAndRejectionRestrictions() throws {
        let response = #"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"房间"}]}]}"#
        let chat = #"{"choices":[{"finish_reason":"stop","message":{"content":"房间","reasoning_content":"hidden"}}]}"#
        for (wire, kind) in [(response, MeetingAPI.responses), (chat, .chat)] {
            let reply = try decode(" \n" + wire, api: kind)
            XCTAssertFalse(reply.usedEvents)
            XCTAssertEqual(reply.text, "房间")
        }
        let rejection = Data(#"{"error":{"param":"stream","code":"unsupported_value"}}"#.utf8)
        for code in [400, 422] { XCTAssertEqual(CustomMeetingModel.fallbackMode(code, body: rejection), .buffered) }
        let noStreamParameter = Data(#"{"error":{"param":"stream","code":"unsupported_parameter"}}"#.utf8)
        XCTAssertEqual(CustomMeetingModel.fallbackMode(422, body: noStreamParameter), .omitParameter)
        for code in [200, 301, 401, 403, 404, 408, 429, 500, 503] {
            XCTAssertNil(CustomMeetingModel.fallbackMode(code, body: rejection))
        }
        for message in [#"{"error":{"param":"stream","code":"invalid_request"}}"#,
                        #"{"error":{"param":"reasoning","code":"unsupported_parameter"}}"#,
                        #"{"error":{"param":"stream","code":"unsupported_value"},"usage":{}}"#,
                        #"{"error":{"message":"stream parameter rejected"}}"#] {
            XCTAssertNil(CustomMeetingModel.fallbackMode(400, body: Data(message.utf8)))
        }
    }

    func testFastTokensCoalesceButEverySegmentPublishesItsFirstTextImmediately() {
        var cadence = TranslationStreamCadence()
        XCTAssertTrue(cadence.admit(at: 10))
        for ms in 1...59 { XCTAssertFalse(cadence.admit(at: 10 + Double(ms) / 1000)) }
        XCTAssertTrue(cadence.admit(at: 10.061))
        XCTAssertFalse(cadence.admit(at: .nan))
        var next = TranslationStreamCadence()
        XCTAssertTrue(next.admit(at: 10.062))
    }

    func testBoundsAndInvalidUTF8() throws {
        var decoder = TranslationStreamDecoder(api: .responses)
        _ = try decoder.append(0xff)
        XCTAssertThrowsError(try decoder.append(10))
        XCTAssertThrowsError(try decode("data: " + String(repeating: "a", count: 512_000)))
        XCTAssertThrowsError(try TranslationStreamDecoder.visible(String(repeating: "a", count: 32_769), final: true))
    }

    func testWholeJSONMustBeCompleteAndHaveNoEmbeddedRefusal() throws {
        for wire in [
            #"{"status":"completed","output_text":"draft","incomplete_details":{"reason":"max_output_tokens"}}"#,
            #"{"status":"completed","output_text":"draft","refusal":"blocked"}"#,
            #"{"status":"completed","output":[{"type":"message","status":"incomplete","content":[{"type":"output_text","text":"draft"}]}]}"#,
            #"{"status":"completed","output":[{"type":"message","refusal":"blocked","content":[{"type":"output_text","text":"draft"}]}]}"#,
            #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"draft"},{"type":"output_text"}]}]}"#,
            #"{"status":"completed","output_text":"<analysis>private"}"#
        ] {
            XCTAssertThrowsError(try decode(wire))
        }
        for wire in [
            #"{"choices":[{"finish_reason":null,"message":{"content":"draft"}}]}"#,
            #"{"choices":[{"finish_reason":"stop","message":{"content":"draft","tool_calls":[{}]}}]}"#,
            #"{"choices":[{"finish_reason":"stop","message":{"content":"draft","refusal":"blocked"}}]}"#
        ] {
            XCTAssertThrowsError(try decode(wire, api: .chat))
        }
        let valid = #"{"status":"completed","incomplete_details":null,"output_text":"<thinking>private</thinking>好"}"#
        XCTAssertEqual(try decode(valid).text, "好")
    }
}
