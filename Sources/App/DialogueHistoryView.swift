import SwiftUI

struct ConversationRemoval {
    let ids: Set<UUID>
    let all: Bool

    @MainActor
    func prompt(coordinator: DialogueCoordinator, feedback: SaveFeedback,
                completion: @escaping @MainActor () -> Void = {}) -> ActionPrompt {
        let description = all ? "删除全部 \(ids.count) 场历史对话，保留正在进行的对话、翻译和收藏。" : "删除后无法恢复。"
        return ActionPrompt(all ? "清空全部对话？" : "删除这场对话？", message: description,
                            primary: PromptAction(all ? "清空" : "删除", .trash, destructive: true) {
            Task { @MainActor in
                if await coordinator.removeConversations(ids) {
                    feedback.show(all ? "对话记录已清空" : "对话已删除")
                    completion()
                } else { feedback.show("部分对话未删除，请重试。") }
            }
        })
    }
}

struct DialogueSaveStatus: View {
    @ObservedObject var store: DialogueHistoryStore

    var body: some View {
        if !store.warning.isEmpty {
            HStack {
                Text(store.warning).font(.footnote).foregroundStyle(AudioTheme.secondary)
                if store.canRetry { Button("重试") { store.retry() }.buttonStyle(.borderless) }
            }
        }
    }
}

struct DialogueHistoryRows: View {
    @ObservedObject var store: DialogueHistoryStore
    let coordinator: DialogueCoordinator
    let search: String
    let enabled: Bool
    @Binding var deleting: ConversationRemoval?

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = store.conversations.filter { $0.preview(matching: query) != nil }
        Group {
            if !store.warning.isEmpty { DialogueSaveStatus(store: store).surfaceRow() }
            if store.loading && matches.isEmpty {
                ProgressView("读取对话").listRowBackground(Color.clear)
            } else if matches.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "还没有对话记录" : "没有匹配的对话",
                    systemImage: query.isEmpty ? AirLiveSymbol.conversation.rawValue : "magnifyingglass",
                    description: Text(query.isEmpty
                        ? (enabled ? "结束连续对话后会自动保存在这里。" : "已关闭历史，可在右上角开启。")
                        : "试试原文、译文或说话人。")
                ).listRowBackground(Color.clear)
            }
            ForEach(matches) { conversation in
                NavigationLink {
                    DialogueHistoryDetail(id: conversation.id, store: store, coordinator: coordinator)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(airLive: .conversation)
                            Text(conversation.started, format: .dateTime.year().month().day().hour().minute())
                            Spacer()
                            Text("\(conversation.turns.count) 句")
                        }.font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                        Text(verbatim: conversation.preview(matching: query) ?? "").captionLine().lineLimit(2)
                    }.padding(.vertical, 5)
                }.surfaceRow()
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("删除", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) {
                        deleting = ConversationRemoval(ids: [conversation.id], all: false)
                    }.disabled(store.deleting)
                }
            }
        }.onAppear { store.load() }
    }
}

private struct DialogueHistoryDetail: View {
    let id: UUID
    @ObservedObject var store: DialogueHistoryStore
    @ObservedObject var coordinator: DialogueCoordinator
    @EnvironmentObject private var feedback: SaveFeedback
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: ConversationRemoval?
    @State private var undoRecord: SavedDialogue?
    @State private var afterRemoval: SavedDialogue?
    @State private var writing = false

    private func replace(_ record: SavedDialogue, with next: MeetingMinutes, undo: Bool = false) {
        guard !writing, store.available(record) else { return }
        writing = true
        Task {
            defer { writing = false }
            if await coordinator.replaceArchived(record, with: next) {
                undoRecord = undo ? nil : record
                afterRemoval = undo ? nil : SavedDialogue(next)
                feedback.show(undo ? "已恢复" : "已删除一句")
            } else { feedback.show("记录已变化或未能保存，请重新核对。") }
        }
    }

    var body: some View {
        List {
            if let record = store.conversations.first(where: { $0.id == id }) {
                Section {
                    Button("继续对话", systemImage: "mic.fill") {
                        coordinator.resume(record)
                    }.disabled(!coordinator.canConfigureDialogue || !store.available(record) || writing)
                    NavigationLink {
                        BookingComparisonView(record: record, store: store)
                    } label: { Label("核对订单", systemImage: "doc.text.magnifyingglass") }
                        .disabled(!store.available(record) || writing)
                    if let previous = undoRecord, afterRemoval == record {
                        Button("撤销删除", systemImage: "arrow.uturn.backward") {
                            replace(record, with: MeetingMinutes(resuming: previous), undo: true)
                        }.disabled(writing)
                    }
                }.surfaceRow()
                DialogueFactsSection(record: record, store: store)
                Section {
                    ForEach(record.turns) { turn in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 8) {
                                Text(verbatim: turn.speaker).foregroundStyle(AudioTheme.accent)
                                if let direction = turn.direction { Text(direction) }
                                Spacer(minLength: 0)
                                Text(turn.time, format: .dateTime.hour().minute().second()).monospacedDigit()
                            }.font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                            Text(verbatim: turn.original).captionLine().textSelection(.enabled)
                            if !turn.translation.isEmpty && turn.translation != turn.original {
                                Text(verbatim: turn.translation).captionLine()
                                    .foregroundStyle(AudioTheme.accent).textSelection(.enabled)
                            }
                        }.padding(.vertical, 6)
                        .swipeActions(allowsFullSwipe: false) {
                            Button("删除这句", systemImage: "trash", role: .destructive) {
                                if record.turns.count == 1 {
                                    deleting = ConversationRemoval(ids: [record.id], all: false)
                                } else {
                                    var updated = MeetingMinutes(resuming: record)
                                    _ = updated.removeTurn(turn.id)
                                    replace(record, with: updated)
                                }
                            }.disabled(writing || !store.available(record))
                        }
                    }
                } header: {
                    Text(record.started, format: .dateTime.year().month().day().hour().minute())
                } footer: {
                    if record.omitted > 0 { Text("另有 \(record.omitted) 段内容超过记录上限。") }
                }.surfaceRow()
            } else if store.active == id {
                ContentUnavailableView("对话进行中", systemImage: "waveform", description: Text("结束后将更新这场对话。"))
                    .listRowBackground(Color.clear)
            } else {
                ContentUnavailableView("对话已删除", systemImage: AirLiveSymbol.records.rawValue)
                    .listRowBackground(Color.clear)
            }
        }
        .onDisappear { undoRecord = nil; afterRemoval = nil }
        .audioList().navigationTitle("对话记录").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("删除对话", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) {
                    deleting = ConversationRemoval(ids: [id], all: false)
                }.disabled(store.deleting || !store.ids.contains(id))
            }
        }
        .actionPrompt(item: $deleting) { request in
            request.prompt(coordinator: coordinator, feedback: feedback) { dismiss() }
        }
    }
}
