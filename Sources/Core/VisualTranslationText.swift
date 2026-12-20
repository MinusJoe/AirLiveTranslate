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
        var profile: TranslationProfile? = nil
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

/// A page number, header or watermark is not evidence that the scanned
/// body is selectable. Preserve the PDF's exact text, prices and punctuation
/// when supplementing a sparse page with locally recognized image lines.
enum VisualPDFText {
    static func content(selectable: String, recognize: () throws -> [String]) rethrows -> String {
        let text = selectable.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 160 || (text.count <= 600 && text.filter(\.isLetter).count <= 40) else { return text }
        let lines = try recognize().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !text.isEmpty else { return lines.joined(separator: "\n") }
        guard !lines.isEmpty else { return text }
        func key(_ line: String) -> String { line.filter { !$0.isWhitespace } }
        guard key(text) != key(lines.joined()) else { return text }
        var included = text.components(separatedBy: .newlines).map(key)
        var output = [text]
        for line in lines {
            let normalized = key(line)
            if let duplicate = included.firstIndex(of: normalized) { included.remove(at: duplicate) }
            else { output.append(line) }
        }
        return output.joined(separator: "\n")
    }
}

/// Extract the main document's text using its standard, package-local styles.
/// This is not a layout engine. It does not fetch linked templates or follow
/// external relationships. Conditional table layouts are not evaluated.
final class VisualWordText: NSObject, XMLParserDelegate {
    private static let namespaces = Set(["http://schemas.openxmlformats.org/wordprocessingml/2006/main",
                                         "http://purl.oclc.org/ooxml/wordprocessingml/main"])
    static let byteLimit = 12 * 1024 * 1024
    private var paragraph = ""
    private var paragraphs: [String] = []
    private var reading = false
    private var excluded = 0
    private var elements: [String] = []
    private var exhausted = false
    private var inBody = false

    private struct Visibility {
        var vanish: Bool?
        var webHidden: Bool?
        var hidden: Bool { vanish == true || webHidden == true }

        mutating func inherit(_ base: Visibility?) {
            if vanish == nil { vanish = base?.vanish }
            if webHidden == nil { webHidden = base?.webHidden }
        }

        mutating func set(_ property: String, _ value: String?) {
            // A bare <w:vanish/> is enabled. Only explicit off values make
            // text visible again, including overrides of a hidden style.
            let enabled = !["0", "false", "off"].contains(value?.lowercased() ?? "")
            if property == "vanish" { vanish = enabled }
            else if property == "webHidden" { webHidden = enabled }
        }
    }

    private struct Style {
        var base: String?
        var visibility = Visibility()
    }
    private var styleMode = false
    private var styleID: String?
    private var rules: [String: Style] = [:]
    private var resolved: [String: Visibility] = [:]
    private var defaults: [String: String] = [:]
    private var documentDefaults = Visibility()
    private var tables: [String?] = []
    private var paragraphStyles: [String?] = []
    private var runs: [Style] = []

    static func paragraphs(in data: Data, styles: Data? = nil) throws -> [String] {
        let reader = VisualWordText()
        if let styles {
            reader.styleMode = true
            try reader.parse(styles)
            try reader.resolveStyles()
            reader.styleMode = false
        }
        try reader.parse(data)
        return reader.paragraphs
    }

    private func parse(_ data: Data) throws {
        try Task.checkCancellation()
        guard data.count <= Self.byteLimit else { throw PipelineError.message("Word 正文或样式过大，请拆分后导入。") }
        let xml = try VisualTextBatch.readPlainText(data)
        guard !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else {
            throw PipelineError.message("文档包含不支持的 XML 声明。")
        }
        // Parse the original data to preserve its encoding declaration.
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        let valid = parser.parse()
        try Task.checkCancellation()
        guard valid, parser.parserError == nil, elements.isEmpty, !exhausted else {
            throw PipelineError.message("Word 正文或样式损坏，或结构过于复杂。")
        }
    }

    private func resolveStyles() throws {
        for id in rules.keys {
            try Task.checkCancellation()
            var visited = Set<String>()
            var cursor: String? = id
            var visibility = Visibility()
            while let current = cursor, let rule = rules[current] {
                guard visited.insert(current).inserted, visited.count <= 128 else {
                    throw PipelineError.message("Word 样式继承异常，请先转为 PDF。")
                }
                visibility.inherit(rule.visibility)
                cursor = rule.base
            }
            resolved[id] = visibility
        }
        rules.removeAll()
    }

    private func runHidden(_ run: Style) -> Bool {
        var visibility = run.visibility
        visibility.inherit((run.base ?? defaults["character"]).flatMap { resolved[$0] })
        visibility.inherit(((paragraphStyles.last ?? nil) ?? defaults["paragraph"]).flatMap { resolved[$0] })
        if !tables.isEmpty {
            visibility.inherit(((tables.last ?? nil) ?? defaults["table"]).flatMap { resolved[$0] })
        }
        visibility.inherit(documentDefaults)
        return visibility.hidden
    }

    private static func attribute(_ key: String, in attributes: [String: String]) -> String? {
        // XMLParser can supply qualified attribute names even with namespace
        // processing enabled. Do not assume the package uses the prefix "w".
        attributes[key] ?? attributes.first(where: { $0.key.hasSuffix(":" + key) })?.value
    }

    private func collectStyle(_ name: String, parent: String?, grandparent: String?,
                              attributes: [String: String], parser: XMLParser) {
        let value = Self.attribute("val", in: attributes)
        if name == "style", parent == "styles" {
            guard let id = Self.attribute("styleId", in: attributes), !id.isEmpty,
                  rules[id] == nil, rules.count < 4_096 else {
                exhausted = true
                parser.abortParsing()
                return
            }
            styleID = id
            rules[id] = Style()
            if let type = Self.attribute("type", in: attributes),
               let flag = Self.attribute("default", in: attributes), ["1", "true", "on"].contains(flag.lowercased()) {
                defaults[type] = id
            }
        } else if name == "basedOn", parent == "style", let styleID {
            rules[styleID]?.base = value
        } else if parent == "rPr", name == "vanish" || name == "webHidden" {
            if grandparent == "style", let styleID { rules[styleID]?.visibility.set(name, value) }
            if grandparent == "rPrDefault" { documentDefaults.set(name, value) }
        }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        let parent = elements.last
        let grandparent = elements.dropLast().last
        let word = Self.namespaces.contains(namespaceURI ?? "")
        elements.append(word ? name : "")
        guard !Task.isCancelled, elements.count <= 128, paragraphs.count <= 4_000,
              !styleMode || elements.count != 1 || (word && name == "styles") else {
            exhausted = true
            parser.abortParsing()
            return
        }
        guard word else { return }
        if styleMode {
            collectStyle(name, parent: parent, grandparent: grandparent, attributes: attributes, parser: parser)
            return
        }
        if name == "body" { inBody = true }
        if name == "del" || name == "moveFrom" { excluded += 1 }
        guard inBody, excluded == 0 else { return }
        switch name {
        case "tbl": tables.append(nil)
        case "p": paragraphStyles.append(nil)
        case "r": runs.append(Style())
        case "tblStyle" where parent == "tblPr" && grandparent == "tbl" && !tables.isEmpty:
            tables[tables.count - 1] = Self.attribute("val", in: attributes)
        case "pStyle" where parent == "pPr" && grandparent == "p" && !paragraphStyles.isEmpty:
            paragraphStyles[paragraphStyles.count - 1] = Self.attribute("val", in: attributes)
        case "rStyle" where parent == "rPr" && grandparent == "r" && !runs.isEmpty:
            runs[runs.count - 1].base = Self.attribute("val", in: attributes)
        case "vanish", "webHidden":
            if parent == "rPr", grandparent == "r", !runs.isEmpty {
                runs[runs.count - 1].visibility.set(name, Self.attribute("val", in: attributes))
            }
        case "t", "tab", "br", "cr":
            guard parent == "r", !runs.isEmpty, !runs.contains(where: runHidden) else { return }
            if name == "t" { reading = true }
            else { paragraph += name == "tab" ? "\t" : "\n" }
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
        _ = elements.popLast()
        guard Self.namespaces.contains(namespaceURI ?? "") else { return }
        if styleMode {
            if name == "style" { styleID = nil }
            return
        }
        if name == "del" || name == "moveFrom" { excluded -= 1; return }
        guard excluded == 0 else { return }
        if name == "body" { inBody = false }
        if name == "t" { reading = false }
        if name == "r" { _ = runs.popLast() }
        if name == "tbl" { _ = tables.popLast() }
        if name == "p" && inBody {
            _ = paragraphStyles.popLast()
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
