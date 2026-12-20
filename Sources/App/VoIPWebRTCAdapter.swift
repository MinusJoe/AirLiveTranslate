import Foundation

#if canImport(WebRTC)
import WebRTC

protocol VoIPWebRTCAdapterDelegate: AnyObject {
    func webRTCAdapter(_ adapter: VoIPWebRTCAdapter, didGenerate candidate: RTCIceCandidate)
    func webRTCAdapter(_ adapter: VoIPWebRTCAdapter, didChange state: RTCIceConnectionState)
    func webRTCAdapter(_ adapter: VoIPWebRTCAdapter, didAddRemoteAudio track: RTCAudioTrack)
}

/// Thin RTCPeerConnection wrapper. Signaling remains outside this class so it
/// can use the WebSocket service in production or the in-memory mock in tests.
final class VoIPWebRTCAdapter: NSObject, RTCPeerConnectionDelegate {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    let peerConnection: RTCPeerConnection
    weak var delegate: VoIPWebRTCAdapterDelegate?
    private(set) var localAudioTrack: RTCAudioTrack?
    private(set) var remoteAudioTrack: RTCAudioTrack?

    init(iceServers: [String]) throws {
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.continualGatheringPolicy = .gatherContinually
        configuration.iceServers = [RTCIceServer(urlStrings: iceServers)]
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil,
                                              optionalConstraints: [
                                                "DtlsSrtpKeyAgreement": kRTCMediaConstraintsValueTrue
                                              ])
        guard let connection = Self.factory.peerConnection(with: configuration,
                                                           constraints: constraints,
                                                           delegate: nil) else {
            throw VoIPCallError.peerConnectionUnavailable
        }
        peerConnection = connection
        super.init()
        peerConnection.delegate = self
        let audioConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let audioSource = Self.factory.audioSource(with: audioConstraints)
        let audioTrack = Self.factory.audioTrack(with: audioSource, trackId: "voip-audio-0")
        localAudioTrack = audioTrack
        peerConnection.add(audioTrack, streamIds: ["voip-stream"])
    }

    func createOffer() async throws -> RTCSessionDescription {
        let constraints = RTCMediaConstraints(mandatoryConstraints: [
            kRTCMediaConstraintsOfferToReceiveAudio: kRTCMediaConstraintsValueTrue
        ], optionalConstraints: nil)
        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<RTCSessionDescription, Error>) in
            peerConnection.offer(for: constraints) { description, error in
                if let error { continuation.resume(throwing: error) }
                else if let description { continuation.resume(returning: description) }
                else { continuation.resume(throwing: VoIPCallError.peerConnectionUnavailable) }
            }
        }
        try await setLocalDescription(offer)
        return offer
    }

    func createAnswer() async throws -> RTCSessionDescription {
        let constraints = RTCMediaConstraints(mandatoryConstraints: [
            kRTCMediaConstraintsOfferToReceiveAudio: kRTCMediaConstraintsValueTrue
        ], optionalConstraints: nil)
        let answer: RTCSessionDescription = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<RTCSessionDescription, Error>) in
            peerConnection.answer(for: constraints) { description, error in
                if let error { continuation.resume(throwing: error) }
                else if let description { continuation.resume(returning: description) }
                else { continuation.resume(throwing: VoIPCallError.peerConnectionUnavailable) }
            }
        }
        try await setLocalDescription(answer)
        return answer
    }

    func setRemoteDescription(_ description: RTCSessionDescription) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.setRemoteDescription(description) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }

    func addRemoteCandidate(_ candidate: RTCIceCandidate) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.add(candidate) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }

    private func setLocalDescription(_ description: RTCSessionDescription) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.setLocalDescription(description) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        guard let track = stream.audioTracks.first else { return }
        remoteAudioTrack = track
        delegate?.webRTCAdapter(self, didAddRemoteAudio: track)
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        delegate?.webRTCAdapter(self, didChange: newState)
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        delegate?.webRTCAdapter(self, didGenerate: candidate)
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
#endif
