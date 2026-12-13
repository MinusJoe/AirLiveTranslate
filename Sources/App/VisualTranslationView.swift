import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum VisualImportMode {
    case camera, liveCamera, photo, screenshot, document
    var title: String {
        switch self {
        case .camera: "拍照翻译"
        case .liveCamera: "实时相机"
        case .photo: "图片翻译"
        case .screenshot: "截图翻译"
        case .document: "文档翻译"
        }
    }
}

@MainActor
struct VisualTranslationView: View {
    @ObservedObject var workspace: TranslationWorkspace
    @ObservedObject private var listener: TranslationViewModel
    @EnvironmentObject private var services: MeetingModelPreferences
    private let mode: VisualImportMode
    private let externalURL: URL?
    @StateObject private var job = VisualTranslationJob()
    @State private var appeared = false
    @State private var showingFile = false
    @State private var showingPhotos = false
    @State private var showingCamera = false
    @State private var photo: PhotosPickerItem?
    @State private var cameraAuthorization: Task<Void, Never>?
    @State private var selecting = false
    @State private var selection: CGRect?
    @State private var showLabels = true
    @State private var selectedID: Int?
    @State private var edit: VisualTextBlock?

    init(workspace: TranslationWorkspace, mode: VisualImportMode, externalURL: URL? = nil) {
        self.workspace = workspace
        self.listener = workspace.listener
        self.mode = mode
        self.externalURL = externalURL
    }

    private var acceptedTypes: [UTType] {
        mode == .document ? [.pdf, .plainText, VisualExportFormat.word.type] : [.image]
    }

    var body: some View {
        if mode == .liveCamera {
            LiveCameraTranslationView(workspace: workspace)
        } else {
            importedContent
        }
    }

    private var importedContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    workspace.languageBar.disabled(job.busy || selecting)
                    if !job.busy && !selecting { languageMemory }
                    if let picture = job.picture {
                        picturePanel(picture, proxy: proxy).id("visual-source")
                    } else if !job.fileName.isEmpty {
                        Label(job.fileName, systemImage: "doc.text").lineLimit(2).font(.headline)
                        if job.isWordDocument, !job.complete, workspace.connection(for: .document) != nil {
                            Text("发送前请核对正文。外部模板或条件表格样式中的隐藏文字可能仍会出现。")
                                .font(.footnote).foregroundStyle(AudioTheme.secondary)
                        }
                    } else if !job.busy { importPanel }
                    if !job.notice.isEmpty {
                        Text(job.notice).font(.footnote).foregroundStyle(AudioTheme.secondary)
                        if job.missingPack {
                            NavigationLink("打开模型中心") { ModelCenterDestination() }
                        }
                    }
                    if !job.blocks.isEmpty {
                        HStack {
                            AudioSectionTitle(job.picture == nil ? "双语正文" : "识别结果")
                            Spacer()
                            Text("\(job.completed) / \(job.blocks.count)").monospacedDigit()
                                .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                            if job.complete { Image(airLive: .confirm).foregroundStyle(AudioTheme.accent) }
                        }
                        ForEach(job.blocks) { block in row(block, proxy: proxy) }
                    }
                }
                .padding(.horizontal, AudioTheme.pageInset).padding(.vertical, 14)
            }
            .scrollDisabled(selecting)
            .safeAreaInset(edge: .bottom) { controls }
        }
        .audioPage().navigationTitle(mode.title).navigationBarTitleDisplayMode(.inline)
        .toolbar { actions }
        .task {
            job.synchronize(with: workspace)
            guard !appeared else { return }
            appeared = true
            if let externalURL { importFile(externalURL) }
            else { chooseSource() }
        }
        .photosPicker(isPresented: $showingPhotos, selection: $photo, matching: mode == .screenshot ? .screenshots : .images)
        .onChange(of: photo) { _, next in
            guard let next else { return }
            photo = nil
            clearFocus()
            job.importPhoto(next, preferred: workspace.source)
        }
        .fileImporter(isPresented: $showingFile, allowedContentTypes: acceptedTypes) { result in
            switch result {
            case .success(let url): importFile(url)
            case .failure(let error): job.notice = error.localizedDescription
            }
        }
        .fullScreenCover(isPresented: $showingCamera) {
            VisualStillCamera { result in
                showingCamera = false
                switch result {
                case .success(let data):
                    clearFocus()
                    job.importPhoto(data: data, preferred: workspace.source)
                case .failure(let error):
                    if !(error is CancellationError) { job.notice = error.localizedDescription }
                }
            }.ignoresSafeArea()
        }
        .audioSheet(item: $edit) { block in
            VisualBlockEditor(block: block) { text in job.correct(id: block.id, text: text) }
        }
        .fileExporter(isPresented: $job.exporting, document: job.exportFile, contentType: job.exportFormat.type,
                      defaultFilename: (job.fileName.isEmpty ? "图片" : job.fileName) + "-双语") { result in
            job.exportFile = nil
            switch result {
            case .success: job.notice = "双语文档已导出。"
            case .failure(let error): job.notice = error.localizedDescription
            }
        }
        .onChange(of: workspace.source) { _, _ in job.synchronize(with: workspace) }
        .onChange(of: workspace.target) { _, _ in job.synchronize(with: workspace) }
        .onChange(of: services.catalog.profile(for: mode == .document ? .document : .image,
                                               localOnly: workspace.preferLocal)) { _, _ in
            job.synchronize(with: workspace)
        }
        .onChange(of: listener.canConfigure) { _, free in
            if !free {
                workspace.stopVoice()
                if showingCamera { showingCamera = false }
            }
        }
        .onDisappear {
            cameraAuthorization?.cancel()
            job.stop()
            workspace.stopVoice()
            workspace.resetContext()
        }
    }

    @ViewBuilder private var languageMemory: some View {
        if job.hasProgress {
            Text("更换语言、模型或风格后可重新翻译。本页暂存最近两组结果。")
                .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
        }
        if !job.previousDirections.isEmpty {
            AdaptiveRow {
                ForEach(job.previousDirections, id: \.self) { direction in
                    Button {
                        workspace.source = direction.source
                        workspace.target = direction.target
                        job.synchronize(with: workspace)
                    } label: {
                        Label(direction.title, systemImage: "arrow.uturn.backward").font(AudioTheme.meta)
                    }
                    .buttonStyle(.bordered).accessibilityLabel("恢复 " + direction.title)
                }
            }
        }
    }

    @ToolbarContentBuilder private var actions: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            TranslationToolMenu(workspace: workspace, tool: mode == .document ? .document : .image)
                .frame(maxWidth: 124)
                .disabled(job.busy || selecting || showingCamera)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if job.completed > 0 {
                    Section(job.complete ? "双语导出" : "导出已翻译的 \(job.completed) 段") {
                        ForEach(VisualExportFormat.allCases) { format in
                            Button(format.rawValue) { job.prepareExport(format) }
                        }
                        Button {
                            UIPasteboard.general.string = VisualTextBatch.plainText(job.blocks)
                            job.notice = "双语内容已复制。"
                        } label: { Label("复制双语内容", systemImage: "doc.on.doc") }
                    }
                }
                if job.picture != nil {
                    Button {
                        clearFocus()
                        job.recognize(area: job.area, preferred: workspace.source)
                    } label: { Label("重新识别", systemImage: "text.viewfinder") }
                }
                Section("重新导入") { pickers }
            } label: {
                Image(airLive: job.completed > 0 ? .exportFile : .more)
            }.disabled(job.busy || selecting).accessibilityLabel("导出与重新导入")
        }
    }

    @ViewBuilder private var pickers: some View {
        if mode != .document {
            Button { openCamera() } label: { Label("拍照", systemImage: "camera") }
            Button { showingPhotos = true } label: {
                Label(mode == .screenshot ? "选择截图" : "选择照片", systemImage: "photo.on.rectangle")
            }
        }
        Button { showingFile = true } label: {
            Label(mode == .document ? "选择文档" : "从文件选择图片", systemImage: "folder")
        }
    }

    private var importPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if mode == .document {
                Text("PDF · Word (.docx) · TXT").font(.headline)
                Text("扫描 PDF 会在本机识别，导出时按原文和译文重新排版。")
                    .font(.footnote).foregroundStyle(AudioTheme.secondary)
            }
            pickers
        }.buttonStyle(.bordered).captionCard()
    }

    @ViewBuilder private var controls: some View {
        if job.busy {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(job.step).font(.subheadline.weight(.medium))
                    ProgressView(value: job.progress).progressViewStyle(.linear)
                }
                Button("取消") { job.stop(); workspace.resetContext() }.buttonStyle(.bordered)
            }.padding(AudioTheme.cardInset).glassSurface(in: AudioTheme.cardShape, role: .panel).audioDock()
        } else if !selecting && !job.blocks.isEmpty && !job.complete {
            Button { job.translate(using: workspace) } label: {
                AudioActionLabel(title: job.hasProgress ? "继续翻译" : "开始翻译", symbol: .languages)
            }.buttonStyle(.plain).audioDock()
        }
    }

    private func picturePanel(_ image: CGImage, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(decorative: image, scale: 1).resizable().scaledToFit()
                .overlay {
                    VisualImageRegions(blocks: job.blocks, selecting: selecting, selection: $selection,
                                       showLabels: showLabels, selected: selectedID) { id in
                        selectedID = id
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 380)
            if selecting {
                Text("在图片上拖动框选文字").font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                HStack {
                    Button("取消") { clearFocus() }
                    Spacer()
                    Button("识别选区") {
                        guard let selection else { return }
                        job.recognize(area: selection, preferred: workspace.source)
                        clearFocus()
                    }.buttonStyle(.borderedProminent).disabled(selection == nil)
                }
            } else {
                HStack {
                    Button {
                        proxy.scrollTo("visual-source", anchor: .top)
                        selecting = true
                        selectedID = nil
                        selection = nil
                    } label: {
                        Label("框选", systemImage: "crop")
                    }
                    if job.area != VisualRegion.whole || job.blocks.isEmpty {
                        Button("识别整图") {
                            clearFocus()
                            job.recognize(area: VisualRegion.whole, preferred: workspace.source)
                        }
                    }
                    Spacer()
                    Button { showLabels.toggle() } label: {
                        Image(systemName: showLabels ? "eye" : "eye.slash").frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                    }.accessibilityLabel(showLabels ? "查看原图" : "显示译文与文字区域")
                }.disabled(job.busy)
            }
            if let selectedID, job.blocks.indices.contains(selectedID) {
                let block = job.blocks[selectedID]
                Text(block.translated.isEmpty ? block.original : block.translated)
                    .captionLine().textSelection(.enabled)
            }
        }.captionCard()
    }

    private func row(_ block: VisualTextBlock, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if block.box != nil {
                    Button {
                        showLabels = true
                        selectedID = block.id
                        proxy.scrollTo("visual-source", anchor: .top)
                    } label: { Label(block.label, systemImage: "scope").frame(minHeight: 40) }
                } else { Text(block.label).foregroundStyle(AudioTheme.secondary) }
                Spacer()
                blockMenu(block)
            }.font(AudioTheme.meta)
            Text(block.original).captionLine().foregroundStyle(block.translated.isEmpty ? AudioTheme.text : AudioTheme.secondary)
                .textSelection(.enabled)
            if !block.translated.isEmpty {
                Divider()
                Text(block.translated).captionLine().textSelection(.enabled)
            }
            ConversionReferenceRow(text: block.original)
        }.captionCard(emphasized: block.id == selectedID).id(block.id)
    }

    private func blockMenu(_ block: VisualTextBlock) -> some View {
        Menu {
            Button { edit = block } label: { Label("更正原文", systemImage: "pencil") }.disabled(job.busy)
            if !block.translated.isEmpty {
                Button {
                    UIPasteboard.general.string = block.translated
                } label: { Label("复制译文", systemImage: "doc.on.doc") }
                Button {
                    let source = workspace.source ?? workspace.detectLanguage(block.original)
                    if workspace.record(block.original, translated: block.translated,
                                        kind: block.box == nil ? .document : .image,
                                        detected: source, favorite: true) { job.notice = workspace.notice }
                    else { job.notice = workspace.notice }
                } label: { Label("收藏这段", systemImage: "star") }
                Button {
                    workspace.notice = ""
                    workspace.speak(block.translated, language: workspace.target)
                    job.notice = workspace.notice
                } label: { Label("朗读译文", systemImage: AirLiveSymbol.speaker.rawValue) }.disabled(!listener.canConfigure)
                Button { workspace.stopVoice() } label: { Label("停止朗读", systemImage: "stop.circle") }
            }
        } label: {
            Image(airLive: .sentenceDetails).font(.title3).frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
        }
        .accessibilityLabel("\(block.label)操作").disabled(selecting)
    }

    private func clearFocus() {
        workspace.stopVoice()
        selectedID = nil
        selection = nil
        selecting = false
    }

    private func chooseSource() {
        switch mode {
        case .liveCamera: break
        case .camera: openCamera()
        case .photo, .screenshot: showingPhotos = true
        case .document: showingFile = true
        }
    }

    private func importFile(_ url: URL) {
        clearFocus()
        if mode == .document { job.importDocument(url, preferred: workspace.source) }
        else { job.importPhoto(url: url, preferred: workspace.source) }
    }

    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            job.notice = "当前设备无法使用相机，可以从相册选择图片。"
            return
        }
        guard listener.canConfigure else {
            job.notice = "正在使用音频，可先选择相册里的图片。暂停收音后可拍照。"
            return
        }
        cameraAuthorization?.cancel()
        cameraAuthorization = Task { @MainActor in
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled, listener.canConfigure, !job.busy else { return }
            if granted { showingCamera = true }
            else { job.notice = "请在系统设置中允许 DuoWave 使用相机，或改从相册选择。" }
        }
    }
}

private struct VisualImageRegions: View {
    let blocks: [VisualTextBlock]
    let selecting: Bool
    @Binding var selection: CGRect?
    let showLabels: Bool
    let selected: Int?
    let onSelect: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            if selecting {
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 3).onChanged { value in
                        selection = VisualRegion.selection(from: value.startLocation, to: value.location, in: geo.size)
                    })
                if let selection {
                    let area = VisualRegion.scaled(selection, to: geo.size)
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: geo.size))
                        path.addRect(area)
                    }.fill(Color.black.opacity(0.42), style: FillStyle(eoFill: true)).allowsHitTesting(false)
                    Rectangle().stroke(Color.white, lineWidth: 2)
                        .frame(width: area.width, height: area.height)
                        .position(x: area.midX, y: area.midY).allowsHitTesting(false)
                }
            } else if showLabels {
                ForEach(blocks) { block in
                    if let box = block.box {
                        let area = VisualRegion.scaled(box, to: geo.size)
                        let active = block.id == selected
                        Button { onSelect(block.id) } label: {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(AudioTheme.button.opacity(active ? 0.28 : 0.08))
                                .overlay { RoundedRectangle(cornerRadius: 3).stroke(AudioTheme.button, lineWidth: active ? 2 : 0.8) }
                                .overlay { annotation(block, area: area, active: active) }
                        }
                        .buttonStyle(.plain).frame(width: max(2, area.width), height: max(2, area.height))
                        .position(x: area.midX, y: area.midY).accessibilityLabel(block.label + " " + block.original)
                    }
                }
            }
        }
    }

    /// Show a complete short translation directly on the image. For a small
    /// region, use its number rather than clipping words, prices or negations.
    @ViewBuilder private func annotation(_ block: VisualTextBlock, area: CGRect, active: Bool) -> some View {
        if area.width >= 12 && area.height >= 12 || active {
            ViewThatFits {
                if !block.translated.isEmpty {
                    Text(block.translated).font(.footnote.weight(.medium)).fixedSize()
                        .foregroundStyle(AudioTheme.text).padding(.horizontal, 3)
                        .background(AudioTheme.card, in: RoundedRectangle(cornerRadius: 3))
                }
                Text("\(block.id + 1)").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white).padding(.horizontal, 3)
                    .background(AudioTheme.button, in: Capsule())
            }
        }
    }
}

private struct VisualBlockEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    let save: (String) -> Void

    init(block: VisualTextBlock, save: @escaping (String) -> Void) {
        _text = State(initialValue: block.original)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text).padding(12)
                .navigationTitle("更正原文").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: AirLiveSymbol.close.rawValue) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存", systemImage: AirLiveSymbol.save.rawValue) { save(text); dismiss() }
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
    }
}

private struct VisualStillCamera: UIViewControllerRepresentable {
    let result: (Result<Data, Error>) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(result: result) }

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let result: (Result<Data, Error>) -> Void
        init(result: @escaping (Result<Data, Error>) -> Void) { self.result = result }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { result(.failure(CancellationError())) }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard let image = info[.originalImage] as? UIImage, let bytes = image.jpegData(compressionQuality: 0.94) else {
                result(.failure(PipelineError.message("照片读取失败，请重新拍摄。")))
                return
            }
            result(.success(bytes))
        }
    }
}
