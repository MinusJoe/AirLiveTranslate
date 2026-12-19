import CryptoKit
import SwiftUI

/// Bind a transcript to its original provider without persisting a URL or key.
enum AssistantScope {
    static func identifier(_ service: MeetingConnection?) -> String? {
        guard let service, let endpoint = try? service.endpoint() else { return nil }
        let slot = service.credentialSlot ?? .legacy(.summary)
        let fields = [endpoint.absoluteString, service.api.rawValue, service.model, slot.service]
        guard let bytes = try? JSONEncoder().encode(fields) else { return nil }
        return Data(SHA256.hash(data: bytes)).base64EncodedString()
    }
}

actor AssistantArchive {
    typealias Record = AssistantConversation.Record
    private let location: URL
    private let limit = 12_000_000

    init(location: URL = PrivateTravelFiles.directory.deletingLastPathComponent()
        .appendingPathComponent("Assistant", isDirectory: true).appendingPathComponent("history-v1.json")) {
        self.location = location
    }

    func read() throws -> [Record] {
        let items = try PrivateTravelFiles.read([Record].self, at: location, limit: limit) ?? []
        guard items.allSatisfy(\.valid), Set(items.map(\.id)).count == items.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return items
    }

    func save(_ item: Record) throws {
        guard item.valid else { throw CocoaError(.fileWriteUnknown) }
        var records = try read()
        records.removeAll { $0.id == item.id }
        records.insert(item, at: 0)
        try PrivateTravelFiles.write(records, at: location, limit: limit)
    }

    func delete(_ ids: Set<UUID>) throws -> [Record] {
        let remaining = try read().filter { !ids.contains($0.id) }
        try PrivateTravelFiles.write(remaining, at: location, limit: limit)
        return remaining
    }
}

struct AssistantHistoryView: View {
    typealias Record = AssistantConversation.Record
    @ObservedObject var session: AssistantSession
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var workspace: TranslationWorkspace
    @Environment(\.dismiss) private var dismiss
    @State private var records: [Record] = []
    @State private var search = ""
    @State private var deletion: Set<UUID>?
    @State private var reading = true
    @State private var issue = ""
    @State private var inspect: Record?

    private var matches: [Record] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return records }
        return records.filter { record in
            record.turns.contains { $0.question.localizedStandardContains(query) || $0.answer.localizedStandardContains(query) }
        }
    }

    var body: some View {
        List {
            Section {
                Toggle("保存翻译、对话与助手历史", isOn: $workspace.saveHistory)
            } footer: {
                Text(workspace.saveHistory ? "助手问答和引用保存在本机。" : "已暂停保存，已有记录仍保留。")
            }.surfaceRow()
            if reading {
                ProgressView().surfaceRow()
            } else if !issue.isEmpty {
                Section {
                    Text(issue).font(.footnote)
                    Button("重试") { Task { await load() } }
                }.surfaceRow()
            } else if matches.isEmpty {
                Text(records.isEmpty ? "暂无助手对话" : "没有匹配的对话").foregroundStyle(.secondary).surfaceRow()
            } else {
                Section {
                    ForEach(matches) { record in
                        Button { open(record) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: record.turns.first?.question ?? "").lineLimit(2)
                                    .font(.subheadline.weight(.medium))
                                HStack {
                                    Text(verbatim: "\(record.turns.count) 轮 · " + (record.model ?? "本机工具")).lineLimit(1)
                                    Spacer()
                                    Text(record.updated, format: .dateTime.month().day().hour().minute())
                                }.font(.caption).foregroundStyle(AudioTheme.secondary)
                            }.padding(.vertical, 4).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .swipeActions(allowsFullSwipe: false) {
                            Button("删除", systemImage: "trash", role: .destructive) { deletion = [record.id] }
                        }
                    }
                }.surfaceRow()
            }
        }
        .audioList().navigationTitle("助手历史").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜索问题或回答")
        .disabled(session.writing)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("清空全部", systemImage: "trash", role: .destructive) {
                    deletion = Set(records.map(\.id))
                }.disabled(records.isEmpty || reading || session.writing || !issue.isEmpty)
            }
        }
        .task { await load() }
        .actionPrompt(item: $deletion) { ids in
            ActionPrompt(ids.count == 1 ? "删除这条助手对话？" : "清空全部 \(ids.count) 条助手对话？",
                         message: "不会删除听译、面对面或旅行记录。",
                         primary: PromptAction("删除", .trash, destructive: true) {
                session.deleteRecords(ids) { result in
                    switch result {
                    case .success(let next): records = next
                    case .failure: issue = "删除失败，原记录仍保留。"
                    }
                }
            })
        }
        .audioSheet(item: $inspect) { record in
            NavigationStack {
                List {
                    Section {
                        Text(workspace.saveHistory ? "当前服务与原对话不同，历史仅供本机查看。" : "已暂停保存，开启历史后可继续对话。").font(.footnote)
                    }.surfaceRow()
                    ForEach(record.turns) { turn in
                        Section {
                            Text(verbatim: turn.question).foregroundStyle(AudioTheme.accent)
                            if !turn.reference.isEmpty { Text(verbatim: turn.reference).font(.footnote) }
                            Text(verbatim: turn.answer)
                        }.surfaceRow().textSelection(.enabled)
                    }
                }.audioList().navigationTitle(record.model ?? "助手对话").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { AudioCloseButton { inspect = nil } } }
            }
        }
    }

    private func open(_ record: Record) {
        guard !session.writing, !session.busy else { return }
        let service = preferences.assistant
        guard workspace.saveHistory, record.permits(AssistantScope.identifier(service)) else {
            inspect = record
            return
        }
        do {
            try session.resume(record, service: service)
            dismiss()
        } catch { issue = error.localizedDescription }
    }

    private func load() async {
        reading = true
        defer { reading = false }
        do {
            let result = try await session.archive.read()
            try Task.checkCancellation()
            records = result
            issue = ""
        } catch { if !Task.isCancelled { issue = "暂时无法读取历史，请解锁后重试。" } }
    }
}
