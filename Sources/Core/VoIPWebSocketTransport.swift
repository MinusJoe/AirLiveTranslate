import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Signaling and PCM media fallback used until the project adds a native
/// WebRTC package. The wire format is intentionally close to the WebRTC
/// adapter seam so a relay can be swapped without changing the app layer.
final class VoIPWebSocketTransport: @unchecked Sendable, VoIPMediaTransport {
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private let stream: AsyncStream<VoIPCallEvent>
    private let continuation: AsyncStream<VoIPCallEvent>.Continuation

    init() {
        let pair = AsyncStream<VoIPCallEvent>.makeStream(bufferingPolicy: .bufferingNewest(32))
        stream = pair.stream
        continuation = pair.continuation
    }

    var events: AsyncStream<VoIPCallEvent> { stream }

    func connect(_ configuration: VoIPCallConfiguration) async throws {
        var request = URLRequest(url: configuration.endpoint)
        request.timeoutInterval = 15
        if let token = configuration.token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let task = URLSession.shared.webSocketTask(with: request)
        lock.withLock { socket = task }
        task.resume()
        let ready = VoIPSignal(kind: .ready, callID: UUID(), payload: nil,
                               source: configuration.source.rawValue, target: configuration.target.rawValue)
        try await sendSignal(ready)
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in await self?.receiveLoop() }
    }

    func sendAudio(_ data: Data, sampleRate: Int, channels: Int) async throws {
        let header: [String: Any] = ["type": "audio", "sampleRate": sampleRate, "channels": channels]
        let metadata = try JSONSerialization.data(withJSONObject: header)
        var packet = Data()
        packet.append(contentsOf: UInt32(metadata.count).bigEndianBytes)
        packet.append(metadata)
        packet.append(data)
        guard let socket = lock.withLock({ socket }) else { throw URLError(.notConnectedToInternet) }
        try await socket.send(.data(packet))
    }

    func sendSignal(_ signal: VoIPSignal) async throws {
        guard let socket = lock.withLock({ socket }) else { throw URLError(.notConnectedToInternet) }
        let data = try JSONEncoder().encode(signal)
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
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        switch object["type"] as? String {
        case "connected": continuation.yield(.connected)
        case "ended": continuation.yield(.ended(object["reason"] as? String))
        case "translation":
            guard let text = object["text"] as? String,
                  let code = object["language"] as? String,
                  let language = AppLanguage(rawValue: code) else { return }
            continuation.yield(.translationText(text, language: language, final: object["final"] as? Bool ?? false))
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

