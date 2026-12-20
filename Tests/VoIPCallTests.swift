import Foundation
import XCTest
@testable import AirPodsTranslator

final class VoIPCallTests: XCTestCase {
    func testCallConfigurationAndSignalRoundTrip() throws {
        let endpoint = try XCTUnwrap(URL(string: "wss://voip.example.invalid/ws"))
        let configuration = VoIPCallConfiguration(endpoint: endpoint, token: "token",
                                                   source: .chinese, target: .english)
        XCTAssertEqual(configuration.source, .chinese)
        XCTAssertEqual(configuration.target, .english)
        let signal = VoIPSignal(kind: .offer, callID: UUID(), payload: "sdp",
                                source: AppLanguage.chinese.rawValue, target: AppLanguage.english.rawValue)
        let restored = try JSONDecoder().decode(VoIPSignal.self,
                                                from: JSONEncoder().encode(signal))
        XCTAssertEqual(restored, signal)
    }

    func testTranslationEventsCarryTextAndAudioSeparately() {
        let text = VoIPCallEvent.translationText("Hello", language: .english, final: false)
        let audio = VoIPCallEvent.translatedAudio(Data([1, 2]), sampleRate: 24_000, channels: 1)
        if case .translationText(let value, let language, let final) = text {
            XCTAssertEqual(value, "Hello")
            XCTAssertEqual(language, .english)
            XCTAssertFalse(final)
        } else { XCTFail("Expected text event") }
        if case .translatedAudio(let data, let rate, let channels) = audio {
            XCTAssertEqual(data, Data([1, 2]))
            XCTAssertEqual(rate, 24_000)
            XCTAssertEqual(channels, 1)
        } else { XCTFail("Expected audio event") }
    }
}

