import Foundation

/// In-memory transport for validating the CallKit/audio/translation state
/// machine without a network or a real signaling server.
final class VoIPMockSignalingService: @unchecked Sendable {
    private let lock = NSLock()
    private var signals: [VoIPSignal] = []

    func publish(_ signal: VoIPSignal) {
        lock.withLock { signals.append(signal) }
    }

    func history() -> [VoIPSignal] { lock.withLock { signals } }
}

final class VoIPMockMediaTransport: @unchecked Sendable, VoIPMediaTransport {
    private let signaling: VoIPMockSignalingService
    private let stream: AsyncStream<VoIPCallEvent>
    private let continuation: AsyncStream<VoIPCallEvent>.Continuation
    private let lock = NSLock()
    private var closed = false

    init(signaling: VoIPMockSignalingService = VoIPMockSignalingService()) {
        self.signaling = signaling
        let pair = AsyncStream<VoIPCallEvent>.makeStream(bufferingPolicy: .bufferingNewest(32))
        stream = pair.stream
        continuation = pair.continuation
    }

    var events: AsyncStream<VoIPCallEvent> { stream }

    func connect(_ configuration: VoIPCallConfiguration) async throws {
        guard configuration.endpoint.scheme == "mock" else { throw URLError(.unsupportedURL) }
        let callID = UUID()
        let offer = VoIPSignal(kind: .offer, callID: callID, payload: "mock-offer",
                                source: configuration.source.rawValue, target: configuration.target.rawValue)
        let ice = VoIPSignal(kind: .ice, callID: callID, payload: "mock-candidate",
                             source: nil, target: nil)
        let answer = VoIPSignal(kind: .answer, callID: callID, payload: "mock-answer",
                                source: configuration.source.rawValue, target: configuration.target.rawValue)
        for signal in [offer, ice, answer] {
            signaling.publish(signal)
            continuation.yield(.signal(signal))
        }
        continuation.yield(.connected)
    }

    func sendAudio(_ data: Data, sampleRate: Int, channels: Int) async throws {
        guard !lock.withLock({ closed }) else { throw CancellationError() }
        // The mock keeps the audio path alive and emits a deterministic text
        // event. A real transport replaces this with remote translation audio.
        continuation.yield(.translationText("模拟译文 · 音频已送达", language: .english, final: false))
        continuation.yield(.translatedAudio(data, sampleRate: sampleRate, channels: channels))
    }

    func sendSignal(_ signal: VoIPSignal) async throws { signaling.publish(signal) }

    func close() async {
        lock.withLock { closed = true }
        continuation.yield(.ended("本地模拟会话结束"))
        continuation.finish()
    }
}

