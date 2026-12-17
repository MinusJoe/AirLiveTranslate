import SwiftUI
import UniformTypeIdentifiers

struct BookingComparisonView: View {
    let record: SavedDialogue
    @ObservedObject var store: DialogueHistoryStore
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var workspace: TranslationWorkspace
    @Environment(\.scenePhase) private var phase
    @State private var document = ""
    @State private var choosing = false
    @State private var excluded = Set<Int>()
    @State private var findings: [BookingEvidence] = []
    @State private var message = ""
    @State private var job: Task<Void, Never>?
    private var rows: [DialogueAIInput.Row] { DialogueAIInput(record).rows }
    private var selected: [DialogueAIInput.Row] { rows.filter { !excluded.contains($0.number) } }
    private var offline: Bool { preferences.travelLocalOnly || workspace.preferLocal }
    private var service: MeetingConnection? { offline ? nil : preferences.dialogueAssistant }
    private var current: Bool { store.available(record) }

    var body: some View {
        List {
            Section {
                Button("导入订单或合同", systemImage: "doc.badge.plus") { choosing = true }
                TextField("粘贴条款或编辑导入的文字", text: $document, axis: .vertical)
                    .lineLimit(3...8).autocorrectionDisabled()
                DisclosureGroup("对话 · 已选 \(selected.count) 句") {
                    Button(excluded.isEmpty ? "全部取消" : "全选") {
                        excluded = excluded.isEmpty ? Set(rows.map(\.number)) : []
                    }
                    ForEach(rows, id: \.number) { row in
                        Button {
                            if !excluded.insert(row.number).inserted { excluded.remove(row.number) }
                        } label: {
                            Label("\(row.number) · \(row.speaker)  \(row.text)",
                                  systemImage: excluded.contains(row.number) ? "circle" : "checkmark.circle.fill")
                                .font(.subheadline)
                        }.buttonStyle(.plain)
                    }
                }
            } footer: { Text("导入在本机完成。发送前请移除姓名、证件号等敏感信息。") }
                .surfaceRow().disabled(job != nil)
            Section {
                if job != nil {
                    HStack { ProgressView(); Spacer(); Button("取消") { reset() } }
                } else if !current {
                    Text("记录已变化，请重新打开。")
                } else if offline {
                    Label("仅限本机", systemImage: "lock")
                } else if let service {
                    Button { compare(service) } label: {
                        Label { Text("发送条款和所选原文核对") } icon: { AssistantGlyph(size: 18) }
                    }.disabled(selected.isEmpty || document.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text(service.model + " · " + service.baseURL).font(.footnote).foregroundStyle(.secondary)
                } else {
                    NavigationLink("配置 AI 助手") { ModelCenterDestination(showServices: true) }
                }
                if !message.isEmpty { Text(message).font(.footnote) }
            }.surfaceRow()
            ForEach(findings.indices, id: \.self) { index in
                let item = findings[index]
                Section {
                    Text(verbatim: item.booking)
                    Text(verbatim: "第 \(item.turn) 句 · " + item.statement).foregroundStyle(AudioTheme.accent)
                } header: { Text(item.topic + " · " + item.status) }.surfaceRow().textSelection(.enabled)
            }
        }.audioList().navigationTitle("核对订单").scrollDismissesKeyboard(.interactively)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf, .image, .plainText, VisualExportFormat.word.type]) { result in
                guard let url = try? result.get() else { return }
                reset()
                job = Task {
                    defer { if !Task.isCancelled { job = nil } }
                    do {
                        let text = try await VisualTranslationReader().travelText(url)
                        try Task.checkCancellation()
                        guard !text.isEmpty else { message = "没有识别到文字。"; return }
                        document = text
                    } catch { if !Task.isCancelled { message = "导入失败，可直接粘贴条款。" } }
                }
            }
            .onChange(of: document) { reset() }.onChange(of: excluded) { reset() }
            .onChange(of: service) { reset() }.onChange(of: current) { reset() }
            .onChange(of: phase) { if phase == .background { reset() } }
            .onDisappear { reset() }
    }

    private func reset() { job?.cancel(); job = nil; findings = []; message = "" }

    private func compare(_ approved: MeetingConnection) {
        guard current, service == approved, phase == .active else { return }
        reset()
        let input = BookingEvidence.Input(document: document, rows: selected)
        job = Task {
            defer { if !Task.isCancelled { job = nil } }
            do {
                try Task.checkCancellation()
                guard current, service == approved, phase == .active, document == input.document,
                      selected == input.rows else { return }
                let payload = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
                let raw = try await ConfiguredAssistant.complete(connection: approved,
                    instructions: BookingEvidence.instructions, input: payload)
                try Task.checkCancellation()
                guard current, service == approved, phase == .active, document == input.document,
                      selected == input.rows else { return }
                findings = input.verify(try ConfiguredAssistant.decode([BookingEvidence].self, from: raw))
                message = findings.isEmpty ? "没有可核对的成对原文，不能据此判断一致。" : "AI 判断仅供参考，请核对下方两处原文。"
            } catch {
                if !Task.isCancelled { message = (error as? PipelineError)?.localizedDescription ?? "核对失败，请精简条款或检查模型。" }
            }
        }
    }
}
