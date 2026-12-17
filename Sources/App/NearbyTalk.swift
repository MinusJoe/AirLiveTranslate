import Combine
import Foundation
@preconcurrency import MultipeerConnectivity

@MainActor
final class NearbyTalk: NSObject, ObservableObject {
    struct Line: Identifiable {
        let id = UUID()
        let mine: Bool
        let language: AppLanguage
        let text: String
        var translation = ""
        var issue = ""
    }

    private let service = "duowave-talk"
    private var channel: PairChannel?
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var peer: MCPeerID?
    private var sentGreeting = false
    private var timeout: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var pending = [Line]()
    @Published private(set) var qr: String?
    @Published private(set) var pairing = false
    @Published private(set) var connected = false
    @Published private(set) var lines: [Line] = []
    @Published private(set) var error = ""
    @Published private(set) var partner: AppLanguage?
    private var home: AppLanguage = .chinese

    func start(language: AppLanguage, scan: String? = nil) {
        stop()
        guard let next = PairChannel(joining: scan) else { error = "请扫描 VoxTranslate 双机对话码。"; return }
        home = language
        channel = next
        pairing = true
        let me = MCPeerID(displayName: "VoxTranslate-" + String(UUID().uuidString.prefix(8)))
        let link = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        session = link
        link.delegate = self
        if next.host {
            qr = next.code
            let offer = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: ["room": next.room], serviceType: service)
            advertiser = offer
            offer.delegate = self
            offer.startAdvertisingPeer()
        } else {
            let finder = MCNearbyServiceBrowser(peer: me, serviceType: service)
            browser = finder
            finder.delegate = self
            finder.startBrowsingForPeers()
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            self?.stop("配对超时，请检查两台设备的本地网络权限后重新扫码。")
        }
    }

    func stop(_ reason: String = "") {
        timeout?.cancel(); timeout = nil
        worker?.cancel(); worker = nil
        pending.removeAll()
        advertiser?.stopAdvertisingPeer(); advertiser = nil
        browser?.stopBrowsingForPeers(); browser = nil
        session?.delegate = nil
        session?.disconnect()
        session = nil; channel = nil; peer = nil; partner = nil; qr = nil
        sentGreeting = false; pairing = false; connected = false; lines = []; error = reason
    }

    private func transmit(_ text: String) throws {
        guard let peer, let session, let data = try channel?.seal(text, language: home) else {
            throw PairChannel.Failure.invalid
        }
        try session.send(data, toPeers: [peer], with: .reliable)
    }

    func send(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connected, !text.isEmpty, text.count <= 600, text.utf8.count <= 4000 else { return false }
        do {
            try transmit(text)
            append(Line(mine: true, language: home, text: text))
            return true
        } catch { stop("发送失败，请重新配对。"); return false }
    }

    private func append(_ line: Line) {
        lines.append(line)
        if lines.count > 100 { lines.removeFirst() }
    }

    private func finishHandshake() {
        guard sentGreeting, partner != nil, pairing else { return }
        timeout?.cancel(); timeout = nil
        advertiser?.stopAdvertisingPeer(); advertiser = nil
        browser?.stopBrowsingForPeers(); browser = nil
        qr = nil; pairing = false; connected = true
    }

    private func receive(_ data: Data, from sender: MCPeerID) {
        guard peer == sender, let message = try? channel?.open(data),
              let language = AppLanguage(rawValue: message.language) else {
            stop("无法验证对方，请重新配对。"); return
        }
        if message.sequence == 0 {
            partner = language
            finishHandshake()
            return
        }
        guard connected, language == partner, pending.count < 20 else {
            stop("对话中断，请重新配对。"); return
        }
        let line = Line(mine: false, language: language, text: message.text)
        append(line)
        pending.append(line)
        if worker == nil {
            worker = Task { [weak self] in await self?.translateIncoming() }
        }
    }

    private func translateIncoming() async {
        defer { if !Task.isCancelled { worker = nil } }
        while !pending.isEmpty && !Task.isCancelled {
            let line = pending.removeFirst()
            do {
                let result = try await InstalledTranslation.translate(line.text, from: line.language, to: home)
                try Task.checkCancellation()
                if let index = lines.firstIndex(where: { $0.id == line.id }) { lines[index].translation = result }
            } catch {
                if !Task.isCancelled, let index = lines.firstIndex(where: { $0.id == line.id }) {
                    lines[index].issue = error.localizedDescription
                }
            }
        }
    }
}

extension NearbyTalk: MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate, MCSessionDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            guard self.advertiser === advertiser, peer == nil, let context, channel?.accepts(context) == true,
                  let session else { invitationHandler(false, nil); return }
            peer = peerID
            advertiser.stopAdvertisingPeer()
            invitationHandler(true, session)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                             withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            guard self.browser === browser, peer == nil, let session, let channel,
                  info?["room"] == channel.room else { return }
            peer = peerID
            browser.invitePeer(peerID, to: session, withContext: channel.invitation, timeout: 20)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in if self.browser === browser { stop("未能查找设备，请检查本地网络权限。") } }
    }
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor in if self.advertiser === advertiser { stop("无法被发现，请检查本地网络权限。") } }
    }
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            guard self.session === session, self.peer == peerID else { return }
            if state == .connected && !sentGreeting {
                do {
                    try transmit("")
                    sentGreeting = true
                    finishHandshake()
                } catch { stop("配对失败，请重试。") }
            } else if state == .notConnected { stop("连接已断开，请重新扫码。") }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in if self.session === session { receive(data, from: peerID) } }
    }
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String,
                             fromPeer peerID: MCPeerID) { stream.close() }
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, with progress: Progress) { progress.cancel() }
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
