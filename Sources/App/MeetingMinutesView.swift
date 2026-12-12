import SwiftUI
import UniformTypeIdentifiers

struct MeetingSummaryResult {
    let meetingID: UUID
    let lineCount: Int
    let attributionRevision: Int
    let text: String
    let provider: String
}

private struct MinutesTextFile: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String
    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        text = String(decoding: data, as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct MeetingMinutesView: View {
    let minutes: MeetingMinutes
    let listening: Bool
    @Binding var savedSummary: MeetingSummaryResult?
    var linksToModelCenter = true
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var workspace: TranslationWorkspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var unavailable = MeetingSummary.unavailableReason
    @State private var request: UUID?
    @State private var progress = ""
    @State private var notice = ""
    @AppStorage(TranscriptLayout.preferenceKey) private var readingLayout: TranscriptLayout = .article
    @State private var exporting = false
    @State private var document = MinutesTextFile("")
    @State private var askSend = false
    @State private var selectedRemote: MeetingConnection?
    @State private var resolvedReport: ListeningReport?

    private var summary: String? {
        guard savedSummary?.meetingID == minutes.id, savedSummary?.lineCount == minutes.lines.count,
              savedSummary?.attributionRevision == minutes.attributionRevision else { return nil }
        return savedSummary?.text
    }

    var body: some View {
        NavigationStack {
            List {
                if let date = minutes.lines.first?.time {
                    Text(date, format: .dateTime.year().month().day())
                        .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                        .listRowSeparator(.hidden).listRowBackground(Color.clear)
                }
                if let report = resolvedReport, report.session == minutes.id, report.hasContent {
                    Section {
                        NavigationLink { ListeningSnapshotView(report: report) } label: {
                            LabeledContent("关注与改口", value: report.countLabel)
                        }
                    } footer: {
                        Text("仅供本次查看。默认导出、收藏和 AI 总结不包含你的问题清单。")
                    }.surfaceRow()
                } else if resolvedReport == nil, minutes.listeningSnapshot?.needsScan == true {
                    ProgressView("正在核对本次关注与改口").font(.footnote).surfaceRow()
                }
                if minutes.lines.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("等待会议发言").font(.title3)
                        Text("开始听译后，这里会按时间收录定稿发言。").font(.subheadline).foregroundStyle(AudioTheme.secondary)
                    }.padding(.vertical, 16).listRowSeparator(.hidden).surfaceRow()
                } else {
                    Section {
                        NavigationLink { MeetingQAView(minutes: minutes, listening: listening) } label: {
                            Label("会议问答", systemImage: "text.bubble")
                        }.disabled(request != nil)
                        if linksToModelCenter {
                            NavigationLink("模型中心 · " + (preferences.remote(for: .summary)?.model ?? "Apple 智能")) { ModelCenterDestination(showServices: true) }
                                .disabled(request != nil)
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("总结模型").font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                                Text(verbatim: preferences.remote(for: .summary)?.model ?? "Apple 智能")
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if let summary {
                            if let label = savedSummary?.provider { Text("生成来源 · " + label).font(.caption) }
                            Text(summary).font(.body).lineSpacing(5).textSelection(.enabled)
                            NavigationLink {
                                MeetingFollowUpView(minutes: minutes, summary: summary)
                            } label: { Label("跟进邮件与日历", systemImage: "calendar.badge.plus") }
                        }
                        if preferences.provider == .apple, let unavailable {
                            Text(unavailable).foregroundStyle(.secondary)
                            Button("重新检查本机模型") { self.unavailable = MeetingSummary.unavailableReason }
                        } else if listening {
                            Text("暂停或结束听译后可生成总结。").foregroundStyle(.secondary)
                        } else if request != nil {
                            AdaptiveRow {
                                HStack { ProgressView(); Text(progress) }
                                Button("取消") { request = nil }.buttonStyle(.borderless)
                            }
                        } else {
                            Button(summary == nil ? "生成 AI 总结" : "重新生成") {
                                notice = ""
                                selectedRemote = preferences.provider == .custom ? preferences.connection : nil
                                if selectedRemote != nil { askSend = true } else { request = UUID() }
                            }
                        }
                        if summary != nil { Text("方括号中的编号对应下方原文。请核对决定、负责人和日期。").font(.caption) }
                    } header: { AudioSectionTitle("AI 总结") }
                    .surfaceRow()
                    Section {
                        Button {
                            let transcript = minutes.export(summary: nil)
                            let title = summary ?? "会议纪要 · \(minutes.lines.count) 条发言"
                            if workspace.record(transcript, translated: title, kind: .meeting, favorite: true) {
                                notice = transcript.count > 40_000 ? "已收藏前 4 万字，请另行导出完整记录。" : "已保存到「记录 → 收藏」。"
                            } else { notice = workspace.notice }
                        } label: { Label("收藏本次纪要", systemImage: "star") }
                        Button {
                            document = MinutesTextFile(minutes.export(summary: summary))
                            exporting = true
                        } label: { Label("导出到文件", systemImage: AirLiveSymbol.exportFile.rawValue) }
                        if !notice.isEmpty { Text(notice).font(.footnote) }
                    } footer: {
                        Text("当前所见为打开时的记录。导出后可在「文件」中保留。")
                    }.surfaceRow()
                    Section {
                        if minutes.omitted > 0 { Text("达到记录上限，另有 \(minutes.omitted) 段未收录。").foregroundStyle(AudioTheme.accent) }
                        if readingLayout == .article {
                            ForEach(ReadingParagraph.group(minutes.lines, line: ReadingLine.init(record:))) { paragraph in
                                TranscriptParagraphView(paragraph: paragraph) { line in
                                    if let index = minutes.index(of: line.id) { record(line, index: index) }
                                }
                                .listRowSeparator(.hidden).listRowBackground(Color.clear)
                            }
                        } else {
                            ForEach(minutes.lines.indices, id: \.self) { index in
                                record(minutes.lines[index], index: index).captionCard()
                                    .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
                            }
                        }
                    } header: {
                        AdaptiveRow {
                            AudioSectionTitle("定稿记录 · \(minutes.lines.count) 段")
                            TranscriptLayoutTags(layout: $readingLayout)
                        }
                    }
                    .surfaceRow()
                }
            }
            .audioList()
            .navigationTitle("会议纪要")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .task(id: minutes.id) {
            resolvedReport = nil
            guard let snapshot = minutes.listeningSnapshot else { return }
            let task = Task.detached(priority: .utility) { try await snapshot.resolve() }
            let report = await withTaskCancellationHandler { try? await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { resolvedReport = report }
        }
        .confirmationDialog("发送定稿原文并生成总结？", isPresented: $askSend, titleVisibility: .visible) {
            Button("发送并生成") {
                guard let approved = selectedRemote, !preferences.travelLocalOnly,
                      preferences.remote(for: .summary) == approved else {
                    notice = "总结服务或离线模式已变化，请重新确认。"
                    return
                }
                request = UUID()
            }
            Button("取消", role: .cancel) { selectedRemote = nil }
        } message: {
            if let config = selectedRemote {
                Text("将把这 \(minutes.lines.count) 段文字分批发到 \(config.baseURL)，由 \(config.model) 处理。服务可能计费，并按其政策处理数据。")
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .plainText,
                      defaultFilename: "会议纪要-" + (minutes.lines.first?.time ?? Date()).formatted(.iso8601.year().month().day())) { result in
            switch result {
            case .success: notice = "会议纪要已导出。"
            case .failure(let error): notice = "导出未完成。\(error.localizedDescription)"
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { unavailable = MeetingSummary.unavailableReason } }
        .onChange(of: preferences.remote(for: .summary)) { _, _ in
            if request != nil || askSend {
                request = nil
                askSend = false
                selectedRemote = nil
                notice = "服务已变化，已取消本次总结。"
            }
        }
        .task(id: request) {
            guard let token = request else { return }
            let remote = selectedRemote
            do {
                let text = try await MeetingSummary.generate(minutes, remote: remote) { index, total in
                    guard request == token, preferences.remote(for: .summary) == remote else { throw CancellationError() }
                    progress = "正在整理 \(index) / \(total)"
                }
                try Task.checkCancellation()
                guard request == token, preferences.remote(for: .summary) == remote else { throw CancellationError() }
                savedSummary = MeetingSummaryResult(meetingID: minutes.id, lineCount: minutes.lines.count, attributionRevision: minutes.attributionRevision,
                                                   text: text, provider: remote?.model ?? "Apple 智能")
            } catch {
                guard !Task.isCancelled, request == token else { return }
                unavailable = MeetingSummary.unavailableReason
                notice = "总结未完成，记录仍可导出。\(error.localizedDescription)"
            }
            if request == token { request = nil }
        }
    }

    private func record(_ line: MeetingLine, index: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("[\(index + 1)]").font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
            VStack(alignment: .leading, spacing: 6) {
                AdaptiveRow {
                    if let participant = line.participant { Text(participant) }
                    Text(line.time, format: .dateTime.hour().minute().second())
                }.font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                Text(line.translated.isEmpty ? line.original : line.translated)
                    .captionLine()
                if !line.translated.isEmpty {
                    Divider().accessibilityHidden(true)
                    Text(line.original).captionLine().foregroundStyle(AudioTheme.secondary)
                }
            }
        }.textSelection(.enabled)
    }
}
