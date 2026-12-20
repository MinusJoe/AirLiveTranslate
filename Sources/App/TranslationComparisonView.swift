import SwiftUI

@MainActor
final class ComparisonRunner: ObservableObject {
    struct Input {
        let text: String
        let from: AppLanguage
        let to: AppLanguage
    }
    struct Row: Identifiable {
        let id = UUID()
        let target: ComparisonTarget
        var value: ComparedText = .waiting
        var status = ""
        var seconds: Double?
    }

    @Published private(set) var rows: [Row] = []
    private(set) var input: Input?
    private var tasks: [Task<Void, Never>] = []
    private var pools: [TextTranslationPool] = []
    private var generation = UUID()
    var running: Bool {
        rows.contains { row in
            switch row.value {
            case .waiting, .draft: true
            case .failure, .complete: false
            }
        }
    }

    func clear() {
        generation = UUID()
        input = nil
        tasks.forEach { $0.cancel() }
        pools.forEach { $0.cancel() }
        tasks.removeAll()
        pools.removeAll()
        rows.removeAll()
    }

    func start(_ selection: TranslationComparison, workspace: TranslationWorkspace, text: String,
               from: AppLanguage, to: AppLanguage) {
        let services = workspace.listener.modelPreferences
        guard selection.validate(catalog: services.catalog, localOnly: workspace.preferLocal),
              !text.isEmpty, text.count <= 4000, from != to else { return }
        clear()
        input = Input(text: text, from: from, to: to)
        let token = generation
        let profile = workspace.profile(for: .text)
        let instructions = profile.instructions
        let preferences = workspace.preferences
        rows = selection.targets.map { Row(target: $0) }
        for (index, row) in rows.enumerated() {
            do {
                // Fallback would incorrectly credit Apple's result to a provider.
                let pool = try TextTranslationPool(connection: row.target.connection, use: .live, contextual: false,
                                                   instructions: instructions, automaticFallback: false, comparing: true)
                pools.append(pool)
                tasks.append(Task { [weak self] in
                    defer { pool.cancel() }
                    guard !Task.isCancelled, self?.generation == token,
                          selection.validate(catalog: services.catalog, localOnly: workspace.preferLocal),
                          workspace.input.trimmingCharacters(in: .whitespacesAndNewlines) == text,
                          workspace.target == to, (workspace.source ?? workspace.detectLanguage(text)) == from,
                          preferences == workspace.preferences, profile == workspace.profile(for: .text) else {
                        if self?.generation == token { self?.clear() }
                        return
                    }
                    do {
                        let translation = try await pool.translate(text, from: from, to: to, onPartial: { [weak self] part in
                            guard let self, !Task.isCancelled, self.generation == token, profile == workspace.profile(for: .text) else { return }
                            self.rows[index].value = .draft(part)
                            self.rows[index].seconds = pool.firstResponseSeconds
                        })
                        guard let self, !Task.isCancelled, self.generation == token else { return }
                        guard selection.validate(catalog: services.catalog, localOnly: workspace.preferLocal),
                              workspace.input.trimmingCharacters(in: .whitespacesAndNewlines) == text,
                              workspace.target == to, (workspace.source ?? workspace.detectLanguage(text)) == from,
                              preferences == workspace.preferences, profile == workspace.profile(for: .text) else {
                            self.clear()
                            return
                        }
                        self.rows[index].value = translation.isEmpty ? .failure("没有返回译文") : .complete(translation)
                        self.rows[index].seconds = pool.firstResponseSeconds
                        self.rows[index].status = pool.streamStatus
                    } catch {
                        guard let self, !Task.isCancelled, self.generation == token else { return }
                        self.rows[index].value = .failure(error.localizedDescription)
                    }
                })
            } catch { rows[index].value = .failure(error.localizedDescription) }
        }
    }
}

struct TranslationComparisonView: View {
    @ObservedObject var workspace: TranslationWorkspace
    @EnvironmentObject private var services: MeetingModelPreferences
    @StateObject private var runner = ComparisonRunner()
    @State private var selected = TranslationComparison()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    private var original: String { workspace.input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var language: AppLanguage? { workspace.source ?? workspace.detectLanguage(original) }
    private var candidates: [ComparisonTarget] { ComparisonTarget.candidates(in: services.catalog) }
    private var ready: Bool {
        selected.validate(catalog: services.catalog, localOnly: workspace.preferLocal) &&
            language != nil && language != workspace.target && (1...4000).contains(original.count)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(original).lineLimit(4).font(.subheadline)
                    if let language {
                        Text(language.localizedName + " → " + workspace.target.localizedName)
                            .font(AudioTheme.meta).foregroundStyle(.secondary)
                    }
                }.surfaceRow()
                if runner.rows.isEmpty {
                    selection
                } else {
                    ForEach(runner.rows) { row in result(row) }
                    Button(runner.running ? "停止对比" : "重新选择模型") { runner.clear() }.surfaceRow()
                }
            }
            .audioList()
            .navigationTitle("对比翻译").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { AudioCloseButton { runner.clear(); dismiss() } }
            }
        }
        .onAppear {
            if let connection = workspace.connection, let option = candidates.first(where: { $0.connection == connection }),
               !selected.targets.contains(option) { selected.toggle(option) }
        }
        .onChange(of: services.catalog) { _, _ in runner.clear(); selected = TranslationComparison() }
        .onChange(of: workspace.input) { _, _ in runner.clear() }
        .onChange(of: workspace.source) { _, _ in runner.clear() }
        .onChange(of: workspace.target) { _, _ in runner.clear() }
        .onChange(of: workspace.preferLocal) { _, _ in runner.clear(); dismiss() }
        .onChange(of: scene) { _, phase in if phase == .background && runner.running { runner.clear() } }
        .onDisappear { runner.clear() }
    }

    private var selection: some View {
        Group {
            Section {
                ForEach(selected.targets) { candidate in
                    Button { selected.toggle(candidate) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: candidate.name).foregroundStyle(AudioTheme.text)
                                if let endpoint = candidate.connection?.baseURL {
                                    Text(verbatim: endpoint).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "minus.circle")
                        }.frame(minHeight: 44)
                    }.accessibilityHint("从本次对比移除")
                }
                if selected.targets.count < TranslationComparison.maximum {
                    Menu {
                        ForEach(candidates.filter { !selected.targets.contains($0) }) { candidate in
                            Button(candidate.name) { selected.toggle(candidate) }
                        }
                    } label: { Label("添加模型", systemImage: "plus") }
                }
                if let style = services.catalog.wording?[.text], !workspace.profile(for: .text).instructions.isEmpty {
                    LabeledContent("模型风格", value: style.style.title)
                    if style.style == .custom {
                        Text(verbatim: style.normalized.prompt).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("选择 2 到 3 个模型") } footer: {
                if language == nil || language == workspace.target {
                    Text("请返回并选择不同的原文和目标语种。")
                } else if original.count > 4000 { Text("单次对比最多 4000 字。") }
                else {
                    Text("原文、命中术语、场景和风格指令将分别发送给列出的在线模型，可能产生费用。对比时关闭自动降级，只记录你采用的译文。")
                }
            }.surfaceRow()
            Button("确认并开始对比") {
                if let language {
                    runner.start(selected, workspace: workspace, text: original, from: language, to: workspace.target)
                }
            }.disabled(!ready).surfaceRow()
        }
    }

    private func result(_ row: ComparisonRunner.Row) -> some View {
        Section {
            switch row.value {
            case .waiting: ProgressView("正在翻译")
            case .draft(let draft):
                Text(draft).captionLine()
                Text("翻译中").font(AudioTheme.meta).foregroundStyle(.secondary)
            case .failure(let reason): Text(reason).font(.footnote).foregroundStyle(AudioTheme.secondary)
            case .complete(let translated):
                Text(translated).captionLine().textSelection(.enabled)
                HStack {
                    Text(row.status).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("采用") {
                        guard let text = row.value.exportable, let input = runner.input else { return }
                        workspace.useComparison(text, original: input.text, from: input.from, to: input.to,
                                                label: row.target.name)
                        runner.clear()
                        dismiss()
                    }.buttonStyle(.borderless).frame(minHeight: 44)
                }
            }
        } header: {
            HStack {
                Text(verbatim: row.target.name)
                Spacer()
                if let seconds = row.seconds { Text("首字 \(seconds, specifier: "%.2f") 秒").monospacedDigit() }
            }
        }.surfaceRow()
    }
}
