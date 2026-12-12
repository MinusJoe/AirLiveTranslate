import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import AirPodsTranslator

final class VisualTranslationTests: XCTestCase {
    func testChangingDirectionAndCancellingRestoresPriorResultsAndProgress() throws {
        var memory = VisualTranslationMemory()
        let chinese = VisualTranslationMemory.Direction(source: nil, target: .chinese)
        let japanese = VisualTranslationMemory.Direction(source: .english, target: .japanese)
        let korean = VisualTranslationMemory.Direction(source: .english, target: .korean)
        let english = VisualTranslationMemory.Direction(source: .chinese, target: .english)
        let saved = VisualTextBlock(id: 0, page: 1, box: nil, original: "Hello", translated: "您好")
        let pending = VisualTextBlock(id: 1, page: 2, box: nil, original: "Welcome")
        XCTAssertNil(memory.switchFrom(chinese, to: japanese, blocks: [saved, pending], partial: (1, ["欢迎"])))
        XCTAssertNil(memory.switchFrom(japanese, to: korean, blocks: [pending], partial: nil))
        XCTAssertEqual(memory.directions, [chinese])
        var translated = saved
        translated.translated = "안녕하세요"
        XCTAssertNil(memory.switchFrom(korean, to: english, blocks: [translated], partial: nil))
        XCTAssertEqual(memory.directions, [korean, chinese])
        let restored = try XCTUnwrap(memory.switchFrom(english, to: chinese, blocks: [saved], partial: nil))
        XCTAssertEqual(restored.translated, [0: "您好"])
        XCTAssertEqual(restored.partial?.id, 1)
        XCTAssertEqual(restored.partial?.pieces, ["欢迎"])
        XCTAssertEqual(memory.directions, [english, korean])
    }

    func testEditedRegionNeverRestoresItsStaleTranslation() throws {
        var memory = VisualTranslationMemory()
        let a = VisualTranslationMemory.Direction(source: .english, target: .chinese)
        let b = VisualTranslationMemory.Direction(source: nil, target: .chinese)
        let first = VisualTextBlock(id: 0, page: nil, box: nil, original: "Room 1", translated: "1 号房")
        let second = VisualTextBlock(id: 1, page: nil, box: nil, original: "Room 2", translated: "2 号房")
        _ = memory.switchFrom(a, to: b, blocks: [first, second], partial: (2, ["房间"]))
        memory.invalidate(0)
        memory.invalidate(2)
        let restored = try XCTUnwrap(memory.switchFrom(b, to: a, blocks: [], partial: nil))
        XCTAssertEqual(restored.translated, [1: second.translated])
        XCTAssertNil(restored.partial)
    }

    func testSelectionClampsReverseDragAndRejectsAccidentalTap() {
        let size = CGSize(width: 400, height: 300)
        let area = VisualRegion.selection(from: CGPoint(x: 530, y: 270), to: CGPoint(x: -50, y: 120), in: size)
        XCTAssertEqual(area, CGRect(x: 0, y: 0.4, width: 1, height: 0.5))
        XCTAssertNil(VisualRegion.selection(from: .zero, to: CGPoint(x: 3, y: 4), in: size))
        XCTAssertNil(VisualRegion.selection(from: .zero, to: CGPoint(x: 50, y: 50), in: .zero))
        XCTAssertNil(VisualRegion.selection(from: .zero, to: CGPoint(x: CGFloat.nan, y: 50), in: size))
    }

    func testVisionCropOriginIsFlippedExactlyOnce() {
        let crop = CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75)
        let top = VisualRegion.imageBox(CGRect(x: 0.5, y: 0.75, width: 0.5, height: 0.25), in: crop)
        XCTAssertEqual(top, CGRect(x: 0.5, y: 0.125, width: 0.25, height: 0.1875))
        XCTAssertEqual(VisualRegion.scaled(top, to: CGSize(width: 800, height: 480)),
                       CGRect(x: 400, y: 60, width: 200, height: 90))
    }

    func testLongPagesPreserveCharactersAndKeepServiceRequestsBounded() {
        let input = String(repeating: "A room for two, $12.50. 房费包含早餐吗？ 👨‍👩‍👧‍👦\n다음 페이지。", count: 160)
        let chunks = VisualTextBatch.chunks(input)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { !$0.isEmpty && $0.count <= 900 })
        XCTAssertEqual(chunks.joined(), input)
        XCTAssertEqual(VisualTextBatch.chunks("你好🌏", limit: 1), ["你", "好", "🌏"])
        XCTAssertEqual(VisualTextBatch.chunks("", limit: 100), [])
    }

    func testFileLimitsRejectOversizeAndDoNotSilentlyTruncate() throws {
        var batch = VisualTextBatch()
        try batch.append("     ", page: 1)
        try batch.append("中文", page: 3)
        XCTAssertThrowsError(try batch.append(String(repeating: "a", count: 2_000_000)))
        XCTAssertEqual(batch.blocks.map(\.page), [3])
        XCTAssertEqual(batch.blocks.map(\.id), [0])
    }

    func testReadPlainTextHandlesBOMAndCRLF() throws {
        let utf8 = Data([0xef, 0xbb, 0xbf]) + Data("line 1\r\nline 2".utf8)
        XCTAssertEqual(try VisualTextBatch.readPlainText(utf8), "line 1\nline 2")
        let utf16 = Data([0xff, 0xfe, 0x41, 0, 0x42, 0])
        XCTAssertEqual(try VisualTextBatch.readPlainText(utf16), "AB")
        XCTAssertThrowsError(try VisualTextBatch.readPlainText(Data([0x61, 0, 0x61])))
    }

    func testWordReaderIgnoresDeletedTextAndFieldInstructions() throws {
        let xml = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:body><w:p><w:r><w:t>Book</w:t><w:tab/><w:t>A &amp; B</w:t></w:r>
        <w:del><w:r><w:t>removed</w:t></w:r></w:del>
        <w:r><w:instrText>FIELD</w:instrText><w:br/><w:t>€50</w:t></w:r></w:p>
        <w:tbl><w:tr><w:tc><w:p><w:r><w:t>下一行</w:t></w:r></w:p></w:tc></w:tr></w:tbl></w:body></w:document>
        """
        XCTAssertEqual(try VisualWordText.paragraphs(in: Data(xml.utf8)), ["Book\tA & B\n€50", "下一行"])
        XCTAssertThrowsError(try VisualWordText.paragraphs(in: Data(("<!DOCTYPE w:document>" + xml).utf8)))
        XCTAssertThrowsError(try VisualWordText.paragraphs(in: Data("<broken>".utf8)))
    }

    func testWordReaderExcludesHiddenRunsBeforeTranslationAndPreservesExplicitOff() throws {
        let xml = """
        <d:document xmlns:d="http://purl.oclc.org/ooxml/wordprocessingml/main">
        <d:body><d:p>
        <d:r><d:t>Show</d:t></d:r>
        <d:r><d:rPr><d:vanish/></d:rPr><d:br/><d:t>private</d:t></d:r>
        <d:r><d:rPr><d:webHidden d:val="true"/></d:rPr><d:t><![CDATA[secret]]></d:t></d:r>
        <d:r><d:rPr><d:vanish d:val="1"/></d:rPr><d:tab/><d:t>hidden</d:t></d:r>
        <d:r><d:rPr><d:vanish d:val="false"/></d:rPr><d:t>A</d:t></d:r>
        <d:r><d:rPr><d:vanish d:val="0"/></d:rPr><d:t>B</d:t></d:r>
        <d:r><d:rPr><d:vanish d:val="off"/></d:rPr><d:t>C</d:t></d:r>
        </d:p></d:body></d:document>
        """
        XCTAssertEqual(try VisualWordText.paragraphs(in: Data(xml.utf8)), ["ShowABC"])
    }

    func testWordReaderHonorsInheritedParagraphCharacterAndTableStyles() throws {
        let styles = """
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:style w:type="character" w:styleId="Child"><w:basedOn w:val="Private"/></w:style>
        <w:style w:type="character" w:styleId="Private"><w:rPr><w:vanish/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="HiddenP"><w:rPr><w:vanish/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Notes"><w:basedOn w:val="HiddenP"/></w:style>
        <w:style w:type="table" w:styleId="Staff"><w:rPr><w:vanish/></w:rPr></w:style>
        </w:styles>
        """
        let xml = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:body>
        <w:p><w:r><w:t>Menu</w:t></w:r><w:r><w:rPr><w:rStyle w:val="Child"/></w:rPr><w:t>private</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Notes"/></w:pPr><w:r><w:t>internal</w:t></w:r>
        <w:r><w:rPr><w:vanish w:val="false"/></w:rPr><w:t>Visible</w:t></w:r></w:p>
        <w:tbl><w:tblPr><w:tblStyle w:val="Staff"/></w:tblPr>
        <w:tr><w:tc><w:p><w:r><w:t>staff only</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        <w:p><w:r><w:t>End</w:t></w:r></w:p>
        </w:body></w:document>
        """
        let body = Data(xml.utf8)
        XCTAssertEqual(try VisualWordText.paragraphs(in: body, styles: Data(styles.utf8)), ["Menu", "Visible", "End"])
        let cycle = styles.replacingOccurrences(of: "<w:basedOn w:val=\"Private\"/>", with: "<w:basedOn w:val=\"Child\"/>")
        for invalid in [cycle, "<broken/>", "<!DOCTYPE w:styles>" + styles] {
            XCTAssertThrowsError(try VisualWordText.paragraphs(in: body, styles: Data(invalid.utf8)))
        }
    }

    func testDocumentDefaultAndDefaultStyleCanHideEntireDocument() throws {
        let namespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let xml = """
        <w:document xmlns:w="\(namespace)"><w:body><w:p><w:r><w:t>private</w:t></w:r></w:p></w:body></w:document>
        """
        let defaults = [
            "<w:docDefaults><w:rPrDefault><w:rPr><w:vanish/></w:rPr></w:rPrDefault></w:docDefaults>",
            "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:rPr><w:vanish/></w:rPr></w:style>"
        ]
        for rule in defaults {
            let styles = "<w:styles xmlns:w=\"\(namespace)\">\(rule)</w:styles>"
            XCTAssertEqual(try VisualWordText.paragraphs(in: Data(xml.utf8), styles: Data(styles.utf8)), [])
        }
    }

    func testSparsePDFTextDoesNotSuppressOCRAndRemovesOnlyTheMatchingHeader() {
        XCTAssertEqual(VisualPDFText.content(selectable: "1") { ["Double room", "€90", "1"] }, "1\nDouble room\n€90")
        XCTAssertEqual(VisualPDFText.content(selectable: "Hotel A\nPage 2") {
            ["Hotel  A", "Check in after 2", "Page 2"]
        }, "Hotel A\nPage 2\nCheck in after 2")
        XCTAssertEqual(VisualPDFText.content(selectable: "$10") { ["$100", "$10", "$10"] }, "$10\n$100\n$10")
        XCTAssertEqual(VisualPDFText.content(selectable: "") { ["A", "B"] }, "A\nB")
        XCTAssertEqual(VisualPDFText.content(selectable: "AB CD") { ["AB", "CD"] }, "AB CD")
        XCTAssertEqual(VisualPDFText.content(selectable: "Hello") { [] }, "Hello")
        let dense = String(repeating: "Readable text. ", count: 80).trimmingCharacters(in: .whitespaces)
        XCTAssertEqual(VisualPDFText.content(selectable: dense) { XCTFail("Unexpected raster pass"); return [] }, dense)
    }

    func testExportUsesOnlyCompletedBlocksAndEscapesWordContent() throws {
        let block = VisualTextBlock(id: 1, page: 3, box: nil, original: "A < B & C", translated: "原文\t保留\n換行")
        let pending = VisualTextBlock(id: 2, page: 4, box: nil, original: "unfinished")
        let xml = VisualWordText.documentXML(for: [block, pending])
        XCTAssertEqual(try VisualWordText.paragraphs(in: xml), [block.label, block.original, block.translated])
        XCTAssertFalse(VisualTextBatch.plainText([block, pending]).contains(pending.original))
    }

    #if os(iOS)
    func testExportedPDFAndDOCXMayBeImportedAgain() async throws {
        let reader = VisualTranslationReader()
        let block = VisualTextBlock(id: 0, page: nil, box: nil, original: "Hello", translated: "您好")
        for (type, ext) in [(VisualExportFormat.word, "docx"), (.pdf, "pdf"), (.text, "txt")] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            defer { try? FileManager.default.removeItem(at: url) }
            let data = try await reader.export([block], format: type)
            try data.write(to: url)
            let items = try await reader.document(at: url, preferred: nil) { _, _ in }
            let text = items.map(\.original).joined(separator: "\n")
            XCTAssertTrue(text.contains(block.original))
            XCTAssertTrue(text.contains(block.translated))
        }
    }
    #endif
}
