import SwiftUI

struct VoIPCallView: View {
    @ObservedObject var manager: VoIPCallManager
    @State private var handle = "demo"
    @State private var endpoint = "wss://voip.example.invalid/ws"
    @State private var token = ""
    @State private var iceServers = "stun:stun.l.google.com:19302"
    @State private var isListening = false
    let source: AppLanguage
    let target: AppLanguage

    var body: some View {
        List {
            Section {
                TextField("对方标识", text: $handle)
                TextField("信令地址", text: $endpoint)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                SecureField("访问令牌（可选）", text: $token)
                TextField("STUN/TURN（逗号或换行分隔）", text: $iceServers, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                LabeledContent("状态", value: manager.state.rawValue)
                if !manager.lastTranslation.isEmpty {
                    Text(manager.lastTranslation).font(.body)
                }
                if !manager.error.isEmpty {
                    Text(manager.error).font(.footnote).foregroundStyle(.red)
                }
            } header: { Text("VoIP 通话") } footer: {
                Text("需要可用的 WebRTC 信令服务。模拟会话只验证本机双向音频和事件流。")
            }
            Section {
                Button("开始模拟双向通话") {
                    Task {
                        guard let url = URL(string: "mock://local") else { return }
                        try? await manager.startMockSession(configuration: .init(endpoint: url,
                                                                                  source: source, target: target))
                    }
                }
                Button("模拟拨打") {
                    Task {
                        guard let url = URL(string: "mock://local") else { return }
                        try? await manager.startMockSession(configuration: .init(endpoint: url,
                                                                                  source: source, target: target))
                    }
                }
                Button("模拟来电") {
                    guard let url = URL(string: "mock://local") else { return }
                    manager.simulateIncomingCall(configuration: .init(endpoint: url,
                                                                      source: target, target: source))
                }
                Button(isListening ? "停止监听来电" : "监听来电") {
                    if isListening {
                        Task { await manager.end(); isListening = false }
                    } else {
                        Task {
                            guard let configuration = makeConfiguration() else { return }
                            try? await manager.listenForIncoming(configuration: configuration)
                            isListening = true
                        }
                    }
                }
                if manager.state == .requesting {
                    Button("接听模拟来电") { Task { try? await manager.acceptMockIncoming() } }
                    Button("接听来电") { Task { await manager.acceptIncoming() } }
                    Button("拒绝模拟来电", role: .destructive) { manager.rejectMockIncoming() }
                    Button("拒绝来电", role: .destructive) { Task { await manager.rejectIncoming() } }
                }
                Button("拨打 VoIP") {
                    Task {
                        guard let configuration = makeConfiguration() else { return }
                        try? await manager.startOutgoing(to: handle, configuration: configuration)
                    }
                }
                Button("结束通话", role: .destructive) { Task { await manager.end() } }
            }
        }
        .navigationTitle("VoIP 通话")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func makeConfiguration() -> VoIPCallConfiguration? {
        guard let url = URL(string: endpoint),
              let scheme = url.scheme?.lowercased(), scheme == "wss" || scheme == "ws" else { return nil }
        let servers = iceServers
            .split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == " " })
            .map(String.init)
            .filter { !$0.isEmpty }
        return .init(endpoint: url, token: token.isEmpty ? nil : token,
                     source: source, target: target, iceServers: servers,
                     remotePeerID: handle.isEmpty ? nil : handle)
    }
}
