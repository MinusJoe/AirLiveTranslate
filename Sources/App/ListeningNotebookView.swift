import SwiftUI

/// Reuses the minutes icon. Until a question has been added or a revision
/// has been detected, no additional controls occupy the live transcript.
struct ListeningNotesMenu<Icon: View>: View {
    @ObservedObject var notebook: ListeningNotebook
    let showQuestions: () -> Void
    let showMinutes: () -> Void
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        Menu {
            Button(action: showQuestions) {
                Label("带着问题听", systemImage: "questionmark.bubble")
            }
            Button(action: showMinutes) {
                Label("会议纪要", systemImage: AirLiveSymbol.minutes.rawValue)
            }
        } label: {
            icon().overlay(alignment: .topTrailing) {
                if notebook.report.hasContent {
                    Circle().fill(AudioTheme.accent).frame(width: 7, height: 7).accessibilityHidden(true)
                }
            }
        }
        .accessibilityLabel("关注问题与会议纪要")
        .accessibilityValue(notebook.report.hasContent ? notebook.report.countLabel : "")
    }
}

struct ListeningProgressButton: View {
    @ObservedObject var notebook: ListeningNotebook
    let open: () -> Void
    var body: some View {
        if notebook.report.hasContent {
            Button(action: open) {
                Label(notebook.report.countLabel, systemImage: "questionmark.bubble")
                    .font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1)
                    .foregroundStyle(AudioTheme.accent).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(AudioTheme.accent.opacity(0.10), in: Capsule()).frame(minHeight: 44)
            }.buttonStyle(.plain).accessibilityLabel("关注问题与改口，" + notebook.report.countLabel)
        }
    }
}

struct ListeningNotebookView: View {
    @ObservedObject var notebook: ListeningNotebook
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var services: MeetingModelPreferences
    @State private var question = ""
    @State private var editID: UUID?
    @State private var message = ""
    @State private var scene: TranslationScene
    @FocusState private var typing: Bool

    init(notebook: ListeningNotebook, scene: TranslationScene) {
        self.notebook = notebook
        _scene = State(initialValue: scene == .automatic ? .hotel : scene)
    }

    private var full: Bool { notebook.report.items.count >= ListeningIndex.maximumQuestions }
    private var canAsk: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && question.count <= ListeningQuestion.maximumCharacters
    }

    var body: some View {
        NavigationStack {
            List {
                if !full || editID != nil { entry }
                if !notebook.report.items.isEmpty {
                    ListeningAnswers(report: notebook.report, notebook: notebook, edit: { item in
                        editID = item.id
                        question = item.question.text
                        message = ""
                        typing = true
                    })
                    if notebook.checking || notebook.matching || !notebook.notice.isEmpty ||
                        (notebook.report.answered < notebook.report.items.count && services.assistant != nil) {
                        Section {
                            if notebook.checking {
                                HStack {
                                    ProgressView("正在在线补查").font(.subheadline)
                                    Spacer()
                                    Button("取消") { notebook.cancelLookup() }.buttonStyle(.borderless)
                                }
                            } else if notebook.matching {
                                ProgressView("核对定稿发言").font(.footnote)
                            } else if notebook.report.answered < notebook.report.items.count &&
                                        services.assistant != nil {
                                if let service = services.assistant {
                                    Button { notebook.findMore(using: service, preferences: services) } label: {
                                        Label { Text("在线补查 · " + service.model) } icon: { AssistantGlyph(size: 18) }
                                    }
                                    Text("发送未解问题及最近最多 24 句到 " + service.baseURL)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if !notebook.notice.isEmpty { Text(notebook.notice).font(.footnote).foregroundStyle(.secondary) }
                        }.surfaceRow()
                    }
                }
                ListeningChanges(report: notebook.report, notebook: notebook)
                if notebook.hasDismissedItems {
                    Button("恢复本次忽略的线索") { notebook.restoreDismissed() }.surfaceRow()
                }
            }
            .audioList().scrollDismissesKeyboard(.interactively)
            .navigationTitle("带着问题听").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: AirLiveSymbol.confirm.rawValue) { dismiss() } }
            }
        }
        .onChange(of: services.assistant) { _, _ in notebook.cancelLookup() }
        .onDisappear { notebook.cancelLookup() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { notebook.cancelLookup() } }
        .onChange(of: notebook.report.session) { _, _ in clearInput() }
        .onChange(of: notebook.report.items.map(\.id)) { _, ids in
            if let editID, !ids.contains(editID) { clearInput() }
        }
    }

    private var entry: some View {
        Section {
            HStack(spacing: 8) {
                TextField("例如，最晚几点退房？", text: $question, axis: .vertical)
                    .focused($typing).lineLimit(1...4).accessibilityLabel("要关注的问题")
                    .onChange(of: question) { _, _ in message = "" }
                Button { save(question) } label: {
                    Image(systemName: editID == nil ? "plus.circle.fill" : "checkmark.circle.fill")
                        .font(.title2).frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                }.buttonStyle(.borderless).disabled(!canAsk)
                    .accessibilityLabel(editID == nil ? "添加问题" : "保存修改")
            }
            if question.count > ListeningQuestion.maximumCharacters {
                Text("最多 \(ListeningQuestion.maximumCharacters) 字").font(.caption)
            }
            if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(AudioTheme.accent) }
            if editID != nil {
                Button("取消修改") { clearInput() }
            } else {
                Picker("场景", selection: $scene) {
                    ForEach(TranslationScene.allCases, id: \.self) { scene in
                        Label(scene.title, systemImage: scene.symbol).tag(scene)
                    }
                }
                ForEach(scene.listeningPrompts, id: \.self) { text in
                    let selected = notebook.report.items.contains { $0.question.text == text }
                    Button { save(text) } label: {
                        HStack {
                            Text(text).foregroundStyle(AudioTheme.text)
                            Spacer()
                            Image(systemName: selected ? "checkmark" : "plus")
                        }.frame(minHeight: 40)
                    }.disabled(selected)
                }
            }
        } header: {
            Text(editID == nil ? "本次关注 · \(notebook.report.items.count)/\(ListeningIndex.maximumQuestions)" : "修改问题")
        } footer: {
            Text("本机从已定稿的发言中找原句。可以先加问题再开始，结束清空后不保留。")
        }.surfaceRow()
    }

    private func save(_ text: String) {
        do { try notebook.save(text, replacing: editID); clearInput() }
        catch { message = error.localizedDescription }
    }

    private func clearInput() {
        question = ""
        editID = nil
        message = ""
        typing = false
    }
}

/// Read-only report for the minutes snapshot. No private question is submitted
/// to the summary provider or silently folded into a user's exported text.
struct ListeningSnapshotView: View {
    let report: ListeningReport
    var body: some View {
        List {
            ListeningAnswers(report: report, notebook: nil, edit: nil)
            ListeningChanges(report: report, notebook: nil)
        }.audioList().navigationTitle("关注与改口").navigationBarTitleDisplayMode(.inline)
    }
}

private struct ListeningAnswers: View {
    let report: ListeningReport
    let notebook: ListeningNotebook?
    let edit: ((ListeningReport.Item) -> Void)?

    @ViewBuilder var body: some View {
        if !report.items.isEmpty {
            Section {
                ForEach(report.items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(item.question.text).font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 2)
                            if let notebook, let edit {
                                Menu {
                                    Button("修改问题", systemImage: "pencil") { edit(item) }
                                    if item.line != nil {
                                        Button("忽略这条线索", systemImage: "eye.slash") { notebook.dismiss(item) }
                                    }
                                    Button("移除问题", systemImage: "trash", role: .destructive) { notebook.remove(item.id) }
                                } label: {
                                    Image(airLive: .sentenceDetails).frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                                }.buttonStyle(.borderless).accessibilityLabel("管理问题")
                            }
                        }
                        if let line = item.line, let quote = item.quote {
                            DisclosureGroup {
                                if let change = item.change {
                                    RevisionEvidence(change: change)
                                } else { Citation(line: line) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HighlightedCaptionText(text: quote, enabled: true).equatable()
                                        .captionLine().lineLimit(3)
                                    if let change = item.change { RevisionValues(change: change) }
                                    HStack(spacing: 6) {
                                        if item.byModel { Text("AI 找到") }
                                        if let person = line.participant { Text(person) }
                                        Text(line.time, format: .dateTime.hour().minute().second())
                                    }.font(.caption).foregroundStyle(.secondary)
                                }
                            }.id(line.id)
                        } else {
                            Label("还没找到明确原句", systemImage: "circle.dotted")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                }
            } header: {
                Text("已找到线索 \(report.answered)/\(report.items.count)")
            } footer: {
                Text("轻点线索查看原话和译文。金额、时间与条件请和对方确认。")
            }.surfaceRow()
        }
    }
}

private struct ListeningChanges: View {
    let report: ListeningReport
    let notebook: ListeningNotebook?
    @ViewBuilder var body: some View {
        if !report.changes.isEmpty {
            Section {
                ForEach(report.changes) { change in
                    DisclosureGroup {
                        RevisionEvidence(change: change)
                        if let notebook {
                            Button("忽略这次提示") { notebook.dismiss(change) }.buttonStyle(.borderless)
                        }
                    } label: { RevisionValues(change: change) }
                }
            } header: {
                Text("可能改口 · \(report.totalChanges) 处")
            } footer: {
                Text("显示最近 40 处提示。保留两次说法，不改写字幕，也不推断缺少的单位。")
            }.surfaceRow()
        }
    }
}

/// Only a source line with an explicit correction cue adds an inline row.
struct SpokenRevisionHint: View {
    @ObservedObject var notebook: ListeningNotebook
    let lineID: UUID
    @ViewBuilder var body: some View {
        if let change = notebook.report.changes.first(where: { $0.id == lineID }) {
            DisclosureGroup {
                RevisionEvidence(change: change)
                Button("忽略这次提示") { notebook.dismiss(change) }
                    .font(.footnote).frame(minHeight: 44)
            } label: {
                RevisionValues(change: change)
            }
        }
    }
}

private struct RevisionValues: View {
    let change: ListeningReport.Change
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label("可能改口", systemImage: "arrow.triangle.swap")
                Text(change.current.time, format: .dateTime.hour().minute().second()).monospacedDigit()
            }.font(.caption.weight(.medium)).foregroundStyle(AudioTheme.accent)
            AdaptiveRow {
                Text(verbatim: change.revision.oldValue).strikethrough().foregroundStyle(.secondary)
                Image(systemName: "arrow.right").accessibilityLabel("改为")
                Text(verbatim: change.revision.newValue).fontWeight(.semibold)
            }.font(.subheadline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("可能从 \(change.revision.oldValue) 改为 \(change.revision.newValue)")
    }
}

private struct Citation: View {
    @EnvironmentObject private var listener: TranslationViewModel
    let line: MeetingLine
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                if let speaker = line.participant { Text(speaker) }
                Text(line.time, format: .dateTime.hour().minute().second()).monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
            HighlightedCaptionText(text: line.original, enabled: true)
                .equatable().captionLine().textSelection(.enabled)
            if !line.translated.isEmpty, line.translated != line.original {
                Text(line.translated).captionLine().foregroundStyle(.secondary).textSelection(.enabled)
            }
            ConversionReferenceRow(text: line.original)
            // A snapshot can outlive the rolling caption window or a repair.
            // Never replay a different version under a historical quotation.
            if !listener.dialogueOwnsAudio, !listener.isBusy, !listener.listeningWithoutHeadphones,
               let caption = listener.captions.first(where: { $0.id == line.id }),
               caption.original == line.original && caption.translated == line.translated,
               listener.hasOriginal(caption) || listener.canReplay(caption) {
                HStack(spacing: 12) {
                    if listener.isReplaying && listener.replayingCaptionID == caption.id {
                        Button("停止回听") { listener.stopReplay() }
                    } else {
                        if listener.hasOriginal(caption) {
                            Button("回听原声") { listener.requestListeningReplay(caption.id, mode: .original) }
                        }
                        if listener.canReplay(caption) {
                            Button("回听译音") { listener.requestListeningReplay(caption.id, mode: .translation) }
                        }
                    }
                }.font(.footnote).buttonStyle(.borderless).frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

private struct RevisionEvidence: View {
    @EnvironmentObject private var services: MeetingModelPreferences
    let change: ListeningReport.Change
    @State private var token: UUID?
    @State private var verdict: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let earlier = change.earlier {
                Citation(line: earlier)
                Divider()
            }
            Citation(line: change.current)
            if let verdict { Text(verdict).font(.footnote).foregroundStyle(.secondary) }
            if let service = services.assistant {
                Text("发送相关原句到 " + service.baseURL).font(.caption).foregroundStyle(.secondary)
                Button {
                    if token != nil { token = nil }
                    else { verdict = nil; token = UUID() }
                } label: {
                    if token == nil {
                        Label { Text("在线核对 · " + service.model) } icon: { AssistantGlyph(size: 18) }
                    } else {
                        Label("取消核对", systemImage: "xmark")
                    }
                }.font(.footnote.weight(.medium)).buttonStyle(.borderless).frame(minHeight: 44)
            }
        }
        .onChange(of: services.assistant) { _, _ in token = nil; verdict = nil }
        .onChange(of: change.sourceSnapshot) { _, _ in token = nil; verdict = nil }
        .onDisappear { token = nil }
        .task(id: token) {
            guard let request = token, let service = services.assistant else { return }
            let check = await SpokenRevisionVerifier.verify(change.revision, previous: change.earlier, current: change.current, connection: service)
            guard !Task.isCancelled, request == token, service == services.assistant else { return }
            token = nil
            switch check {
            case true?: verdict = "AI 也找到了明确改口的表达。"
            case false?: verdict = "AI 判断两处可能是不同信息，请核对原话。"
            case nil: verdict = "AI 暂时无法判断，请核对原话。"
            }
        }
    }
}
