import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AirPodsTranslator

/// Intercept every request, including unexpected destinations. No network,
/// Keychain credentials, audio or transcript files are involved.
private final class CaptionRepairMock: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func body() -> Data {
        if let bytes = request.httpBody { return bytes }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 2048)
        while true {
            let length = stream.read(&buffer, maxLength: 2048)
            guard length > 0 else { return output }
            output.append(contentsOf: buffer.prefix(length))
        }
    }

    override func startLoading() {
        let url = request.url!
        let payload = body()
        let json = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
        let messages = json["messages"] as? [[String: String]]
        let input = json["input"] as? String ?? messages?.last?["content"] ?? ""
        let prompt = json["instructions"] as? String ?? messages?.first?["content"] ?? ""
        let responses = url.path.hasSuffix("/responses")
        let validProtocol = responses
            ? (json["store"] as? Bool == false && (json["reasoning"] as? [String: String])?["effort"] == "low")
            : (url.path.hasSuffix("/chat/completions") && json["reasoning_effort"] as? String == "low")
        let wire = String(decoding: payload, as: UTF8.self)
        let expectedText = input.contains("Ask Smyth today.") || input.contains("Ask Smith today.")
        let valid = validProtocol && url.host == "mock.invalid" && request.httpMethod == "POST"
            && request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture"
            && json["model"] as? String == "repair-model" && json["stream"] as? Bool == false
            && !wire.contains("fixture") && !wire.contains("OLD-PRIVATE")
            && prompt.contains("from en into zh-Hans") && expectedText
            && input.contains("Smith is the manager.") && input.contains("Formal wording.")
        let proposal = #"{"original":"Ask Smith today.","translated":"今天问一下史密斯。"}"#
        let denied = url.path.hasPrefix("/deny/")
        let result: [String: Any]
        if responses {
            result = ["status":denied ? "incomplete" : "completed",
                      "output":[["type":"message","content":[["type":"output_text","text":proposal]]]]]
        } else {
            let message = denied ? ["refusal":"blocked", "content":proposal] : ["content":proposal]
            result = ["choices":[["finish_reason":"stop","message":message]]]
        }
        let response = HTTPURLResponse(url: url, statusCode: valid ? 200 : 422, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: result)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class CaptionRepairServiceTests: XCTestCase {
    private func client(_ api: MeetingAPI, denied: Bool) -> CustomMeetingModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CaptionRepairMock.self]
        let connection = MeetingConnection(baseURL: "https://mock.invalid/" + (denied ? "deny" : "ok"),
                                           model: "repair-model", api: api, effort: .low)
        return CustomMeetingModel(connection: connection, key: "fixture", session: URLSession(configuration: config))
    }

    func testBothWireProtocolsReturnOnlyValidatedCandidates() async throws {
        let request = CaptionRepairRequest(original: "Ask Smyth today.", source: .english, target: .chinese,
                                           previous: "Smith is the manager.", mode: .correct)
        let plan = try CaptionRepairPlan(request, preferences: .init(), instructions: "Formal wording.")
        for api in MeetingAPI.allCases {
            let valid = client(api, denied: false)
            let denied = client(api, denied: true)
            defer { valid.session.invalidateAndCancel(); denied.session.invalidateAndCancel() }
            let proposal = try await valid.proposeCaptionRepair(plan)
            XCTAssertEqual(proposal.original, "Ask Smith today.")
            XCTAssertEqual(proposal.translated, "今天问一下史密斯。")
            XCTAssertEqual(request.original, "Ask Smyth today.")
            do {
                _ = try await denied.proposeCaptionRepair(plan)
                XCTFail("A refusal or incomplete envelope cannot yield a candidate")
            } catch {
                XCTAssertFalse(error.localizedDescription.contains("fixture"))
                XCTAssertNil(error as? TranslationEndpointFailure)
            }
        }
    }

    func testManualRequestDoesNotSendTheDiscardedLongOriginalToEitherEndpoint() async throws {
        let old = "OLD-PRIVATE" + String(repeating: "旧", count: 1600)
        let request = CaptionRepairRequest(original: old, source: .english, target: .chinese,
                                           previous: "Smith is the manager.", mode: .manual, edited: "Ask Smith today.")
        let plan = try CaptionRepairPlan(request, preferences: .init(), instructions: "Formal wording.")
        for api in MeetingAPI.allCases {
            let model = client(api, denied: false)
            defer { model.session.invalidateAndCancel() }
            let result = try await model.proposeCaptionRepair(plan)
            XCTAssertEqual(result.original, "Ask Smith today.")
            XCTAssertEqual(result.translated, "今天问一下史密斯。")
        }
    }
}
