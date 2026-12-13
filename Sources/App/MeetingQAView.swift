import SwiftUI

/// Each page owns a frozen meeting and a single, disposable question. The
/// confirmation sheet renders exactly the data the service is allowed to use.
@MainActor
struct MeetingQAView: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case search = "找原句"
        case apple = "Apple 智能"
        case online = "总结模型"
        var id: Self { self }
    }

    private struct Submission: Identifiable {
        let id = UUID()
        let version: MeetingQASnapshot.Version
        let request: MeetingQARequest
        let destination: MeetingConnection
    }

    private let snapshot: MeetingQASnapshot
    private let listening: Bool
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @Environment(\.scenePhase) private var scenePhase
    @State private var question = ""
    @State private var mode: Mode = .search
    @State private var sources: [MeetingQAReference] = []
    @State private var selected: Set<Int> = []
    @State private var answers: [MeetingQAAnswer] = []
    @State private var query = ""
    @State private var notice = ""
    @State private var approval: Submission?
    @State private var operation: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var appleProblem = MeetingSummary.unavailableReason
    @FocusState private var editing: Bool

    init(minutes: MeetingMinutes, listening: Bool) {
        snapshot = MeetingQASnapshot(minutes: minutes)
        self.listening = listening
    }

    init(record: TranslationRecord) {
        snapshot = MeetingQASnapshot(record: record)
        listening = false
    }

    private var remote: MeetingConnection? {
        guard !snapshot.archived, !listening, !preferences.travelLocalOnly else { return nil }
        return preferences.remote(for: .summary)
    }

    private var normalized: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var working: Bool { operation != nil }
    private var selectedSources: [MeetingQAReference] { sources.filter { selected.contains($0.id) } }
    private var canSearch: Bool {
        !normalized.isEmpty && question.count <= MeetingQARequest.questionLimit && snapshot.version.count > 0
    }

    var body: some View {
        List {
            input
            if !notice.isEmpty {
                Text(notice).font(.footnote).foregroundStyle(AudioTheme.secondary).surfaceRow()
            }
            if !answers.isEmpty {
                Section {
                    ForEach(answers) { answer in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: answer.answer).captionLine().textSelection(.enabled)
                            MeetingQAQuote(citation: answer.citation)
                        }.padding(.vertical, 4).surfaceRow()
                    }
                } header: { AudioSectionTitle("AI 回答 · 请核对引用") }
            }
            if !sources.isEmpty && query == normalized {
                generationOptions
                excerpts
            }
        }
        .audioList().navigationTitle("会议问答").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: question) { _, _ in resetSearch() }
        .onChange(of: mode) { _, _ in cancel(); answers = []; notice = "" }
        .onChange(of: remote) { _, _ in cancel(); answers = []; mode = .search }
        .onChange(of: snapshot.version) { _, _ in resetSearch(); mode = .search }
        .onChange(of: scenePhase) { _, state in
            if state == .background { cancel() }
            if state == .active { appleProblem = MeetingSummary.unavailableReason }
        }
        .onDisappear { cancel() }
        .audioSheet(item: $approval) { job in
            MeetingQAConfirmation(request: job.request, service: job.destination) {
                approval = nil
                guard job.version == snapshot.version, job.destination == remote,
                      mode == .online, job.request.question == normalized,
                      job.request.references == selectedSources else {
                    notice = "内容或模型配置已变化，请重新确认。"
                    return
                }
                generate(job.request, destination: job.destination)
            }
        }
    }

    private var input: some View {
        Section {
            TextField("例如，谁负责跟进预算？", text: $question, axis: .vertical)
                .lineLimit(1...4).focused($editing).accessibilityLabel("向这份会议记录提问")
            HStack {
                if working {
                    ProgressView().controlSize(.small)
                    Text("处理中").font(.footnote)
                    Spacer()
                    Button("取消") { cancel() }.buttonStyle(.borderless)
                } else {
                    Text("\(question.count) / \(MeetingQARequest.questionLimit)")
                        .font(AudioTheme.meta).foregroundStyle(.secondary)
                    Spacer()
                    Button { search() } label: { Label("本机检索", systemImage: "magnifyingglass") }
                        .buttonStyle(.glassProminent).disabled(!canSearch)
                }
            }.frame(minHeight: 44)
        } footer: {
            if snapshot.version.count == 0 {
                Text("没有可检索的编号原文。")
            } else if snapshot.archived {
                Text(snapshot.truncated ? "收藏有截断，仅检索已保存的完整段落。旧记录可能包含过往修订。" :
                     "只检索这份收藏中的会议正文。旧记录可能包含过往修订。")
            } else {
                Text(snapshot.truncated ? "仅检索已收录的定稿原句。会议过长，部分发言未收录。" :
                     "检索打开纪要时的定稿原句。要查看后续发言，请重新打开纪要。")
            }
        }.surfaceRow()
    }

    private var generationOptions: some View {
        Section {
            if !listening {
                Picker("回答方式", selection: $mode) {
                    ForEach(Mode.allCases.filter { $0 != .online || remote != nil }) { option in
                        Text(option.rawValue).tag(option)
                    }
                }.pickerStyle(.segmented).disabled(working)
                if mode == .apple, let appleProblem {
                    Text(appleProblem).font(.footnote).foregroundStyle(.secondary)
                } else if mode != .search {
                    if mode == .online, let remote {
                        LabeledContent("会议总结模型", value: remote.model).font(.footnote)
                    }
                    Button {
                        do {
                            let request = try MeetingQARequest(question: normalized, references: selectedSources)
                            if mode == .apple { generate(request, destination: nil) }
                            else if mode == .online, let remote {
                                approval = Submission(version: snapshot.version, request: request, destination: remote)
                            }
                        } catch { notice = error.localizedDescription }
                    } label: {
                        Label(mode == .online ? "预览发送内容（\(selected.count)）" : "用所选原句回答（\(selected.count)）",
                              systemImage: mode == .online ? "doc.text.magnifyingglass" : "sparkles")
                    }.buttonStyle(.borderless).disabled(working || selected.isEmpty)
                }
            } else {
                Text("听译期间可检索原句。暂停后重新打开纪要即可生成 AI 回答。").font(.footnote)
            }
        } footer: {
            if !listening {
                if snapshot.archived { Text("收藏仅使用本机处理。") }
                else if preferences.travelLocalOnly { Text("离线模式下仅使用本机。") }
                else if remote == nil { Text("可在模型中心为会议总结指定在线模型。") }
                else { Text("本机检索不会联网。只有你确认后才会发送所选原句。") }
            }
        }.surfaceRow()
    }

    private var excerpts: some View {
        Section {
            ForEach(sources) { source in
                VStack(alignment: .leading, spacing: 6) {
                    if mode != .search {
                        Toggle("引用 [\(source.id)]", isOn: Binding(
                            get: { selected.contains(source.id) },
                            set: { isOn in
                                if isOn { selected.insert(source.id) } else { selected.remove(source.id) }
                                answers = []
                                notice = ""
                            }
                        )).font(.footnote).disabled(working)
                    }
                    if source.correctedValue != nil {
                        Label("可能有改口，请核对", systemImage: "arrow.triangle.swap")
                            .font(.caption).foregroundStyle(AudioTheme.accent)
                    }
                    ForEach(source.citations, id: \.number) { item in MeetingQAQuote(citation: item) }
                }.padding(.vertical, 4).surfaceRow()
            }
        } header: { AudioSectionTitle("相关原句 · \(sources.count)") } footer: {
            Text("编号对应会议记录。相关性由本机关键词匹配，引用前请核对原意。")
        }
    }

    private func cancel() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        approval = nil
    }

    private func resetSearch() {
        cancel()
        sources = []
        answers = []
        selected = []
        query = ""
        notice = ""
    }

    private func search() {
        guard canSearch, !working else { return }
        editing = false
        resetSearch()
        let token = generation
        let requested = normalized
        operation = Task { @MainActor in
            defer { if generation == token { operation = nil } }
            do {
                let found = try await MeetingQAService.search(requested, snapshot: snapshot)
                guard !Task.isCancelled, generation == token, requested == normalized else { return }
                query = requested
                sources = found
                if let first = found.first { selected = [first.id] }
                else { notice = "没有找到相关定稿原句。可换用人名、日期或关键词检索。" }
            } catch {
                if !Task.isCancelled && generation == token { notice = error.localizedDescription }
            }
        }
    }

    private func generate(_ request: MeetingQARequest, destination: MeetingConnection?) {
        guard !listening, !working, request.question == query, request.references == selectedSources else { return }
        cancel()
        let token = generation
        answers = []
        notice = ""
        operation = Task { @MainActor in
            defer { if generation == token { operation = nil } }
            do {
                try Task.checkCancellation()
                guard generation == token, request.question == normalized, request.references == selectedSources else { return }
                let verified: [MeetingQAAnswer]
                if let destination {
                    guard mode == .online, remote == destination else { return }
                    verified = try await MeetingQAService.online(request, confirmed: destination, preferences: preferences)
                } else {
                    guard mode == .apple else { return }
                    verified = try await MeetingQAService.apple(request)
                }
                try Task.checkCancellation()
                guard generation == token, request.question == normalized,
                      request.references == selectedSources, destination == nil || destination == remote else { return }
                answers = verified
                if verified.isEmpty { notice = "没有可核对的回答，请直接查看原句或更换引用。" }
            } catch {
                if !Task.isCancelled && generation == token { notice = error.localizedDescription }
            }
        }
    }
}

private struct MeetingQAQuote: View {
    let citation: MeetingQACitation
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("[\(citation.number)]").font(AudioTheme.meta).monospacedDigit().foregroundStyle(AudioTheme.accent)
            Text(verbatim: citation.quote).font(.subheadline).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MeetingQAConfirmation: View {
    let request: MeetingQARequest
    let service: MeetingConnection
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: service.baseURL).font(.footnote)
                    Text(verbatim: service.model).font(.subheadline.weight(.medium))
                } header: { Text("本次发送给") }.surfaceRow()
                Section { Text(verbatim: request.question) } header: { Text("问题") }.surfaceRow()
                Section {
                    ForEach(request.references.flatMap(\.citations).sorted { $0.number < $1.number }, id: \.number) { item in
                        MeetingQAQuote(citation: item).surfaceRow()
                    }
                } header: { Text("仅发送以下编号原句") } footer: {
                    Text("这些原句可能含敏感信息。不会发送其他发言、译文、音频、声纹或关注清单。")
                }
                Button("仅发送本次") { confirm() }.frame(maxWidth: .infinity, minHeight: 44).surfaceRow()
            }
            .audioList().navigationTitle("确认发送").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}
