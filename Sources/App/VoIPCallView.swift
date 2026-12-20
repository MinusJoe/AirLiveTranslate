import SwiftUI

struct VoIPCallView: View {
    @ObservedObject var manager: VoIPCallManager
    @State private var handle = "demo"
    @State private var endpoint = "wss://voip.example.invalid/ws"
    let source: AppLanguage
    let target: AppLanguage

    var body: some View {
        List {
            Section {
                TextField("对方标识", text: $handle)
                TextField("信令地址", text: $endpoint)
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
                if manager.state == .requesting {
                    Button("接听模拟来电") { Task { try? await manager.acceptMockIncoming() } }
                    Button("拒绝模拟来电", role: .destructive) { manager.rejectMockIncoming() }
                }
                Button("拨打 VoIP") {
                    Task {
                        guard let url = URL(string: endpoint) else { return }
                        try? await manager.startOutgoing(to: handle,
                                                         configuration: .init(endpoint: url,
                                                                              source: source, target: target))
                    }
                }
                Button("结束通话", role: .destructive) { Task { await manager.end() } }
            }
        }
        .navigationTitle("VoIP 通话")
        .navigationBarTitleDisplayMode(.inline)
    }
}

