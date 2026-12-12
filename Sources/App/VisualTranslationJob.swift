import Combine
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct SelectedVisualPhoto: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let info = try received.file.resourceValues(forKeys: [.fileSizeKey])
            guard let size = info.fileSize, size <= 64 * 1024 * 1024 else {
                throw PipelineError.message("请选择不超过 64 MB 的照片。")
            }
            try Task.checkCancellation()
            return Self(data: try Data(contentsOf: received.file))
        }
    }
}

struct VisualBilingualFile: FileDocument {
    static var readableContentTypes: [UTType] { VisualExportFormat.allCases.map(\.type) }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
final class VisualTranslationJob: ObservableObject {
    @Published private(set) var picture: CGImage?
    @Published private(set) var area = VisualRegion.whole
    @Published private(set) var blocks: [VisualTextBlock] = []
    @Published private(set) var fileName = ""
    @Published private(set) var isWordDocument = false
    @Published private(set) var step = ""
    @Published private(set) var progress: Double?
    @Published private(set) var completed = 0
    @Published private(set) var missingPack = false
    @Published var notice = ""
    @Published var exporting = false
    @Published var exportFormat = VisualExportFormat.pdf
    @Published var exportFile: VisualBilingualFile?

    private let reader = VisualTranslationReader()
    private var token = UUID()
    private var task: Task<Void, Never>?
    private var partial: VisualTranslationMemory.Partial?
    private var direction: VisualTranslationMemory.Direction?
    private var memory = VisualTranslationMemory()

    var busy: Bool { !step.isEmpty }
    var complete: Bool { !blocks.isEmpty && completed == blocks.count }
    var hasProgress: Bool { completed > 0 || partial != nil }
    var previousDirections: [VisualTranslationMemory.Direction] { memory.directions.filter { $0.profile == direction?.profile } }
    private var tool: TranslationTool { picture == nil ? .document : .image }

    func stop() {
        token = UUID()
        task?.cancel()
        task = nil
        step = ""
        progress = nil
    }

    private func run(_ title: String, perform: @escaping @MainActor (UUID) async throws -> Void) {
        stop()
        let id = token
        step = title
        missingPack = false
        notice = ""
        task = Task { [weak self] in
            guard let self, self.token == id else { return }
            defer {
                if self.token == id {
                    self.task = nil
                    self.step = ""
                    self.progress = nil
                }
            }
            do { try await perform(id) }
            catch {
                guard self.token == id, !(error is CancellationError) else { return }
                self.missingPack = (error as? MissingTranslationPack)?.supported == true
                self.notice = error.localizedDescription
            }
        }
    }

    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        guard token == id else { throw CancellationError() }
    }

    func importDocument(_ url: URL, preferred: AppLanguage?) {
        run("读取文档") { [self] id in
            let items = try await reader.document(at: url, preferred: preferred) { [weak self] page, total in
                Task { @MainActor in
                    guard let self, self.token == id, self.busy, total > 0 else { return }
                    let value = Double(page) / Double(total)
                    guard value > (self.progress ?? 0) else { return }
                    self.step = "读取第 \(page) / \(total) 页"
                    self.progress = value
                }
            }
            try check(id)
            resetRows()
            picture = nil
            isWordDocument = url.pathExtension.lowercased() == "docx"
            fileName = url.deletingPathExtension().lastPathComponent
            blocks = items
        }
    }

    func importPhoto(data: Data, preferred: AppLanguage?) {
        importImage(preferred: preferred) { [reader] in try await reader.picture(data: data) }
    }

    func importPhoto(url: URL, preferred: AppLanguage?) {
        importImage(preferred: preferred) { [reader] in try await reader.picture(at: url) }
    }

    func importPhoto(_ item: PhotosPickerItem, preferred: AppLanguage?) {
        importImage(preferred: preferred) { [reader] in
            guard let photo = try await item.loadTransferable(type: SelectedVisualPhoto.self) else {
                throw PipelineError.message("照片尚未导入，请等待原图下载完成再试。")
            }
            return try await reader.picture(data: photo.data)
        }
    }

    private func importImage(preferred: AppLanguage?, load: @escaping @MainActor () async throws -> CGImage) {
        run("读取图片") { [self] id in
            let image = try await load()
            try check(id)
            resetRows()
            fileName = ""
            isWordDocument = false
            picture = image
            area = VisualRegion.whole
            step = "识别图片文字"
            let items = try await reader.recognize(image, crop: area, preferred: preferred)
            try check(id)
            blocks = items
        }
    }

    func recognize(area: CGRect, preferred: AppLanguage?) {
        guard let picture else { return }
        run("识别选区文字") { [self] id in
            let items = try await reader.recognize(picture, crop: area, preferred: preferred)
            try check(id)
            resetRows()
            self.area = area
            blocks = items
        }
    }

    private func resetRows() {
        blocks = []
        partial = nil
        completed = 0
        direction = nil
        memory = VisualTranslationMemory()
    }

    func synchronize(with workspace: TranslationWorkspace) {
        let next = VisualTranslationMemory.Direction(source: workspace.source, target: workspace.target,
                                                     profile: workspace.profile(for: tool))
        guard let direction, direction != next else { return }
        stop()
        workspace.stopVoice()
        let snapshot = memory.switchFrom(direction, to: next, blocks: blocks, partial: partial)
        self.direction = next
        partial = snapshot?.partial
        notice = snapshot == nil ? "" : "已恢复该方向的翻译进度。"
        missingPack = false
        blocks = blocks.map {
            var item = $0
            item.translated = snapshot?.translated[item.id] ?? ""
            return item
        }
        completed = snapshot?.translated.count ?? 0
    }

    func correct(id: Int, text: String) {
        guard !busy, blocks.indices.contains(id) else { return }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, blocks[id].original != cleaned else { return }
        if !blocks[id].translated.isEmpty { completed -= 1 }
        blocks[id].original = cleaned
        blocks[id].translated = ""
        if partial?.id == id { partial = nil }
        memory.invalidate(id)
        notice = ""
    }

    func translate(using workspace: TranslationWorkspace) {
        synchronize(with: workspace)
        guard !busy, !blocks.isEmpty, !complete else { return }
        let source = workspace.source
        let target = workspace.target
        let selectedTool = tool
        let settings = workspace.profile(for: selectedTool)
        direction = VisualTranslationMemory.Direction(source: source, target: target, profile: settings)
        let original = blocks.map(\.original).joined(separator: "\n\n")
        let detected = source ?? workspace.detectLanguage(String(original.prefix(1_200)))
        workspace.resetContext()
        run("准备翻译") { [self] id in
            defer { if token == id { workspace.resetContext() } }
            for index in blocks.indices {
                try check(id)
                let block = blocks[index]
                if !block.translated.isEmpty { continue }
                let chunks = VisualTextBatch.chunks(block.original)
                let preferred = source ?? workspace.detectLanguage(String(block.original.prefix(1_200))) ?? detected
                var results = partial?.id == block.id ? (partial?.pieces ?? []) : []
                for part in results.count..<chunks.count {
                    try check(id)
                    guard workspace.source == source, workspace.target == target else { throw CancellationError() }
                    let text = chunks[part].trimmingCharacters(in: .whitespacesAndNewlines)
                    step = "翻译 \(completed + 1) / \(blocks.count)"
                    progress = (Double(completed) + Double(part) / Double(chunks.count)) / Double(blocks.count)
                    let value: String
                    if text.contains(where: \.isLetter) {
                        guard workspace.profile(for: selectedTool) == settings else { throw CancellationError() }
                        value = try await workspace.translate(text, detected: preferred, tool: selectedTool)
                        try check(id)
                        guard workspace.source == source, workspace.target == target else { throw CancellationError() }
                        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            throw PipelineError.message("这段未返回译文，可以继续重试。")
                        }
                    } else {
                        // Keep prices, room numbers and punctuation verbatim.
                        value = text
                    }
                    results.append(value)
                    partial = (block.id, results)
                }
                try check(id)
                blocks[index].translated = results.joined(separator: "\n")
                completed += 1
                partial = nil
            }
            try check(id)
            guard complete else { return }
            let translation = blocks.map(\.translated).joined(separator: "\n\n")
            let saved = workspace.record(original, translated: translation, kind: picture == nil ? .document : .image, detected: detected)
            if workspace.saveHistory && (!saved || original.count > 40_000 || translation.count > 40_000) {
                notice = workspace.notice
            }
        }
    }

    func prepareExport(_ format: VisualExportFormat) {
        guard !busy, completed > 0 else { return }
        run("生成双语文档") { [self] id in
            let data = try await reader.export(blocks, format: format)
            try check(id)
            exportFormat = format
            exportFile = VisualBilingualFile(data: data)
            exporting = true
        }
    }
}
