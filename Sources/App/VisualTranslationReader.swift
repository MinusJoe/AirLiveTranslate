import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision
import ZIPFoundation

enum VisualExportFormat: String, CaseIterable, Identifiable {
    case pdf = "PDF", word = "Word", text = "纯文本"
    var id: Self { self }
    var type: UTType {
        switch self {
        case .pdf: return .pdf
        case .text: return .plainText
        case .word:
            return UTType(filenameExtension: "docx")
                ?? UTType(importedAs: "org.openxmlformats.wordprocessingml.document", conformingTo: .data)
        }
    }
}

/// PDF, archive, bitmap and Vision work runs away from the UI. The reader never
/// extracts a file tree. Only the standard DOCX body and style parts are read.
actor VisualTranslationReader {
    private static let maximumFileSize = 64 * 1024 * 1024
    private static let fileTooLarge = PipelineError.message("请选择不超过 64 MB 的文件。")

    private func withFile<T>(_ url: URL, read: () throws -> T) throws -> T {
        guard url.isFileURL else { throw PipelineError.message("请选择本机或文件 App 中的文件。") }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            throw PipelineError.message("无法读取文件，请先将它下载到本机。")
        }
        guard size <= Self.maximumFileSize else { throw Self.fileTooLarge }
        try Task.checkCancellation()
        return try read()
    }

    func picture(at url: URL) throws -> CGImage {
        try withFile(url) { try picture(data: Data(contentsOf: url, options: .mappedIfSafe)) }
    }

    func picture(data: Data) throws -> CGImage {
        try Task.checkCancellation()
        guard data.count <= Self.maximumFileSize else { throw Self.fileTooLarge }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 3_072
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PipelineError.message("无法打开图片，请使用照片、截图或其他常见图片格式。")
        }
        return image
    }

    func recognize(_ image: CGImage, crop: CGRect, preferred: AppLanguage?) throws -> [VisualTextBlock] {
        let size = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        let pixels = VisualRegion.scaled(crop, to: size).integral.intersection(CGRect(origin: .zero, size: size))
        guard pixels.width >= 8, pixels.height >= 8, let bitmap = image.cropping(to: pixels) else {
            throw PipelineError.message("选区太小，请重新框选。")
        }
        let actual = CGRect(x: pixels.minX / size.width, y: pixels.minY / size.height,
                            width: pixels.width / size.width, height: pixels.height / size.height)
        var batch = VisualTextBatch()
        for line in try lines(in: bitmap, preferred: preferred) {
            let box = VisualRegion.imageBox(line.1, in: actual)
            if !box.isEmpty { try batch.append(line.0, box: box) }
        }
        guard !batch.blocks.isEmpty else { throw PipelineError.message("选区内未识别到文字，请重新框选或更换图片。") }
        return batch.blocks
    }

    private func lines(in image: CGImage, preferred: AppLanguage?) throws -> [(String, CGRect)] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.customWords = TranslationPreferences.load().terms
            .filter { preferred == nil || $0.source == preferred?.rawValue }.prefix(100).map(\.term)
        if let preferred, let supported = try? request.supportedRecognitionLanguages(),
           let match = supported.first(where: { $0 == preferred.rawValue || $0 == preferred.speechLocale })
                ?? supported.first(where: { $0.split(separator: "-").first == preferred.rawValue.split(separator: "-").first }) {
            request.recognitionLanguages = [match]
        } else {
            request.automaticallyDetectsLanguage = true
        }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return (candidate.string, observation.boundingBox)
        }
    }

    func document(at url: URL, preferred: AppLanguage?,
                  progress: @Sendable (Int, Int) -> Void) throws -> [VisualTextBlock] {
        try withFile(url) {
            var batch = VisualTextBatch()
            switch url.pathExtension.lowercased() {
            case "pdf":
                guard let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.allowsCopying else {
                    throw PipelineError.message("PDF 无法读取、已加密或不允许复制。")
                }
                guard pdf.pageCount <= 500 else { throw PipelineError.message("PDF 超过 500 页，请分卷导入。") }
                for index in 0..<pdf.pageCount {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        guard let page = pdf.page(at: index) else {
                            throw PipelineError.message("无法读取 PDF 第 \(index + 1) 页。")
                        }
                        let content = try VisualPDFText.content(selectable: page.string ?? "") {
                            let raster = try render(page)
                            return try lines(in: raster, preferred: preferred).map { $0.0 }
                        }
                        try batch.append(content, page: index + 1)
                    }
                    progress(index + 1, pdf.pageCount)
                }
            case "docx":
                let archive = try Archive(url: url, accessMode: .read)
                guard let body = try wordPart("word/document.xml", in: archive) else {
                    throw PipelineError.message("DOCX 缺少可读正文。")
                }
                let styles = try wordPart("word/styles.xml", in: archive)
                for paragraph in try VisualWordText.paragraphs(in: body, styles: styles) {
                    try Task.checkCancellation()
                    try batch.append(paragraph)
                }
            case "doc":
                throw PipelineError.message("请将旧版 Word 文件另存为 DOCX 或 PDF。")
            default:
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard data.count <= 4_000_000 else { throw PipelineError.message("文本过长，请拆分后导入。") }
                let text = try VisualTextBatch.readPlainText(data)
                for paragraph in text.components(separatedBy: "\n\n") {
                    try Task.checkCancellation()
                    try batch.append(paragraph)
                }
            }
            guard !batch.blocks.isEmpty else {
                throw PipelineError.message("文档里没有可读取的正文。图片型 Word 文件请先导出为 PDF。")
            }
            return batch.blocks
        }
    }

    private func render(_ page: PDFPage) throws -> CGImage {
        let failure = PipelineError.message("无法渲染 PDF 扫描页。")
        guard let ref = page.pageRef else { throw failure }
        let bounds = ref.getBoxRect(.cropBox)
        let rotated = abs(ref.rotationAngle % 180) == 90
        let width = rotated ? bounds.height : bounds.width
        let height = rotated ? bounds.width : bounds.height
        guard width > 0, height > 0, width.isFinite, height.isFinite else { throw failure }
        let longest = max(width, height)
        let w = max(1, Int(width / longest * 2_304))
        let h = max(1, Int(height / longest * 2_304))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure }
        let rect = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(rect)
        ctx.concatenate(ref.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(ref)
        guard let image = ctx.makeImage() else { throw failure }
        return image
    }

    private func wordPart(_ path: String, in archive: Archive) throws -> Data? {
        try Task.checkCancellation()
        guard let entry = archive[path] else { return nil }
        guard entry.type == .file, entry.uncompressedSize <= UInt64(VisualWordText.byteLimit) else {
            throw PipelineError.message("DOCX 正文或样式无法读取，或单项超过 12 MB。")
        }
        var result = Data()
        let checksum = try archive.extract(entry) { bytes in
            try Task.checkCancellation()
            guard bytes.count <= VisualWordText.byteLimit - result.count else {
                throw PipelineError.message("DOCX 正文或样式过大。")
            }
            result.append(bytes)
        }
        guard checksum == entry.checksum, UInt64(result.count) == entry.uncompressedSize else {
            throw PipelineError.message("DOCX 正文或样式校验失败。")
        }
        return result
    }

    func export(_ blocks: [VisualTextBlock], format: VisualExportFormat) throws -> Data {
        try Task.checkCancellation()
        let ready = blocks.filter { !$0.translated.isEmpty }
        guard !ready.isEmpty else { throw PipelineError.message("还没有译文可供导出。") }
        switch format {
        case .word: return try wordDocument(ready)
        case .text: return Data(VisualTextBatch.plainText(ready).utf8)
        case .pdf: return try pdfDocument(ready)
        }
    }

    private func wordDocument(_ blocks: [VisualTextBlock]) throws -> Data {
        let types = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """
        let relationships = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        let archive = try Archive(data: Data(), accessMode: .create)
        for (name, contents) in [("[Content_Types].xml", Data(types.utf8)), ("_rels/.rels", Data(relationships.utf8)),
                                 ("word/document.xml", VisualWordText.documentXML(for: blocks))] {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(contents.count), compressionMethod: .deflate) { offset, size in
                try Task.checkCancellation()
                let start = Int(offset)
                return contents.subdata(in: start..<min(start + size, contents.count))
            }
        }
        guard let data = archive.data else { throw PipelineError.message("生成 DOCX 失败。") }
        return data
    }

    private func pdfDocument(_ blocks: [VisualTextBlock]) throws -> Data {
        let failure = PipelineError.message("无法生成 PDF，请改用 Word 或纯文本导出。")
        let content = NSMutableAttributedString(string: "")
        let heading = CTFontCreateWithName("Helvetica-Bold" as CFString, 11, nil)
        let body = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let blue = CGColor(red: 0.09, green: 0.32, blue: 0.79, alpha: 1)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        for block in blocks {
            try Task.checkCancellation()
            content.append(NSAttributedString(string: block.label + "\n", attributes: [fontKey: heading, colorKey: blue]))
            content.append(NSAttributedString(string: block.original + "\n" + block.translated + "\n\n", attributes: [fontKey: body]))
        }
        var paper = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let data = CFDataCreateMutable(nil, 0), let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &paper, nil) else { throw failure }
        let setter = CTFramesetterCreateWithAttributedString(content as CFAttributedString)
        let path = CGPath(rect: paper.insetBy(dx: 40, dy: 42), transform: nil)
        var offset = 0
        while offset < content.length {
            try Task.checkCancellation()
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
            let length = CTFrameGetVisibleStringRange(frame).length
            guard length > 0 else { throw failure }
            context.beginPDFPage(nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
            offset += length
        }
        context.closePDF()
        return data as Data
    }
}
