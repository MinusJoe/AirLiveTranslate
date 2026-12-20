import AVFAudio
import CallKit
import Combine
import Foundation

/// CallKit lifecycle plus a transport-neutral bidirectional translation seam.
/// The production factory uses RTCPeerConnection when WebRTC is available and
/// keeps a WebSocket/PCM fallback for local validation.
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
    private var incomingListenerTask: Task<Void, Never>?
    private var pendingIncomingOffer: VoIPSignal?
    private var incomingAccepted = false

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
                       transport: VoIPMediaTransport = VoIPTransportFactory.make()) async throws {
        guard state == .idle || state == .ended else { throw VoIPCallError.busy }
        let id = UUID()
        callID = id
        // Keep CallKit's UUID and the relay's callID identical so hangup and
        // late ICE/translation events cannot cross into another call.
        self.configuration = .init(endpoint: configuration.endpoint,
                                   token: configuration.token,
                                   source: configuration.source,
                                   target: configuration.target,
                                   iceServers: configuration.iceServers,
                                   callID: id,
                                   remotePeerID: configuration.remotePeerID,
                                   enablesRemoteTranslation: configuration.enablesRemoteTranslation)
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

    /// Opens a long-lived signaling connection and waits for a server-routed
    /// `incoming` message. This is separate from CallKit reporting so the same
    /// path works while the app is foregrounded and when CallKit wakes it.
    func listenForIncoming(configuration: VoIPCallConfiguration,
                           transport: VoIPMediaTransport = VoIPTransportFactory.make()) async throws {
        guard state == .idle || state == .ended else { throw VoIPCallError.busy }
        incomingListenerTask?.cancel()
        eventTask?.cancel()
        pendingIncomingOffer = nil
        incomingAccepted = false
        self.configuration = configuration
        self.transport = transport
        try await connect(transport, configuration: configuration, role: .listener)
        incomingListenerTask = Task { [weak self, weak transport] in
            guard let self, let transport else { return }
            await self.listenEvents(transport)
        }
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

    private func acceptIncomingCall(_ action: CXAnswerCallAction? = nil) async {
        guard state == .requesting, let configuration, let transport else {
            action?.fail(); return
        }
        incomingAccepted = true
        state = .connecting
        do {
            if duplex == nil {
                let audio = VoIPDuplexAudio()
                try audio.start(transport: transport)
                duplex = audio
            }
            if let offer = pendingIncomingOffer,
               let webRTC = transport as? WebRTCMediaTransport {
                try await webRTC.acceptRemoteSignal(offer)
                pendingIncomingOffer = nil
            }
            action?.fulfill()
        } catch {
            fail(error.localizedDescription)
            action?.fail()
        }
    }

    func acceptIncoming() async {
        await acceptIncomingCall()
    }

    func rejectIncoming() async {
        guard state == .requesting else { return }
        await finishTransport()
        state = .ended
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
        if let id = callID {
            state = .ending
            try? await requestTransaction(CXTransaction(action: CXEndCallAction(call: id)))
        } else {
            await finishTransport()
        }
    }

    func reportIncoming(callID: UUID = UUID(), handle: String) {
        self.callID = callID
        state = .requesting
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

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor [weak self] in
            await self?.acceptIncomingCall(action)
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
                guard let self else { action.fail(); return }
                do {
                    try await self.connect(transport, configuration: configuration, role: .caller)
                    self.state = .connected
                    action.fulfill()
                } catch {
                    self.fail(error.localizedDescription)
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
            await self.finishTransport()
            self.eventTask?.cancel(); self.eventTask = nil
            self.state = .ended
            action.fulfill()
        }
    }

    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor [weak self] in
            await self?.finishTransport()
            self?.duplex?.stop(); self?.duplex = nil
            self?.incomingListenerTask?.cancel(); self?.incomingListenerTask = nil
            self?.state = .idle
            self?.callID = nil
        }
    }

    private func transportEvents(_ transport: VoIPMediaTransport) async {
        for await event in transport.events {
            guard !Task.isCancelled else { return }
            handleTransportEvent(event)
        }
    }

    private func listenEvents(_ transport: VoIPMediaTransport) async {
        for await event in transport.events {
            guard !Task.isCancelled else { return }
            if case .signal(let signal) = event {
                switch signal.kind {
                case .incoming:
                    pendingIncomingOffer = nil
                    callID = signal.callID
                    reportIncoming(callID: signal.callID, handle: signal.source ?? "VoIP")
                case .offer:
                    pendingIncomingOffer = signal
                    if incomingAccepted, let webRTC = transport as? WebRTCMediaTransport {
                        try? await webRTC.acceptRemoteSignal(signal)
                        pendingIncomingOffer = nil
                    }
                default:
                    if incomingAccepted { handleTransportEvent(event) }
                }
            } else if incomingAccepted {
                handleTransportEvent(event)
            }
        }
    }

    private func handleTransportEvent(_ event: VoIPCallEvent) {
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

    private func connect(_ transport: VoIPMediaTransport,
                         configuration: VoIPCallConfiguration,
                         role: VoIPConnectionRole) async throws {
        if let roleTransport = transport as? VoIPRoleTransport {
            try await roleTransport.connect(configuration, role: role)
        } else {
            try await transport.connect(configuration)
        }
    }

    private func finishTransport() async {
        if let transport, let id = callID {
            try? await transport.sendSignal(.init(kind: .hangup, callID: id,
                                                  payload: nil,
                                                  source: configuration?.source.rawValue,
                                                  target: configuration?.target.rawValue))
        }
        await transport?.close()
        transport = nil
        configuration = nil
        callID = nil
        pendingIncomingOffer = nil
        incomingAccepted = false
        duplex?.stop(); duplex = nil
    }

    private func fail(_ reason: String) {
        error = reason
        state = .failed
        Task { @MainActor [weak self] in await self?.finishTransport() }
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
