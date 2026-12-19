import ImageIO
import NaturalLanguage
import SwiftUI
import Translation
import UIKit
import UniformTypeIdentifiers
import Vision

/// This extension deliberately has no shared credentials, server or recording
/// capability. A shared image is decoded at thumbnail scale and stays local.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let view = SharedTranslation(items: items) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: view)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private enum ShareIssue: LocalizedError {
    case noText, tooLarge, missing, undetermined
    var errorDescription: String? {
        switch self {
        case .noText: "未找到可翻译的文字。可选择一段文字或一张图片分享。"
        case .tooLarge: "分享入口最多处理 4000 字，长文请在 VoxTranslate 中导入。"
        case .missing: "本机缺少此语言组合或系统不支持，请到 VoxTranslate 模型中心检查。"
        case .undetermined: "无法识别原文，请手动选择语言。"
        }
    }
}

private enum SharedOCR {
    static func extract(_ url: URL) throws -> String {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: 1800]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw ShareIssue.noText
        }
        let request = VNRecognizeTextRequest()
        request.automaticallyDetectsLanguage = true
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

private struct SharedTranslation: View {
    let items: [NSExtensionItem]
    let finish: () -> Void
    @State private var original = ""
    @State private var translated = ""
    @State private var status = ""
    @State private var loading = true
    @State private var importing = true
    @State private var generation = UUID()
    @State private var from = ""
    @AppStorage("share.target") private var to = "zh-Hans"
    @State private var languages: [String] = []
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("原文", selection: $from) {
                        Text("自动识别").tag("")
                        languageOptions
                    }
                    Picker("译成", selection: $to) { languageOptions }
                } footer: { Text("仅使用已下载的本机语种，不保存历史。") }
                .disabled(importing)
                Section("原文") {
                    TextEditor(text: Binding(get: { original }, set: { reset(); original = $0 }))
                        .frame(minHeight: 90).disabled(importing)
                    if loading { ProgressView() }
                    else {
                        Button("翻译") { start(importing: false) }
                            .disabled(original.isEmpty)
                    }
                }
                if !status.isEmpty { Text(status).font(.footnote) }
                if !translated.isEmpty {
                    Section("译文") {
                        Text(translated).textSelection(.enabled)
                        Button("复制译文") { UIPasteboard.general.string = translated }
                    }
                }
            }
            .navigationTitle("VoxTranslate").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { reset(); finish() } } }
            .onAppear { if importing && task == nil { start(importing: true) } }
            .onChange(of: from) { _, _ in reset() }
            .onChange(of: to) { _, _ in reset() }
            .onDisappear { reset() }
        }
    }

    private var languageOptions: some View {
        ForEach(languages, id: \.self) { code in Text(label(code)).tag(code) }
    }

    private func label(_ code: String) -> String {
        Locale(identifier: "zh-Hans").localizedString(forIdentifier: code) ?? code
    }

    private func reset() {
        generation = UUID()
        task?.cancel()
        task = nil
        translated = ""
        status = ""
        loading = false
    }

    private func start(importing first: Bool) {
        reset()
        let token = generation
        loading = true
        task = Task {
            defer {
                if generation == token { importing = false; loading = false; task = nil }
            }
            do {
                if first {
                    let available = await LanguageAvailability().supportedLanguages
                    guard !Task.isCancelled, token == generation else { return }
                    var options = Set(available.compactMap { $0.languageCode?.identifier })
                    options.remove("zh")
                    options.formUnion(["en", "zh-Hans", "zh-Hant", to])
                    languages = options.sorted { label($0) < label($1) }
                    let value = try await readInput()
                    guard !Task.isCancelled, generation == token else { return }
                    original = value
                    importing = false
                }
                try await translate(token)
            } catch { if !Task.isCancelled, generation == token { status = error.localizedDescription } }
        }
    }

    private func readInput() async throws -> String {
        let providers = items.flatMap { $0.attachments ?? [] }
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
            return try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                    do {
                        if let error { throw error }
                        guard let url else { throw ShareIssue.noText }
                        continuation.resume(returning: try SharedOCR.extract(url))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }
        if let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) {
            return try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadObject(ofClass: NSString.self) { value, error in
                    if let text = value as? NSString { continuation.resume(returning: text as String) }
                    else { continuation.resume(throwing: error ?? ShareIssue.noText) }
                }
            }
        }
        return items.compactMap { $0.attributedContentText?.string }.joined(separator: "\n")
    }

    private func translate(_ token: UUID) async throws {
        guard !Task.isCancelled, generation == token else { return }
        let text = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = (from, to)
        do {
            guard !text.isEmpty else { throw ShareIssue.noText }
            guard text.count <= 4000 else { throw ShareIssue.tooLarge }
            let code = from.isEmpty ? NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue : from
            guard let code else { throw ShareIssue.undetermined }
            if code == to { translated = text; status = "原文与目标语言相同"; return }
            let source = Locale.Language(identifier: code), target = Locale.Language(identifier: to)
            guard await LanguageAvailability().status(from: source, to: target) == .installed else { throw ShareIssue.missing }
            try Task.checkCancellation()
            let session = TranslationSession(installedSource: source, target: target)
            defer { session.cancel() }
            let value = try await session.translate(text).targetText
            guard !Task.isCancelled, generation == token, selected == (from, to),
                  text == original.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            translated = value
        } catch {
            if !Task.isCancelled, generation == token, selected == (from, to) { throw error }
        }
    }
}
