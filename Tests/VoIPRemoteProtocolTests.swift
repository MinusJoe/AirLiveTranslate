import XCTest
@testable import AirPodsTranslator

final class VoIPRemoteProtocolTests: XCTestCase {
    func testSignalEnvelopeRoundTripsOffer() throws {
        let id = UUID()
        let signal = VoIPSignal(kind: .offer, callID: id, payload: "v=0", source: "zh-Hans", target: "en")
        let data = try JSONEncoder().encode(VoIPRemoteMessage(signal: signal))
        let restored = try JSONDecoder().decode(VoIPRemoteMessage.self, from: data).signal()
        XCTAssertEqual(restored, signal)
    }

    func testReadyCarriesPeerAndTranslationPreferences() throws {
        let message = VoIPRemoteMessage(type: "ready", callID: UUID(), source: "zh-Hans",
                                        target: "en", peerID: "customer-42",
                                        role: VoIPConnectionRole.caller.rawValue, translate: true)
        let data = try JSONEncoder().encode(message)
        let restored = try JSONDecoder().decode(VoIPRemoteMessage.self, from: data)
        XCTAssertEqual(restored.peerID, "customer-42")
        XCTAssertEqual(restored.role, "caller")
        XCTAssertEqual(restored.translate, true)
    }
}
