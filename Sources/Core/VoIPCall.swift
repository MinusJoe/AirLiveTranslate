import Foundation

enum VoIPCallState: String, Codable, Sendable {
    case idle, requesting, connecting, connected, ending, ended, failed
}

enum VoIPCallEvent: Sendable {
    case connected
    case ended(String?)
    case remoteAudio(Data, sampleRate: Int, channels: Int)
    case translationText(String, language: AppLanguage, final: Bool)
    case translatedAudio(Data, sampleRate: Int, channels: Int)
    case signal(VoIPSignal)
    case failure(String)
}

struct VoIPCallConfiguration: Sendable, Equatable {
    let endpoint: URL
    let token: String?
    let source: AppLanguage
    let target: AppLanguage
    let iceServers: [String]
    let callID: UUID?
    /// Stable identifier understood by the signaling service. This can be a
    /// username, room id, phone number, or any server-defined peer key.
    let remotePeerID: String?
    let enablesRemoteTranslation: Bool

    init(endpoint: URL, token: String? = nil, source: AppLanguage, target: AppLanguage,
         iceServers: [String] = [], callID: UUID? = nil, remotePeerID: String? = nil,
         enablesRemoteTranslation: Bool = true) {
        self.endpoint = endpoint
        self.token = token
        self.source = source
        self.target = target
        self.iceServers = iceServers
        self.callID = callID
        self.remotePeerID = remotePeerID
        self.enablesRemoteTranslation = enablesRemoteTranslation
    }
}

struct VoIPSignal: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case offer, answer, ice, hangup, ready, incoming }
    let kind: Kind
    let callID: UUID
    let payload: String?
    let source: String?
    let target: String?
}

protocol VoIPMediaTransport: AnyObject, Sendable {
    var events: AsyncStream<VoIPCallEvent> { get }
    func connect(_ configuration: VoIPCallConfiguration) async throws
    func sendAudio(_ data: Data, sampleRate: Int, channels: Int) async throws
    func sendSignal(_ signal: VoIPSignal) async throws
    func close() async
}

enum VoIPConnectionRole: String, Sendable {
    case caller
    case callee
    case listener
}

/// A transport that can distinguish an outgoing connection from a listener
/// waiting for a server-routed incoming call. The default keeps existing mock
/// transports source-compatible.
protocol VoIPRoleTransport: VoIPMediaTransport {
    func connect(_ configuration: VoIPCallConfiguration, role: VoIPConnectionRole) async throws
}

extension VoIPMediaTransport {
    func connect(_ configuration: VoIPCallConfiguration, role: VoIPConnectionRole) async throws {
        try await connect(configuration)
    }
}

/// A transport-neutral seam for WebRTC. The production adapter can use a
/// native RTCPeerConnection while preserving CallKit and translation state.
protocol WebRTCMediaTransport: VoIPMediaTransport {
    func createOffer(callID: UUID) async throws -> VoIPSignal
    func acceptRemoteSignal(_ signal: VoIPSignal) async throws
}

enum VoIPCallError: LocalizedError {
    case busy
    case noIncomingCall
    case peerConnectionUnavailable

    var errorDescription: String? {
        switch self {
        case .busy: "当前已有通话会话。"
        case .noIncomingCall: "当前没有等待接听的模拟来电。"
        case .peerConnectionUnavailable: "WebRTC 连接未能建立。"
        }
    }
}
