import XCTest
@testable import AirPodsTranslator

final class VoIPMockTransportTests: XCTestCase {
    func testMockSignalingAndBidirectionalAudioEvents() async throws {
        let signaling = VoIPMockSignalingService()
        let transport = VoIPMockMediaTransport(signaling: signaling)
        let configuration = VoIPCallConfiguration(endpoint: try XCTUnwrap(URL(string: "mock://call")),
                                                   source: .chinese, target: .english)
        let events = transport.events
        try await transport.connect(configuration)
        try await transport.sendAudio(Data([1, 2, 3]), sampleRate: 16_000, channels: 1)
        var received: [VoIPCallEvent] = []
        for await event in events {
            received.append(event)
            if received.count == 6 { break }
        }
        XCTAssertTrue(received.contains { if case .connected = $0 { return true }; return false })
        XCTAssertEqual(received.compactMap { event -> VoIPSignal.Kind? in
            if case .signal(let signal) = event { return signal.kind }
            return nil
        }, [.offer, .ice, .answer])
        XCTAssertTrue(received.contains { if case .translationText = $0 { return true }; return false })
        XCTAssertTrue(received.contains { if case .translatedAudio = $0 { return true }; return false })
        XCTAssertEqual(signaling.history().map(\.kind), [.offer, .ice, .answer])
    }
}

