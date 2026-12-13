import AVFoundation
import SwiftUI
import UIKit
import VisionKit

@MainActor
struct LiveCameraTranslationView: View {
    @ObservedObject var workspace: TranslationWorkspace
    @ObservedObject private var listener: TranslationViewModel
    @ObservedObject private var services: MeetingModelPreferences
    @Environment(\.scenePhase) private var scene
    @Environment(\.openURL) private var openURL
    @StateObject private var camera = LiveCameraTranslator()

    init(workspace: TranslationWorkspace) {
        self.workspace = workspace
        listener = workspace.listener
        services = workspace.listener.modelPreferences
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    workspace.languageBar.disabled(camera.busy)
                    viewfinder.frame(maxWidth: .infinity)
                        .frame(height: min(390, max(200, geometry.size.height * 0.46)))
                        .clipShape(AudioTheme.cardShape)
                    if !listener.canConfigure {
                        Label("请先暂停听译或播放，再使用相机。", systemImage: AirLiveSymbol.listen.rawValue)
                            .font(.footnote).foregroundStyle(AudioTheme.secondary)
                    } else if !camera.notice.isEmpty {
                        Text(camera.notice).font(.footnote).foregroundStyle(AudioTheme.secondary)
                        if camera.needsSettings {
                            Button("打开系统设置") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }.buttonStyle(.bordered)
                        }
                        if camera.needsLanguagePack {
                            NavigationLink("打开模型中心") { ModelCenterDestination() }
                        }
                    }
                    reading
                }
                .padding(.horizontal, AudioTheme.pageInset).padding(.vertical, 12)
            }
        }
        .audioPage()
        .navigationTitle("实时相机").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                TranslationToolMenu(workspace: workspace, tool: .liveCamera)
                    .frame(maxWidth: 138).disabled(camera.busy)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                if camera.busy { camera.stop(keepTranslation: true) }
                else if listener.canConfigure && scene == .active {
                    workspace.stopVoice()
                    camera.requestCamera(profile: workspace.profile(for: .liveCamera))
                }
            } label: {
                AudioActionLabel(title: camera.action, symbol: camera.running ? .pause : camera.busy ? .close : .viewfinder)
            }
            .buttonStyle(.plain).audioDock()
            .disabled(!camera.busy && (!listener.canConfigure || scene != .active))
        }
        // The system permission sheet may briefly make the scene inactive.
        // Only an explicit start request may continue when that sheet closes.
        .onChange(of: camera.ready && scene == .active) { _, ready in
            if ready { camera.authorize(in: workspace) }
        }
        .onChange(of: scene) { _, next in
            if next == .background || (next == .inactive && !camera.requestingPermission) { camera.stop() }
        }
        .onChange(of: listener.canConfigure) { _, free in if !free { camera.stop() } }
        .onChange(of: workspace.source) { _, _ in camera.stop() }
        .onChange(of: workspace.target) { _, _ in camera.stop() }
        .onChange(of: services.catalog.profile(for: .liveCamera, localOnly: workspace.preferLocal)) { _, _ in camera.stop() }
        .onDisappear { camera.stop() }
    }

    @ViewBuilder private var viewfinder: some View {
        if let scanner = camera.scanner {
            CameraPreview(scanner: scanner)
                .id(ObjectIdentifier(scanner))
                .task { await camera.scan(scanner, in: workspace) }
                .accessibilityLabel("相机取景。对准文字，或轻点要翻译的位置。")
        } else {
            VStack(spacing: 12) {
                if camera.busy { ProgressView() }
                else {
                    Image(systemName: camera.paused ? "pause.circle" : "text.viewfinder")
                        .font(.system(size: 38, weight: .light)).foregroundStyle(AudioTheme.accent)
                }
                Text(camera.paused ? "相机已暂停" : "将文字对准画面中央")
                    .font(.subheadline.weight(.semibold))
                if let remote = workspace.connection(for: .liveCamera) {
                    Text("开始后，高亮文字将发送到 \((try? remote.endpoint().host) ?? remote.model)，画面留在本机。")
                        .font(.footnote).foregroundStyle(AudioTheme.secondary)
                } else {
                    Text("本机识别与翻译").font(.footnote).foregroundStyle(AudioTheme.secondary)
                }
            }
            .multilineTextAlignment(.center).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AudioTheme.card)
        }
    }

    @ViewBuilder private var reading: some View {
        switch camera.display {
        case .searching:
            if camera.running {
                Label("对准或轻点文字，保持画面稳定", systemImage: "scope")
                    .font(.footnote).foregroundStyle(AudioTheme.secondary)
            }
        case .oversized:
            Text("文字太多，请靠近或放大一小段。").font(.footnote)
        case .reading(let text):
            VStack(alignment: .leading, spacing: 10) {
                Text(text).captionLine().foregroundStyle(AudioTheme.secondary)
                if !camera.draft.isEmpty {
                    Divider()
                    Text(camera.draft).captionLine()
                }
                ProgressView("正在翻译").controlSize(.small).font(.footnote)
            }.captionCard()
        case .result(let original, let translated):
            VStack(alignment: .leading, spacing: 8) {
                Text(original).captionLine().foregroundStyle(AudioTheme.secondary).textSelection(.enabled)
                if let translated, translated != original {
                    Divider()
                    Text(translated).captionLine().textSelection(.enabled)
                } else if translated == nil {
                    Text("语种未确定，请暂停后选择原文语言。").font(.footnote)
                }
                ConversionReferenceRow(text: original)
            }.captionCard(emphasized: true)
        }
    }
}

@MainActor
private struct CameraPreview: UIViewControllerRepresentable {
    let scanner: DataScannerViewController
    func makeUIViewController(context: Context) -> DataScannerViewController { scanner }
    func updateUIViewController(_ viewController: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ viewController: DataScannerViewController, coordinator: ()) {
        viewController.delegate = nil
        viewController.stopScanning()
    }
}

/// The scanner owns its camera feed. Its text delegate is the only input to
/// the translation session. No video frames, audio or photos are requested.
@MainActor
private final class LiveCameraTranslator: NSObject, ObservableObject, DataScannerViewControllerDelegate {
    private enum Phase { case idle, permission, ready, authorizing, scanning, paused }
    @Published private var phase: Phase = .idle
    @Published private(set) var scanner: DataScannerViewController?
    @Published private(set) var display: LiveCameraRecognition.Display = .searching
    @Published private(set) var draft = ""
    @Published private(set) var notice = ""
    @Published private(set) var needsSettings = false
    @Published private(set) var needsLanguagePack = false
    private var recognition = LiveCameraRecognition()
    private var generation = UUID()
    private var setup: Task<Void, Never>?
    private var translating: Task<Void, Never>?
    private var pool: TextTranslationPool?
    private var profile: TranslationProfile?
    private var lastText: String?

    var busy: Bool { phase != .idle && phase != .paused }
    var requestingPermission: Bool { phase == .permission || phase == .ready }
    var ready: Bool { phase == .ready }
    var running: Bool { phase == .scanning }
    var paused: Bool { phase == .paused }
    var action: String { running ? "暂停翻译" : busy ? "取消" : paused ? "继续翻译" : "开始翻译" }

    func requestCamera(profile: TranslationProfile) {
        guard !busy else { return }
        stop()
        self.profile = profile
        guard DataScannerViewController.isSupported else {
            notice = "此设备不支持实时识别，请使用拍照或图片翻译。"
            return
        }
        phase = .permission
        let id = generation
        setup = Task { [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard let self, id == generation, !Task.isCancelled else { return }
            setup = nil
            if allowed { phase = .ready }
            else {
                stop()
                needsSettings = AVCaptureDevice.authorizationStatus(for: .video) == .denied
                notice = needsSettings ? "请在系统设置中允许使用相机。" : "相机访问受限，请使用图片翻译。"
            }
        }
    }

    func authorize(in workspace: TranslationWorkspace) {
        guard ready else { return }
        guard workspace.listener.canConfigure, DataScannerViewController.isAvailable else {
            stop(message: "相机暂不可用，请稍后再试。")
            return
        }
        let id = generation
        guard let requested = profile, requested == workspace.profile(for: .liveCamera) else {
            stop(message: "翻译服务已改变，请重新开始。")
            return
        }
        phase = .authorizing
        setup = Task { [weak self] in
            do {
                guard let self, id == generation, !Task.isCancelled else { return }
                guard workspace.listener.canConfigure, workspace.profile(for: .liveCamera) == requested,
                      DataScannerViewController.isAvailable else {
                    stop(message: "相机或翻译设置已变化，请重新开始。")
                    return
                }
                setup = nil
                self.pool = try workspace.cameraPool(matching: requested)
                let controller = DataScannerViewController(
                    recognizedDataTypes: [Self.textType(for: workspace.source)], qualityLevel: .balanced,
                    recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
                    isPinchToZoomEnabled: true, isGuidanceEnabled: false, isHighlightingEnabled: true
                )
                controller.delegate = self
                phase = .scanning
                scanner = controller
            } catch {
                guard let self, id == generation else { return }
                stop(message: error is CancellationError ? "" : error.localizedDescription)
            }
        }
    }

    private static func textType(for language: AppLanguage?) -> DataScannerViewController.RecognizedDataType {
        guard let language else { return .text() }
        let supported = DataScannerViewController.supportedTextRecognitionLanguages
        let match = supported.first { $0 == language.rawValue || $0 == language.speechLocale }
            ?? supported.first { $0.split(separator: "-").first == language.rawValue.split(separator: "-").first }
        guard let match else { return .text() }
        return .text(languages: [match])
    }

    func scan(_ controller: DataScannerViewController, in workspace: TranslationWorkspace) async {
        guard controller === scanner, !Task.isCancelled else { return }
        do {
            try controller.startScanning()
            while !Task.isCancelled, controller === scanner {
                try await Task.sleep(for: .milliseconds(200))
                guard controller === scanner else { return }
                guard workspace.listener.canConfigure, workspace.profile(for: .liveCamera) == profile else {
                    stop()
                    return
                }
                let previous = recognition.pending
                let request = recognition.request(at: ProcessInfo.processInfo.systemUptime)
                if let previous, previous != recognition.pending {
                    // Cancel only this sign. The session, its authorization and
                    // the throttle live until the user pauses or leaves.
                    translating?.cancel()
                    translating = nil
                }
                updateDisplay()
                if let request { translate(request, in: workspace) }
            }
        } catch {
            if controller === scanner { stop(message: error is CancellationError ? "" : "相机启动失败，请重新开始。") }
        }
    }

    private func translate(_ request: LiveCameraRecognition.Request, in workspace: TranslationWorkspace) {
        guard let pool else { return }
        let text = request.text
        let target = workspace.target
        guard text.contains(where: \.isLetter) else { finish(request, translated: text); return }
        guard let source = workspace.source ?? workspace.detectLanguage(text) else { finish(request, translated: nil); return }
        guard source != target else { finish(request, translated: text); return }
        let id = generation
        translating = Task { [weak self] in
            guard let self, id == generation, !Task.isCancelled else { return }
            guard workspace.listener.canConfigure, workspace.profile(for: .liveCamera) == profile else {
                stop()
                return
            }
            guard recognition.isCurrent(request) else { finish(request, translated: nil); return }
            do {
                let result = try await pool.translate(text, from: source, to: target, onPartial: { [weak self] partial in
                    guard let self, id == generation, !Task.isCancelled, recognition.isCurrent(request) else { return }
                    draft = partial
                })
                guard id == generation, !Task.isCancelled else { return }
                guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw PipelineError.message("翻译没有返回内容，请重新开始。")
                }
                finish(request, translated: result)
            } catch {
                guard id == generation, !Task.isCancelled else { return }
                // A failure for an item that already left the screen should
                // not interrupt the next visible translation.
                guard finish(request, translated: nil) else { return }
                stop(message: error.localizedDescription)
                needsLanguagePack = (error as? MissingTranslationPack)?.supported == true
            }
        }
    }

    @discardableResult
    private func finish(_ request: LiveCameraRecognition.Request, translated: String?) -> Bool {
        guard recognition.pending == request else { return false }
        translating = nil
        let current = recognition.complete(request, translated: translated)
        updateDisplay()
        return current
    }

    private func updateDisplay() {
        guard display != recognition.display else { return }
        if !draft.isEmpty { draft = "" }
        display = recognition.display
    }

    func stop(keepTranslation: Bool = false, message: String = "") {
        generation = UUID()
        setup?.cancel()
        setup = nil
        translating?.cancel()
        translating = nil
        pool?.cancel()
        pool = nil
        profile = nil
        scanner?.delegate = nil
        scanner?.stopScanning()
        scanner = nil
        recognition = LiveCameraRecognition()
        draft = ""
        lastText = nil
        let pause = keepTranslation && running
        if case .result = display, pause {
            phase = .paused
        } else {
            display = .searching
            phase = pause ? .paused : .idle
        }
        notice = message
        needsSettings = false
        needsLanguagePack = false
    }

    private func track(_ controller: DataScannerViewController, _ items: [RecognizedItem]) {
        guard controller === scanner else { return }
        let text: String?
        if let item = items.first, case .text(let reading) = item { text = reading.transcript }
        else { text = nil }
        guard text != lastText else { return }
        lastText = text
        recognition.observe(text, at: ProcessInfo.processInfo.systemUptime)
        updateDisplay()
    }

    func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        track(dataScanner, allItems)
    }
    func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        track(dataScanner, allItems)
    }
    func dataScanner(_ dataScanner: DataScannerViewController, didRemove removedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        track(dataScanner, allItems)
    }
    func dataScanner(_ dataScanner: DataScannerViewController,
                     becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
        if dataScanner === scanner { stop(message: "相机已中断，请重新开始。") }
    }
}
