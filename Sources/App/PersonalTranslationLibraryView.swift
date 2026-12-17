import SwiftUI
import UniformTypeIdentifiers

/// A suggestion is never a translation result. Both the disclosure and the
/// adopting view revalidate it after the confirmation dialog.
struct PersonalMemorySuggestionView: View {
    let match: PersonalTranslationMatch
    let adopt: (PersonalTranslationEntry) -> Void
    @ObservedObject private var library = PersonalTranslationLibrary.shared
    @State private var confirm = false

    private var current: Bool {
        library.isCurrent(match, original: match.query, source: match.entry.source, target: match.entry.target)
    }

    var body: some View {
        if !match.isExact && current {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Text(match.entry.corrected).foregroundStyle(.secondary)
                    Text(match.entry.translated)
                    if match.canAdopt {
                        Button("采用这条记忆") { confirm = true }
                            .buttonStyle(.borderless).frame(minHeight: 44)
                    } else {
                        Text("关键信息可能有差异，仅供参考。").foregroundStyle(.secondary)
                    }
                }.font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label(match.label, systemImage: "books.vertical")
                    .font(.footnote.weight(.medium)).foregroundStyle(AudioTheme.accent)
            }
            .actionPrompt("替换译文？", isPresented: $confirm,
                          message: "原文不变。\n\(match.entry.translated)",
                          action: "采用", icon: .confirm) {
                if match.canAdopt && current { adopt(match.entry) }
            }
        }
    }
}

private struct PersonalMemoryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct PersonalTranslationLibraryView: View {
    private struct ImportPreview: Identifiable {
        let id = UUID()
        let memory: PersonalTranslationMemory
    }
    @ObservedObject private var library = PersonalTranslationLibrary.shared
    @State private var search = ""
    @State private var edit: PersonalTranslationEntry?
    @State private var deleting: PersonalTranslationEntry?
    @State private var warning = false
    @State private var exporting = false
    @State private var importing = false
    @State private var file: PersonalMemoryDocument?
    @State private var incoming: URL?
    @State private var preview: ImportPreview?
    @State private var notice = ""

    private var entries: [PersonalTranslationEntry] {
        library.memory.entries.filter { entry in
            search.isEmpty || [entry.original, entry.corrected, entry.translated, entry.direction]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        List {
            Section {
                Toggle("复用个人记忆", isOn: Binding(get: { library.enabled }, set: library.setEnabled))
                if let error = library.storageError {
                    Text(error).font(.footnote)
                    Button("重新载入") { library.reload() }
                }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                if incoming != nil { ProgressView("正在检查文件") }
            } footer: {
                Text("听译、连续对话和文字翻译按语向匹配。原文或修订完全一致才复用，术语优先。相近句只提示。记忆仅存本机，不训练模型。")
            }.surfaceRow()
            Section {
                if entries.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "还没有翻译记忆" : "没有匹配的记忆", systemImage: "books.vertical",
                                           description: Text(search.isEmpty ? "采用纠错结果时可勾选记住，也可以手动添加。" : "试试原文、译文或语种。"))
                }
                ForEach(entries) { entry in
                    Button { edit = entry } label: { PersonalMemoryRow(entry: entry) }
                        .buttonStyle(.plain)
                        .swipeActions(allowsFullSwipe: false) {
                            Button("删除", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) { deleting = entry }
                        }
                        .surfaceRow()
                }
            } header: { Text("已保存 \(library.memory.entries.count) 条") }
            .disabled(library.storageError != nil)
        }
        .audioList().navigationTitle("个人翻译记忆").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜索原文、修订或译文")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("添加记忆", systemImage: "plus") {
                        edit = PersonalTranslationEntry(source: .english, target: .chinese,
                                                        original: "", corrected: "", translated: "")
                    }
                    Button("导入 JSON", systemImage: "square.and.arrow.down") { importing = true }
                    Button("导出 JSON", systemImage: AirLiveSymbol.exportFile.rawValue) { warning = true }
                        .disabled(library.memory.entries.isEmpty)
                } label: { Image(airLive: .more) }
                .accessibilityLabel("管理翻译记忆")
                .disabled(incoming != nil || library.storageError != nil)
            }
        }
        .audioSheet(item: $edit) { item in PersonalMemoryEditor(entry: item) }
        .audioSheet(item: $preview) { value in
            PersonalMemoryImportView(imported: value.memory) { message in notice = message }
        }
        .actionPrompt(item: $deleting) { entry in
            ActionPrompt("删除这条记忆？", message: String(entry.original.prefix(50)),
                         primary: PromptAction("删除", .trash, destructive: true) {
                do { try library.remove(entry); notice = "" } catch { notice = error.localizedDescription }
            })
        }
        .actionPrompt("导出全部记忆？", isPresented: $warning,
                      message: "文件含原文、修订和译文，未加密。请存到可信位置。",
                      action: "导出", icon: .exportFile) {
            do {
                file = PersonalMemoryDocument(data: try library.memory.archive())
                exporting = true
            } catch { notice = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: file, contentType: .json, defaultFilename: "VoxTranslate-memory") { result in
            file = nil
            switch result {
            case .success: notice = "翻译记忆已导出。"
            case .failure(let error): notice = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do { incoming = try result.get() } catch { notice = error.localizedDescription }
        }
        .task(id: incoming) {
            guard let url = incoming else { return }
            defer { if incoming == url { incoming = nil } }
            do {
                let decoded = try await Task.detached(priority: .userInitiated) {
                    try Self.readFile(url)
                }.value
                try Task.checkCancellation()
                guard !decoded.entries.isEmpty else { notice = "这个文件没有记忆条目。"; return }
                preview = ImportPreview(memory: decoded)
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    nonisolated private static func readFile(_ url: URL) throws -> PersonalTranslationMemory {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: PersonalTranslationMemory.byteLimit + 1) ?? Data()
        return try PersonalTranslationMemory.decode(data)
    }
}

private struct PersonalMemoryRow: View {
    let entry: PersonalTranslationEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.direction).font(AudioTheme.meta).foregroundStyle(.secondary)
            if entry.original != entry.corrected {
                Text(entry.original).lineLimit(2).font(.footnote).strikethrough().foregroundStyle(.secondary)
            }
            Text(entry.corrected).lineLimit(3).font(.subheadline)
            Text(entry.translated).lineLimit(3).font(.subheadline.weight(.medium)).foregroundStyle(AudioTheme.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

private struct PersonalMemoryImportView: View {
    let imported: PersonalTranslationMemory
    let finished: (String) -> Void
    @ObservedObject private var library = PersonalTranslationLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var errorText = ""
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("仅导入可信文件。开启复用后，相同原文会直接使用导入的译文。与已有记忆重复的条目将跳过。")
                        .font(.footnote)
                    if !errorText.isEmpty { Text(errorText).font(.footnote) }
                }.surfaceRow()
                ForEach(imported.entries) { entry in PersonalMemoryRow(entry: entry).surfaceRow() }
            }
            .audioList().navigationTitle("核对 \(imported.entries.count) 条记忆").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: AirLiveSymbol.close.rawValue) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认导入") {
                        do {
                            let count = try library.importEntries(imported)
                            finished("已导入 \(count) 条，跳过 \(imported.entries.count - count) 条。")
                            dismiss()
                        } catch { errorText = error.localizedDescription }
                    }
                }
            }
        }
    }
}

private struct PersonalMemoryEditor: View {
    @EnvironmentObject private var saveFeedback: SaveFeedback
    let entry: PersonalTranslationEntry
    @ObservedObject private var library = PersonalTranslationLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var source: AppLanguage
    @State private var target: AppLanguage
    @State private var original: String
    @State private var corrected: String
    @State private var translated: String
    @State private var errorText = ""

    init(entry: PersonalTranslationEntry) {
        self.entry = entry
        _source = State(initialValue: entry.source)
        _target = State(initialValue: entry.target)
        _original = State(initialValue: entry.original)
        _corrected = State(initialValue: entry.corrected == entry.original ? "" : entry.corrected)
        _translated = State(initialValue: entry.translated)
    }

    private var draft: PersonalTranslationEntry {
        let revision = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        return PersonalTranslationEntry(id: entry.id, source: source, target: target, original: original,
                                        corrected: revision.isEmpty ? original : revision, translated: translated)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        LanguageChooser(title: "原文", languages: AppLanguage.allCases, selected: source) {
                            if let value = $0 { source = value }
                        }
                    } label: { LabeledContent("原文", value: source.localizedName) }
                    NavigationLink {
                        LanguageChooser(title: "译文", languages: AppLanguage.allCases, selected: target) {
                            if let value = $0 { target = value }
                        }
                    } label: { LabeledContent("译文", value: target.localizedName) }
                }
                Section {
                    TextField("听到或输入的原文", text: $original, axis: .vertical)
                    TextField("修订后的原文（可选）", text: $corrected, axis: .vertical)
                    TextField("采用的译文", text: $translated, axis: .vertical)
                } footer: { Text("仅在原文或修订完全相同时复用。请核对数字、人名和否定含义。每项最多 4000 字。") }
                if !errorText.isEmpty { Text(errorText).font(.footnote) }
            }
            .audioList().navigationTitle(entry.original.isEmpty ? "添加记忆" : "编辑记忆").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: AirLiveSymbol.close.rawValue) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", systemImage: AirLiveSymbol.save.rawValue) {
                        do {
                            try library.save(draft, replacing: entry.original.isEmpty ? nil : entry)
                            saveFeedback.show("翻译记忆已保存")
                            dismiss()
                        }
                        catch { errorText = error.localizedDescription }
                    }.disabled(!draft.valid)
                }
            }
        }
    }
}
