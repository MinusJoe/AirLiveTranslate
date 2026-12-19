#if os(iOS)
import Foundation
import XCTest
@testable import AirPodsTranslator

private final class MeetingQAMock: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func body() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 2048)
        while true {
            let count = stream.read(&buffer, maxLength: 2048)
            if count <= 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    override func startLoading() {
        let url = request.url!
        let bytes = body()
        let requestBody = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] ?? [:]
        let messages = requestBody["messages"] as? [[String: String]]
        let input = requestBody["input"] as? String ?? messages?.last?["content"] ?? ""
        let projection = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
        let sources = projection["sources"] as? [[String: Any]] ?? []
        let validQuestion = projection["question"] as? String == "Who leads the project?"
        let validSources = sources.count == 1 && sources.first?["number"] as? Int == 2 &&
            sources.first?["quote"] as? String == "Alice will lead the project."
        let raw = String(decoding: bytes, as: UTF8.self)
        let valid = validQuestion && validSources && !raw.contains("PRIVATE") && !raw.contains("mock-secret") &&
            request.value(forHTTPHeaderField: "Authorization") == "Bearer mock-secret"
        let text = #"{"answers":[{"number":2,"quote":"Alice will lead the project.","answer":"Alice 负责项目"},{"number":1,"quote":"Fabricated","answer":"不应显示"}]}"#
        let responseBody: [String: Any]
        if url.path == "/v1/responses" {
            responseBody = ["status":"completed", "output":[["type":"message","content":[["type":"output_text","text":text]]]]]
        } else {
            responseBody = ["choices":[["finish_reason":"stop","message":["content":text]]]]
        }
        let response = HTTPURLResponse(url: url, statusCode: valid ? 200 : 400, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: responseBody)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class MeetingQAServiceTests: XCTestCase {
    func testOnlyApprovedEvidenceIsSentAndUnverifiedAnswersAreDropped() async throws {
        var minutes = MeetingMinutes()
        minutes.recordDialogue(.init(id: UUID(), original: "PRIVATE OTHER PROJECT", translated: "PRIVATE_TRANSLATION"))
        minutes.recordDialogue(.init(id: UUID(), original: "Alice will lead the project.", translated: "PRIVATE_RESULT",
                                     kind: .heard, party: .guest(1), sourceLanguage: .english))
        let question = "Who leads the project?"
        let choices = try MeetingQASnapshot(minutes: minutes).search(question)
        let selected = try XCTUnwrap(choices.first { $0.id == 2 })
        let request = try MeetingQARequest(question: question, references: [selected])
        for api in MeetingAPI.allCases {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [MeetingQAMock.self]
            let client = CustomMeetingModel(connection: .init(baseURL: "https://qa.invalid/v1", model: "qa", api: api),
                                            key: "mock-secret", session: URLSession(configuration: config))
            defer { client.session.invalidateAndCancel() }
            let result = try await client.meetingAnswers(request)
            XCTAssertEqual(result.count, 1)
            XCTAssertEqual(result.first?.citation.number, 2)
            XCTAssertEqual(result.first?.answer, "Alice 负责项目")
        }
    }
}
#endif
