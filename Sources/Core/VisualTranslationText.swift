import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif

/// All UI rectangles use the upright image's top-left as their origin. Vision
/// returns lower-left coordinates relative to the cropped bitmap it analyzed.
enum VisualRegion {
    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    static func selection(from a: CGPoint, to b: CGPoint, in size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0,
              [a.x, a.y, b.x, b.y, size.width, size.height].allSatisfy(\.isFinite) else { return nil }
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            .intersection(CGRect(origin: .zero, size: size))
        guard rect.width >= 8, rect.height >= 8 else { return nil }
        return CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
                      width: rect.width / size.width, height: rect.height / size.height)
    }

    static func scaled(_ box: CGRect, to size: CGSize) -> CGRect {
        CGRect(x: box.minX * size.width, y: box.minY * size.height,
               width: box.width * size.width, height: box.height * size.height)
    }

    static func imageBox(_ visionBox: CGRect, in crop: CGRect) -> CGRect {
        CGRect(x: crop.minX + visionBox.minX * crop.width, y: crop.minY + (1 - visionBox.maxY) * crop.height,
               width: visionBox.width * crop.width, height: visionBox.height * crop.height).intersection(crop)
    }
}

struct VisualTextBlock: Identifiable, Equatable, Sendable {
    let id: Int
    let page: Int?
    let box: CGRect?
    var original: String
    var translated: String = ""

    var label: String {
        if let page { return "第 \(page) 页 · \(id + 1)" }
        return box == nil ? "段落 \(id + 1)" : "区域 \(id + 1)"
    }
}

/// Scoped to one file or crop. No source images, provider credentials or
/// translated data are persisted by this cache.
struct VisualTranslationMemory: Sendable {
    struct Direction: Hashable, Sendable {
        let source: AppLanguage?
        let target: AppLanguage
        var title: String { (source?.localizedName ?? "自动") + " → " + target.localizedName }
    }
    typealias Partial = (id: Int, pieces: [String])
    struct Snapshot: Sendable {
        let direction: Direction
        var translated: [Int: String]
        var partial: Partial?
        var hasProgress: Bool { !translated.isEmpty || partial != nil }
    }
    private var stored: [Snapshot] = []
    var directions: [Direction] { stored.map(\.direction) }

    mutating func switchFrom(_ current: Direction, to next: Direction, blocks: [VisualTextBlock],
                             partial: Partial?) -> Snapshot? {
        // Fetch first so returning to the least-recent language cannot evict it.
        let recovered = stored.first { $0.direction == next }
        stored.removeAll { $0.direction == current || $0.direction == next }
        var translations = [Int: String]()
        for block in blocks where !block.translated.isEmpty {
            translations[block.id] = block.translated
        }
        let snapshot = Snapshot(direction: current, translated: translations, partial: partial)
        if snapshot.hasProgress {
            stored.insert(snapshot, at: 0)
            if stored.count > 2 { stored.removeLast() }
        }
        return recovered
    }

    mutating func invalidate(_ id: Int) {
        for index in stored.indices {
            stored[index].translated[id] = nil
            if stored[index].partial?.id == id { stored[index].partial = nil }
        }
        stored.removeAll { !$0.hasProgress }
    }
}

struct VisualTextBatch: Sendable {
    private(set) var blocks: [VisualTextBlock] = []
    private var bytes = 0

    mutating func append(_ text: String, page: Int? = nil, box: CGRect? = nil) throws {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        bytes += cleaned.utf8.count
        guard bytes <= 2_000_000 else {
            throw PipelineError.message("文档文字过多，请拆分成较小的文件再试。")
        }
        // Keep a pathological single-line TXT or PDF from creating a multi-MB
        // SwiftUI Text view. All parts retain the same source page number.
        let pieces = box == nil ? Self.chunks(cleaned, limit: 3_600) : [cleaned]
        guard blocks.count + pieces.count <= 4_000 else {
            throw PipelineError.message("文档段落过多，请拆分后导入。")
        }
        for piece in pieces {
            let line = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { blocks.append(VisualTextBlock(id: blocks.count, page: page, box: box, original: line)) }
        }
    }

    /// A long page is shown and saved as a single paragraph even when several
    /// service requests are needed. The returned pieces join back losslessly.
    static func chunks(_ text: String, limit: Int = 900) -> [String] {
        guard limit > 0 else { return [] }
        var result: [String] = []
        var start = text.startIndex
        while let ceiling = text.index(start, offsetBy: limit, limitedBy: text.endIndex), ceiling < text.endIndex {
            let mid = text.index(start, offsetBy: limit / 2)
            let range = mid..<ceiling
            let cut = text[range].lastIndex(where: { "\n。！？!?；;".contains($0) })
                ?? text[range].lastIndex(where: \.isWhitespace)
            let end = cut.map { text.index(after: $0) } ?? ceiling
            result.append(String(text[start..<end]))
            start = end
        }
        if start < text.endIndex { result.append(String(text[start...])) }
        return result
    }

    static func plainText(_ blocks: [VisualTextBlock]) -> String {
        blocks.filter { !$0.translated.isEmpty }.map {
            "\($0.label)\n\($0.original)\n\($0.translated)"
        }.joined(separator: "\n\n")
    }

    static func readPlainText(_ data: Data) throws -> String {
        let encoding: String.Encoding = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) ? .utf16 : .utf8
        guard let value = String(data: data, encoding: encoding), !value.utf8.contains(0) else {
            throw PipelineError.message("请将文本另存为 UTF-8 或带字节序标记的 UTF-16。")
        }
        return String(value.drop(while: { $0 == "\u{FEFF}" }))
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}

/// Reads just WordprocessingML's visible paragraph text. No relationship,
/// embedded image, template, hyperlink target or external XML entity is loaded.
final class VisualWordText: NSObject, XMLParserDelegate {
    private static let namespaces = Set(["http://schemas.openxmlformats.org/wordprocessingml/2006/main",
                                         "http://purl.oclc.org/ooxml/wordprocessingml/main"])
    static let byteLimit = 12 * 1024 * 1024
    private var paragraph = ""
    private var paragraphs: [String] = []
    private var reading = false
    private var excluded = 0
    private var depth = 0
    private var exhausted = false
    private var inBody = false

    static func paragraphs(in data: Data) throws -> [String] {
        guard data.count <= byteLimit else { throw PipelineError.message("Word 正文过大，请拆分后导入。") }
        let xml = try VisualTextBatch.readPlainText(data)
        guard !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else {
            throw PipelineError.message("文档包含不支持的 XML 声明。")
        }
        // Parse the original data to preserve its encoding declaration.
        let parser = XMLParser(data: data)
        let reader = VisualWordText()
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        let valid = parser.parse()
        try Task.checkCancellation()
        guard valid, parser.parserError == nil, reader.depth == 0, !reader.exhausted else {
            throw PipelineError.message("Word 正文损坏或结构过于复杂。")
        }
        return reader.paragraphs
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        depth += 1
        guard !Task.isCancelled, depth <= 128, paragraphs.count <= 4_000 else {
            exhausted = true
            parser.abortParsing()
            return
        }
        guard Self.namespaces.contains(namespaceURI ?? "") else { return }
        if name == "body" { inBody = true }
        if name == "del" || name == "moveFrom" { excluded += 1 }
        guard inBody, excluded == 0 else { return }
        switch name {
        case "t": reading = true
        case "tab": paragraph += "\t"
        case "br", "cr": paragraph += "\n"
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if reading && excluded == 0 { paragraph += string }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if reading && excluded == 0 { paragraph += String(decoding: data, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
        guard Self.namespaces.contains(namespaceURI ?? "") else { return }
        if name == "del" || name == "moveFrom" { excluded -= 1 }
        if name == "body" { inBody = false }
        if name == "t" { reading = false }
        if name == "p" && inBody && excluded == 0 {
            let line = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { paragraphs.append(line) }
            paragraph = ""
        }
    }

    static func documentXML(for blocks: [VisualTextBlock]) -> Data {
        func paragraph(_ value: String, bold: Bool = false) -> String {
            let safe = value.unicodeScalars.filter {
                $0.value == 9 || $0.value == 10 || $0.value == 13 || ($0.value >= 32 && $0.value != 0xFFFE && $0.value != 0xFFFF)
            }
            let text = String(safe)
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\n", with: "</w:t><w:br/><w:t xml:space=\"preserve\">")
                .replacingOccurrences(of: "\t", with: "</w:t><w:tab/><w:t xml:space=\"preserve\">")
            let style = bold ? "<w:rPr><w:b/><w:color w:val=\"1753C9\"/></w:rPr>" : ""
            return "<w:p><w:r>\(style)<w:t xml:space=\"preserve\">\(text)</w:t></w:r></w:p>"
        }
        var xml = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>"#
        for block in blocks where !block.translated.isEmpty {
            xml += paragraph(block.label, bold: true) + paragraph(block.original) + paragraph(block.translated)
        }
        return Data((xml + "</w:body></w:document>").utf8)
    }
}
