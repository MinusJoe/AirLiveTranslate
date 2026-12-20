import Foundation

#if canImport(WebRTC)
import WebRTC

/// Production transport. WebSocket carries signaling and remote translation
/// events, while RTCPeerConnection carries the bidirectional call media.
final class VoIPWebRTCTransport: NSObject, @unchecked Sendable, WebRTCMediaTransport, VoIPRoleTransport,
                                 VoIPWebRTCAdapterDelegate {
    private let signaling = VoIPWebSocketTransport()
    private let stream: AsyncStream<VoIPCallEvent>
    private let continuation: AsyncStream<VoIPCallEvent>.Continuation
    private var eventsTask: Task<Void, Never>?
    private var adapter: VoIPWebRTCAdapter?
    private var callID = UUID()
    private var configuration: VoIPCallConfiguration?
    private var role: VoIPConnectionRole = .caller
    private var pendingRemoteCandidates: [VoIPICEPayload] = []

    override init() {
        let pair = AsyncStream<VoIPCallEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        stream = pair.stream
        continuation = pair.continuation
        super.init()
    }

    var events: AsyncStream<VoIPCallEvent> { stream }

    func connect(_ configuration: VoIPCallConfiguration) async throws {
        try await connect(configuration, role: .caller)
    }

    func connect(_ configuration: VoIPCallConfiguration, role: VoIPConnectionRole) async throws {
        self.configuration = configuration
        self.role = role
        callID = configuration.callID ?? UUID()
        pendingRemoteCandidates.removeAll(keepingCapacity: true)
        adapter = try VoIPWebRTCAdapter(iceServers: configuration.iceServers)
        adapter?.delegate = self
        eventsTask?.cancel()
        eventsTask = Task { [weak self] in
            guard let self else { return }
            for await event in signaling.events {
                guard !Task.isCancelled else { return }
                await self.handle(event)
            }
        }
        try await signaling.connect(configuration)
        if role == .caller {
            let offer = try await createOffer(callID: callID)
            try await signaling.sendSignal(offer)
        }
    }

    func sendAudio(_ data: Data, sampleRate: Int, channels: Int) async throws {
        try await signaling.sendAudio(data, sampleRate: sampleRate, channels: channels)
    }

    func sendSignal(_ signal: VoIPSignal) async throws {
        try await signaling.sendSignal(signal)
    }

    func createOffer(callID: UUID) async throws -> VoIPSignal {
        guard let configuration, let adapter else { throw VoIPCallError.peerConnectionUnavailable }
        let description = try await adapter.createOffer()
        return VoIPSignal(kind: .offer, callID: callID, payload: description.sdp,
                          source: configuration.source.rawValue, target: configuration.target.rawValue)
    }

    func acceptRemoteSignal(_ signal: VoIPSignal) async throws {
        guard let adapter else { throw VoIPCallError.peerConnectionUnavailable }
        callID = signal.callID
        signaling.adoptCallID(signal.callID)
        switch signal.kind {
        case .offer:
            guard let payload = signal.payload else { return }
            try await adapter.setRemoteDescription(.init(type: .offer, sdp: payload))
            let answer = try await adapter.createAnswer()
            try await signaling.sendSignal(.init(kind: .answer, callID: signal.callID,
                                                 payload: answer.sdp,
                                                 source: configuration?.source.rawValue,
                                                 target: configuration?.target.rawValue))
            role = .callee
            for candidate in pendingRemoteCandidates {
                try await adapter.addRemoteCandidate(.init(sdp: candidate.candidate,
                                                           sdpMLineIndex: candidate.sdpMLineIndex ?? 0,
                                                           sdpMid: candidate.sdpMid))
            }
            pendingRemoteCandidates.removeAll(keepingCapacity: true)
        case .answer:
            guard let payload = signal.payload else { return }
            try await adapter.setRemoteDescription(.init(type: .answer, sdp: payload))
        case .ice:
            guard let payload = signal.payload,
                  let data = payload.data(using: .utf8),
                  let candidate = try? JSONDecoder().decode(VoIPICEPayload.self, from: data) else { return }
            if role == .listener {
                pendingRemoteCandidates.append(candidate)
                return
            }
            try await adapter.addRemoteCandidate(.init(sdp: candidate.candidate,
                                                       sdpMLineIndex: candidate.sdpMLineIndex ?? 0,
                                                       sdpMid: candidate.sdpMid))
        default: break
        }
    }

    func close() async {
        eventsTask?.cancel()
        eventsTask = nil
        adapter?.peerConnection.close()
        adapter = nil
        await signaling.close()
        continuation.yield(.ended(nil))
        continuation.finish()
    }

    private func handle(_ event: VoIPCallEvent) async {
        switch event {
        case .signal(let signal):
            switch signal.kind {
            case .offer where role == .listener:
                // The manager owns the user-facing answer action. Keep the
                // offer available until CallKit or the in-app answer button
                // explicitly accepts it.
                callID = signal.callID
                signaling.adoptCallID(signal.callID)
                continuation.yield(event)
            case .incoming:
                callID = signal.callID
                signaling.adoptCallID(signal.callID)
                continuation.yield(event)
            case .ice where role == .listener:
                do { try await acceptRemoteSignal(signal) }
                catch { continuation.yield(.failure(error.localizedDescription)) }
            case .ready, .hangup:
                continuation.yield(event)
            default:
                do { try await acceptRemoteSignal(signal) }
                catch { continuation.yield(.failure(error.localizedDescription)) }
            }
        default: continuation.yield(event)
        }
    }

    func webRTCAdapter(_ adapter: VoIPWebRTCAdapter, didGenerate candidate: RTCIceCandidate) {
        guard let data = try? JSONEncoder().encode(VoIPICEPayload(candidate: candidate.sdp,
                                                                   sdpMid: candidate.sdpMid,
                                                                   sdpMLineIndex: candidate.sdpMLineIndex)) else { return }
        let signal = VoIPSignal(kind: .ice, callID: callID, payload: String(decoding: data, as: UTF8.self),
                                source: configuration?.source.rawValue, target: configuration?.target.rawValue)
        Task { try? await signaling.sendSignal(signal) }
    }

    func webRTCAdapter(_ adapter: VoIPWebRTCAdapter, didChange state: RTCIceConnectionState) {
        if state == .connected || state == .completed { continuation.yield(.connected) }
        if state == .failed { continuation.yield(.failure("WebRTC ICE 连接失败。")) }
    }

    func webRTCAdapter(_ adapter: VoIPWebRTCAdapter, didAddRemoteAudio track: RTCAudioTrack) {
        // RTCAudioTrack is rendered by WebRTC's audio device. The signaling
        // service separately emits translated PCM, which VoIPCallManager
        // plays through the same CallKit audio session.
    }
}
#else

/// The app remains usable without a bundled WebRTC binary. This fallback keeps
/// the same signaling and remote translation protocol over WebSocket and makes
/// the missing native WebRTC capability explicit to the caller.
final class VoIPWebRTCTransport: @unchecked Sendable, WebRTCMediaTransport, VoIPRoleTransport {
    private let fallback = VoIPWebSocketTransport()
    var events: AsyncStream<VoIPCallEvent> { fallback.events }
    func connect(_ configuration: VoIPCallConfiguration) async throws { try await fallback.connect(configuration) }
    func connect(_ configuration: VoIPCallConfiguration, role: VoIPConnectionRole) async throws {
        try await fallback.connect(configuration, role: role)
    }
    func sendAudio(_ data: Data, sampleRate: Int, channels: Int) async throws {
        try await fallback.sendAudio(data, sampleRate: sampleRate, channels: channels)
    }
    func sendSignal(_ signal: VoIPSignal) async throws { try await fallback.sendSignal(signal) }
    func close() async { await fallback.close() }
    func createOffer(callID: UUID) async throws -> VoIPSignal { throw VoIPCallError.peerConnectionUnavailable }
    func acceptRemoteSignal(_ signal: VoIPSignal) async throws { }
}
#endif
