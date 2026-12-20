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

    init(endpoint: URL, token: String? = nil, source: AppLanguage, target: AppLanguage) {
        self.endpoint = endpoint
        self.token = token
        self.source = source
        self.target = target
    }
}

struct VoIPSignal: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case offer, answer, ice, hangup, ready }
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

/// A transport-neutral seam for WebRTC. The production adapter can use a
/// native RTCPeerConnection while preserving CallKit and translation state.
protocol WebRTCMediaTransport: VoIPMediaTransport {
    func createOffer(callID: UUID) async throws -> VoIPSignal
    func acceptRemoteSignal(_ signal: VoIPSignal) async throws
}

