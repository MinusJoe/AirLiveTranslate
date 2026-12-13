import SwiftUI
import UniformTypeIdentifiers

extension VisualTranslationReader {
    /// Parse inside the existing local reader, avoiding cross-actor bitmaps.
    func itinerary(_ url: URL) throws -> TravelCard {
        let blocks: [VisualTextBlock]
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            let image = try picture(at: url)
            blocks = try recognize(image, crop: VisualRegion.whole, preferred: nil)
        } else {
            blocks = try document(at: url, preferred: nil) { _, _ in }
        }
        try Task.checkCancellation()
        return TravelCard.extract(from: blocks.lazy.map(\.original).joined(separator: "\n"))
    }
}

struct TravelCardView: View {
    @EnvironmentObject private var saveFeedback: SaveFeedback
    let destination: String
    let code: String
    @State private var draft = TravelCard()
    @State private var saved = TravelCard()
    @State private var loading = false
    @State private var choosing = false
    @State private var showCard = false
    @State private var confirmClear = false
    @State private var readable = false
    @State private var notice = ""
    @State private var job: Task<Void, Never>?
    @State private var token = UUID()
    @Environment(\.scenePhase) private var phase

    private var location: URL {
        let safeCode = TravelDestination.places.first { $0.id == code }?.id ?? "trip"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DuoWave/TravelCards", isDirectory: true)
            .appendingPathComponent(safeCode + ".json")
    }
    var body: some View {
        List {
            Section {
                Button { choosing = true } label: {
                    Label("导入机票或酒店订单", systemImage: "doc.badge.plus")
                }
                PasteButton(payloadType: String.self) { strings in
                    if let text = strings.first { merge(TravelCard.extract(from: text)) }
                }.accessibilityLabel("粘贴行程文字")
                if loading { ProgressView("正在本机提取") }
            } footer: {
                Text("支持 PDF、图片、DOCX 和 TXT。只填入空白字段，原始文件不会存入行程卡。保存前请核对，删掉不需要的个人信息。")
            }.disabled(loading).surfaceRow()
            Section {
                TextField("酒店名称", text: $draft.lodging, axis: .vertical)
                TextField("酒店地址", text: $draft.address, axis: .vertical)
                TextField("航班号", text: $draft.flight)
                TextField("入住日期和时间", text: $draft.checkIn)
                TextField("退房日期和时间", text: $draft.checkOut)
                if !draft.valid { Text("每项最多 180 字。").foregroundStyle(.secondary) }
            } header: { Text(destination) }.disabled(loading).surfaceRow()
            Section {
                Button("保存到本机", systemImage: AirLiveSymbol.save.rawValue) { save() }
                    .disabled(!readable || draft.isEmpty || !draft.valid || loading || draft == saved)
                Button("展示酒店地址") { showCard = true }
                    .disabled(loading || (draft.lodging.isEmpty && draft.address.isEmpty))
                if !saved.isEmpty { Button("删除本地行程卡", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) { confirmClear = true }.disabled(loading) }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("每个目的地保留一张卡。只在本机保存，不进入翻译记录或模型请求。")
            }.surfaceRow()
        }
        .audioList().navigationTitle("行程卡").navigationBarTitleDisplayMode(.inline)
        .task(id: code) { load() }
        .onDisappear { cancel() }
        .onChange(of: phase) { _, value in if value == .background { cancel(); showCard = false } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf, .image, .plainText, VisualExportFormat.word.type]) { result in
            do { extract(try result.get()) } catch { notice = "未导入文件。" }
        }
        .actionPrompt("删除行程卡？", isPresented: $confirmClear, message: "本机保存的行程将清空。",
                      action: "删除", icon: .trash, destructive: true) {
            do {
                try FileManager.default.removeItem(at: location)
                saved = TravelCard()
                draft = saved
                notice = "已删除。"
            } catch { notice = "删除失败，请稍后重试。" }
        }
        .audioSheet(isPresented: $showCard) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(verbatim: draft.lodging).font(.title.bold())
                        Text(verbatim: draft.address).font(.title2).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
                }.audioPage()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: AirLiveSymbol.confirm.rawValue) { showCard = false } } }
            }
        }
    }

    private func load() {
        do {
            let data = try Data(contentsOf: location)
            guard data.count <= 40_000 else { throw CocoaError(.fileReadCorruptFile) }
            let item = try JSONDecoder().decode(TravelCard.self, from: data)
            guard item.valid else { throw CocoaError(.fileReadCorruptFile) }
            saved = item; draft = item; readable = true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            saved = TravelCard(); draft = saved; readable = true
        } catch {
            readable = false
            notice = "无法读取原有行程卡，已禁用覆盖保存。请解锁后重新打开。"
        }
    }

    private func save() {
        guard readable, draft.valid, !draft.isEmpty else { return }
        do {
            var folder = location.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let data = try JSONEncoder().encode(draft)
            try data.write(to: location, options: [.atomic, .completeFileProtection])
            saved = draft
            notice = ""
            saveFeedback.show("行程卡已保存")
        } catch { notice = "保存失败，已保留原文件。" }
    }

    private func merge(_ incoming: TravelCard) {
        var count = 0
        for field in [\TravelCard.lodging, \TravelCard.address, \TravelCard.flight, \TravelCard.checkIn, \TravelCard.checkOut] {
            if draft[keyPath: field].isEmpty && !incoming[keyPath: field].isEmpty {
                draft[keyPath: field] = incoming[keyPath: field]
                count += 1
            }
        }
        notice = count == 0 ? "没有找到可补充的字段，请手动填写。" : "已提取 \(count) 项，核对后点保存。"
    }

    private func cancel() {
        token = UUID()
        job?.cancel()
        job = nil
        loading = false
    }

    private func extract(_ url: URL) {
        cancel()
        loading = true
        let id = token
        job = Task {
            defer { if token == id { job = nil; loading = false } }
            do {
                let result = try await VisualTranslationReader().itinerary(url)
                try Task.checkCancellation()
                if token == id { merge(result) }
            } catch {
                if token == id, !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }
}
