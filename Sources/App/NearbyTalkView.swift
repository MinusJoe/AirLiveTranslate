import SwiftUI
import VisionKit
import AVFoundation
import CoreImage

struct NearbyTalkView: View {
    @ObservedObject var listener: TranslationViewModel
    @StateObject private var link = NearbyTalk()
    @StateObject private var voice = NearbyDictation()
    @State private var choice: AppLanguage?
    @State private var camera: DataScannerViewController?
    @State private var openingCamera: Task<Void, Never>?
    @State private var notice = ""
    @Environment(\.scenePhase) private var phase
    private var language: AppLanguage { choice ?? listener.homeLanguage }

    var body: some View {
        ScrollViewReader { proxy in
            content.onChange(of: link.lines.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private var content: some View {
        List {
            if link.connected {
                Section {
                    LabeledContent("已连接", value: language.localizedName + " ↔ " + (link.partner?.localizedName ?? ""))
                    Button("断开并清空", systemImage: "xmark.circle", role: .destructive) { disconnect() }
                }.surfaceRow()
                if link.lines.isEmpty {
                    ContentUnavailableView("开始交流", systemImage: "bubble.left.and.bubble.right",
                                           description: Text("说话或打字，核对后点发送。")).surfaceRow()
                }
                ForEach(link.lines) { line in
                    VStack(alignment: line.mine ? .trailing : .leading, spacing: 6) {
                        Text(verbatim: line.text).font(.subheadline)
                        if !line.mine && line.language != language {
                            if !line.issue.isEmpty {
                                Text(line.issue).font(.footnote).foregroundStyle(.secondary)
                            } else if line.translation.isEmpty { ProgressView() }
                            else { Text(verbatim: line.translation).font(.subheadline).foregroundStyle(AudioTheme.accent) }
                        }
                    }.frame(maxWidth: .infinity, alignment: line.mine ? .trailing : .leading)
                        .textSelection(.enabled)
                        .listRowInsets(EdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18))
                        .surfaceRow().id(line.id)
                }
            } else if let camera {
                PairScanner(camera: camera, accept: { value in
                    closeCamera()
                    link.start(language: language, scan: value)
                }, failed: { closeCamera(); notice = "无法扫描，请重新打开相机。" })
                .frame(height: 330).clipShape(RoundedRectangle(cornerRadius: 18)).surfaceRow()
                Button("取消扫描") { closeCamera() }.surfaceRow()
            } else if link.pairing {
                Section {
                    if let code = link.qr, let bitmap = makeQR(code) {
                        Image(uiImage: bitmap).interpolation(.none).resizable().scaledToFit()
                            .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 16))
                            .frame(maxWidth: 270).frame(maxWidth: .infinity)
                            .accessibilityLabel("双机对话配对码")
                        Text("让对方用 VoxTranslate 扫码 · 90 秒内有效").font(.footnote)
                    } else { ProgressView("正在连接") }
                    Button("取消配对") { disconnect() }
                }.surfaceRow()
            } else {
                Section {
                    NavigationLink {
                        LanguageChooser(title: "我的语言", languages: AppLanguage.allCases, selected: language) { choice = $0 }
                    } label: { LabeledContent("我的语言", value: language.localizedName) }
                    Button("显示配对码", systemImage: "qrcode") { notice = ""; choice = language; link.start(language: language) }
                    Button("扫描对方的码", systemImage: "qrcode.viewfinder") { scan() }
                } footer: {
                    Text("两台 iPhone 分别选择自己的语言，允许本地网络访问。仅发送文字，使用本机翻译。离开页面或退到后台会断开并清空。")
                }.surfaceRow().disabled(openingCamera != nil)
            }
            if !notice.isEmpty || !link.error.isEmpty {
                Text(notice.isEmpty ? link.error : notice).font(.footnote).surfaceRow()
            }
        }.audioList().navigationTitle("双机对话").navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                if link.connected {
                    composer.anchorPreference(key: AssistantDockKey.self, value: .bounds) { [$0] }
                }
            }
            .onChange(of: link.connected) { if !link.connected { clearVoice() } }
            .onChange(of: phase) { if phase == .background { disconnect() } }
            .onDisappear { disconnect() }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if !voice.issue.isEmpty { Text(voice.issue).font(.footnote) }
            if voice.draft.count > 600 { Text("每次最多发送 600 字").font(.footnote) }
            HStack {
                switch voice.state {
                case .idle:
                    Button { voice.start(listener: listener, language: language) } label: {
                        Image(systemName: "mic").frame(width: 44, height: 44)
                    }.accessibilityLabel("语音输入")
                case .listening:
                    Button { voice.finish() } label: {
                        Image(systemName: "stop.circle.fill").foregroundStyle(.red).frame(width: 44, height: 44)
                    }.accessibilityLabel("结束收音")
                case .preparing, .finishing:
                    Button("取消") { voice.stop() }
                }
                TextField(voice.state == .listening ? "正在听…" : "输入文字", text: $voice.draft, axis: .vertical)
                    .lineLimit(1...4).disabled(voice.state != .idle)
                Button {
                    if link.send(voice.draft) { clearVoice() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2).frame(width: 44, height: 44)
                }.disabled(voice.state != .idle || voice.draft.count > 600 ||
                           voice.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("发送文字")
            }
        }.padding(10).glassEffect(.regular, in: .rect(cornerRadius: 24)).padding(.horizontal).padding(.bottom, 8)
    }

    private func makeQR(_ code: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(code.utf8), forKey: "inputMessage")
        guard let image = filter.outputImage,
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func scan() {
        notice = ""
        choice = language
        openingCamera = Task {
            defer { if !Task.isCancelled { openingCamera = nil } }
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            guard allowed, DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
                notice = "相机不可用，请检查权限或让对方扫码。"; return
            }
            camera = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                               recognizesMultipleItems: false)
        }
    }

    private func closeCamera() {
        openingCamera?.cancel(); openingCamera = nil
        camera?.delegate = nil; camera?.stopScanning(); camera = nil
    }
    private func clearVoice() { voice.stop(); voice.draft = "" }
    private func disconnect() { closeCamera(); clearVoice(); link.stop() }
}

private struct PairScanner: UIViewControllerRepresentable {
    let camera: DataScannerViewController
    let accept: (String) -> Void
    let failed: () -> Void
    func makeCoordinator() -> Handler { Handler(self) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        camera.delegate = context.coordinator
        Task { @MainActor [weak camera] in
            guard let camera, camera.delegate != nil else { return }
            do { try camera.startScanning() } catch { failed() }
        }
        return camera
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Handler) {
        controller.delegate = nil
        controller.stopScanning()
    }

    @MainActor
    final class Handler: NSObject, DataScannerViewControllerDelegate {
        let scanner: PairScanner
        var done = false
        init(_ scanner: PairScanner) { self.scanner = scanner }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                guard !done, case .barcode(let barcode) = item, let code = barcode.payloadStringValue,
                      PairChannel(joining: code) != nil else { continue }
                done = true
                scanner.accept(code)
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            if !done { done = true; scanner.failed() }
        }
    }
}
