import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Signaling and PCM media fallback used until the project adds a native
/// WebRTC package. The wire format is intentionally close to the WebRTC
/// adapter seam so a relay can be swapped without changing the app layer.
final class VoIPWebSocketTransport: @unchecked Sendable, VoIPRoleTransport {
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private let stream: AsyncStream<VoIPCallEvent>
    private let continuation: AsyncStream<VoIPCallEvent>.Continuation
    private var callID = UUID()
    private var role: VoIPConnectionRole = .caller
    private var sourceLanguage = ""
    private var targetLanguage = ""

    init() {
        let pair = AsyncStream<VoIPCallEvent>.makeStream(bufferingPolicy: .bufferingNewest(32))
        stream = pair.stream
        continuation = pair.continuation
    }

    var events: AsyncStream<VoIPCallEvent> { stream }

    func adoptCallID(_ id: UUID) {
        callID = id
    }

    func connect(_ configuration: VoIPCallConfiguration) async throws {
        try await connect(configuration, role: .caller)
    }

    func connect(_ configuration: VoIPCallConfiguration, role: VoIPConnectionRole) async throws {
        callID = configuration.callID ?? UUID()
        self.role = role
        sourceLanguage = configuration.source.rawValue
        targetLanguage = configuration.target.rawValue
        var request = URLRequest(url: configuration.endpoint)
        request.timeoutInterval = 15
        if let token = configuration.token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let task = URLSession.shared.webSocketTask(with: request)
        lock.withLock { socket = task }
        task.resume()
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in await self?.receiveLoop() }
        let ready = VoIPRemoteMessage(type: "ready", callID: callID,
                                      source: configuration.source.rawValue,
                                      target: configuration.target.rawValue,
                                      peerID: configuration.remotePeerID,
                                      role: role.rawValue,
                                      translate: configuration.enablesRemoteTranslation)
        try await sendMessage(ready)
        if role == .caller, configuration.remotePeerID != nil {
            try await sendMessage(VoIPRemoteMessage(type: "dial", callID: callID,
                                                    source: configuration.source.rawValue,
                                                    target: configuration.target.rawValue,
                                                    peerID: configuration.remotePeerID,
                                                    role: role.rawValue,
                                                    translate: configuration.enablesRemoteTranslation))
        }
    }

    func sendAudio(_ data: Data, sampleRate: Int, channels: Int) async throws {
        let header: [String: Any] = [
            "type": "audio",
            "callID": callID.uuidString,
            "source": sourceLanguage,
            "target": targetLanguage,
            "sampleRate": sampleRate,
            "channels": channels
        ]
        let metadata = try JSONSerialization.data(withJSONObject: header)
        var packet = Data()
        packet.append(contentsOf: UInt32(metadata.count).bigEndianBytes)
        packet.append(metadata)
        packet.append(data)
        guard let socket = lock.withLock({ socket }) else { throw URLError(.notConnectedToInternet) }
        try await socket.send(.data(packet))
    }

    func sendSignal(_ signal: VoIPSignal) async throws {
        try await sendMessage(VoIPRemoteMessage(signal: signal))
    }

    private func sendMessage(_ message: VoIPRemoteMessage) async throws {
        guard let socket = lock.withLock({ socket }) else { throw URLError(.notConnectedToInternet) }
        let data = try JSONEncoder().encode(message)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    func close() async {
        receiveTask?.cancel()
        receiveTask = nil
        let task = lock.withLock { () -> URLSessionWebSocketTask? in
            let current = socket
            socket = nil
            return current
        }
        task?.cancel(with: .goingAway, reason: nil)
        continuation.yield(.ended(nil))
        continuation.finish()
    }

    private func receiveLoop() async {
        guard let socket = lock.withLock({ socket }) else { return }
        do {
            while !Task.isCancelled {
                let message = try await socket.receive()
                switch message {
                case .string(let text): try handleSignal(Data(text.utf8))
                case .data(let data): handleMedia(data)
                @unknown default: break
                }
            }
        } catch {
            if !Task.isCancelled { continuation.yield(.failure(error.localizedDescription)) }
        }
    }

    private func handleSignal(_ data: Data) throws {
        let message = try JSONDecoder().decode(VoIPRemoteMessage.self, from: data)
        switch message.type {
        case "connected": continuation.yield(.connected)
        case "ended", "hangup": continuation.yield(.ended(message.reason))
        case "failure", "error": continuation.yield(.failure(message.reason ?? "远端通话服务失败"))
        case "translation":
            guard let text = message.text,
                  let code = message.language,
                  let language = AppLanguage(rawValue: code) else { return }
            continuation.yield(.translationText(text, language: language, final: message.final ?? false))
        case "offer", "answer", "ice", "ready", "incoming":
            if let signal = message.signal() { continuation.yield(.signal(signal)) }
        default: break
        }
    }

    private func handleMedia(_ data: Data) {
        guard data.count >= 4 else { return }
        let size = (UInt32(data[data.startIndex]) << 24)
            | (UInt32(data[data.startIndex + 1]) << 16)
            | (UInt32(data[data.startIndex + 2]) << 8)
            | UInt32(data[data.startIndex + 3])
        guard data.count >= 4 + Int(size) else { return }
        let metadataData = data.subdata(in: 4..<(4 + Int(size)))
        let metadata = (try? JSONSerialization.jsonObject(with: metadataData)) as? [String: Any] ?? [:]
        let payload = data.suffix(from: 4 + Int(size))
        let sampleRate = metadata["sampleRate"] as? Int ?? 16_000
        let channels = metadata["channels"] as? Int ?? 1
        if metadata["type"] as? String == "translatedAudio" {
            continuation.yield(.translatedAudio(Data(payload), sampleRate: sampleRate, channels: channels))
        } else {
            continuation.yield(.remoteAudio(Data(payload), sampleRate: sampleRate, channels: channels))
        }
    }
}

private extension UInt32 {
    var bigEndianBytes: [UInt8] {
        let value = bigEndian
        return withUnsafeBytes(of: value) { Array($0) }
    }
}
