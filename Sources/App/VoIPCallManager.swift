import AVFAudio
import CallKit
import Combine
import Foundation

/// CallKit lifecycle plus a transport-neutral bidirectional translation seam.
/// WebRTC media can replace VoIPWebSocketTransport without changing the UI.
@MainActor
final class VoIPCallManager: NSObject, ObservableObject, CXProviderDelegate {
    @Published private(set) var state: VoIPCallState = .idle
    @Published private(set) var lastTranslation = ""
    @Published private(set) var error = ""
    private let provider: CXProvider
    private let controller = CXCallController()
    private var callID: UUID?
    private var transport: VoIPMediaTransport?
    private var duplex: VoIPDuplexAudio?
    private var eventTask: Task<Void, Never>?
    private var configuration: VoIPCallConfiguration?

    override init() {
        let configuration = CXProviderConfiguration(localizedName: "VoxTranslate")
        configuration.supportsVideo = false
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: nil)
    }

    func startOutgoing(to handle: String, configuration: VoIPCallConfiguration,
                       transport: VoIPMediaTransport = VoIPWebSocketTransport()) async throws {
        guard state == .idle || state == .ended else { throw VoIPCallError.busy }
        let id = UUID()
        callID = id
        self.configuration = configuration
        self.transport = transport
        state = .requesting
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: handle))
        try await requestTransaction(CXTransaction(action: action))
    }

    /// Local-only validation path. It exercises the audio and translation
    /// event flow without registering a real system call or contacting a peer.
    func startMockSession(configuration: VoIPCallConfiguration,
                          transport: VoIPMediaTransport = VoIPMockMediaTransport()) async throws {
        guard state == .idle || state == .ended else { throw VoIPCallError.busy }
        self.configuration = configuration
        self.transport = transport
        let audio = VoIPDuplexAudio()
        try audio.start(transport: transport)
        duplex = audio
        eventTask?.cancel()
        eventTask = Task { [weak self, weak transport] in
            guard let self, let transport else { return }
            await self.transportEvents(transport)
        }
        try await transport.connect(configuration)
        state = .connected
    }

    func simulateIncomingCall(configuration: VoIPCallConfiguration,
                              transport: VoIPMediaTransport = VoIPMockMediaTransport()) {
        guard state == .idle || state == .ended else { return }
        self.configuration = configuration
        self.transport = transport
        callID = UUID()
        state = .requesting
    }

    func acceptMockIncoming() async throws {
        guard state == .requesting, let configuration, let transport else { throw VoIPCallError.noIncomingCall }
        let audio = VoIPDuplexAudio()
        try audio.start(transport: transport)
        duplex = audio
        state = .connecting
        eventTask?.cancel()
        eventTask = Task { [weak self, weak transport] in
            guard let self, let transport else { return }
            await self.transportEvents(transport)
        }
        try await transport.connect(configuration)
        state = .connected
    }

    func rejectMockIncoming() {
        guard state == .requesting else { return }
        state = .ended
        Task { await transport?.close() }
        transport = nil
        configuration = nil
        callID = nil
    }

    func end() async {
        guard let id = callID else { return }
        state = .ending
        try? await requestTransaction(CXTransaction(action: CXEndCallAction(call: id)))
    }

    func reportIncoming(callID: UUID = UUID(), handle: String) {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: handle)
        update.hasVideo = false
        provider.reportNewIncomingCall(with: callID, update: update) { [weak self] error in
            Task { @MainActor in
                if let error { self?.fail(error.localizedDescription) }
                else { self?.callID = callID; self?.state = .requesting }
            }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        Task { @MainActor [weak self] in
            self?.performStart(action)
        }
    }

    private func performStart(_ action: CXStartCallAction) {
        guard action.callUUID == callID, let configuration, let transport else {
            action.fail(); return
        }
        state = .connecting
        do {
            let audio = VoIPDuplexAudio()
            try audio.start(transport: transport)
            duplex = audio
            eventTask?.cancel()
            eventTask = Task { [weak self, weak transport] in
                guard let self, let transport else { return }
                await self.transportEvents(transport)
            }
            Task { [weak self] in
                do {
                    try await transport.connect(configuration)
                    await MainActor.run { self?.state = .connected }
                    action.fulfill()
                } catch {
                    await MainActor.run { self?.fail(error.localizedDescription) }
                    action.fail()
                }
            }
        } catch {
            fail(error.localizedDescription)
            action.fail()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        Task { @MainActor [weak self] in
            guard let self else { action.fail(); return }
            await self.transport?.close()
            self.eventTask?.cancel(); self.eventTask = nil
            self.duplex?.stop(); self.duplex = nil
            self.state = .ended
            action.fulfill()
        }
    }

    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor [weak self] in
            await self?.transport?.close()
            self?.duplex?.stop(); self?.duplex = nil
            self?.state = .idle
            self?.callID = nil
        }
    }

    private func transportEvents(_ transport: VoIPMediaTransport) async {
        for await event in transport.events {
            guard !Task.isCancelled else { return }
            switch event {
            case .connected: state = .connected
            case .translationText(let text, _, _): lastTranslation = text
            case .failure(let reason): fail(reason)
            case .ended(let reason): error = reason ?? "通话已结束"; state = .ended
            case .translatedAudio(let data, let sampleRate, let channels),
                 .remoteAudio(let data, let sampleRate, let channels):
                duplex?.play(data, sampleRate: sampleRate, channels: channels)
            case .signal:
                break
            }
        }
    }

    private func fail(_ reason: String) {
        error = reason
        state = .failed
        duplex?.stop(); duplex = nil
        Task { await transport?.close() }
    }

    private func requestTransaction(_ transaction: CXTransaction) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            controller.request(transaction) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }
}

enum VoIPCallError: LocalizedError {
    case busy, noIncomingCall, peerConnectionUnavailable
    var errorDescription: String? {
        switch self {
        case .busy: "当前已有通话会话。"
        case .noIncomingCall: "当前没有等待接听的模拟来电。"
        case .peerConnectionUnavailable: "WebRTC 连接未能建立。"
        }
    }
}

