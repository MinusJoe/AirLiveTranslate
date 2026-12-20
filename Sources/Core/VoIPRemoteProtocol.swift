import Foundation

/// JSON envelope exchanged with the signaling and translation relay.
///
/// Signaling messages use `offer`, `answer`, `ice`, `ready`, `incoming` and
/// `hangup`. Translation messages use `translation`, while translated PCM is
/// sent as a binary packet whose JSON header has `type: translatedAudio`.
struct VoIPRemoteMessage: Codable, Sendable, Equatable {
    let type: String
    let callID: UUID?
    let source: String?
    let target: String?
    let sdp: String?
    let candidate: String?
    let sdpMid: String?
    let sdpMLineIndex: Int32?
    let text: String?
    let language: String?
    let final: Bool?
    let sampleRate: Int?
    let channels: Int?
    let reason: String?
    let peerID: String?
    let role: String?
    let translate: Bool?

    init(type: String, callID: UUID? = nil, source: String? = nil, target: String? = nil,
         sdp: String? = nil, candidate: String? = nil, sdpMid: String? = nil,
         sdpMLineIndex: Int32? = nil, text: String? = nil, language: String? = nil,
         final: Bool? = nil, sampleRate: Int? = nil, channels: Int? = nil,
         reason: String? = nil, peerID: String? = nil, role: String? = nil,
         translate: Bool? = nil) {
        self.type = type
        self.callID = callID
        self.source = source
        self.target = target
        self.sdp = sdp
        self.candidate = candidate
        self.sdpMid = sdpMid
        self.sdpMLineIndex = sdpMLineIndex
        self.text = text
        self.language = language
        self.final = final
        self.sampleRate = sampleRate
        self.channels = channels
        self.reason = reason
        self.peerID = peerID
        self.role = role
        self.translate = translate
    }

    init(signal: VoIPSignal) {
        var sdp: String?
        var candidate: String?
        if signal.kind == .offer || signal.kind == .answer { sdp = signal.payload }
        if signal.kind == .ice { candidate = signal.payload }
        self.init(type: signal.kind.rawValue, callID: signal.callID,
                  source: signal.source, target: signal.target,
                  sdp: sdp, candidate: candidate)
    }

    func signal() -> VoIPSignal? {
        guard let callID else { return nil }
        guard let kind = VoIPSignal.Kind(rawValue: type) else { return nil }
        return VoIPSignal(kind: kind, callID: callID,
                          payload: sdp ?? candidate,
                          source: source, target: target)
    }
}

struct VoIPICEPayload: Codable, Sendable, Equatable {
    let candidate: String
    let sdpMid: String?
    let sdpMLineIndex: Int32?
}

enum VoIPTransportFactory {
    static func make() -> VoIPMediaTransport {
        #if canImport(WebRTC)
        return VoIPWebRTCTransport()
        #else
        return VoIPWebSocketTransport()
        #endif
    }
}
