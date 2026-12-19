import AVFoundation
import PhotosUI
import SwiftUI
import VisionKit

extension VisualTranslationReader {
    func prices(in data: Data, receipt: Bool) throws -> PriceScan {
        let image = try picture(data: data)
        let blocks = try recognize(image, crop: VisualRegion.whole, preferred: nil)
        try Task.checkCancellation()
        return PriceScan(lines: PriceScan.lines(blocks), receipt: receipt)
    }
}

/// No translation service or file writer participates in either camera path.
@MainActor
private final class PriceLens: NSObject, ObservableObject, DataScannerViewControllerDelegate {
    @Published private(set) var controller: DataScannerViewController?
    @Published var result: PriceScan?
    @Published var error = ""
    private var pending: [String] = []
    private var tick: Task<Void, Never>?

    func open() {
        stop()
        guard DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
            error = "暂时无法实时识别，请拍照或从相册选择。"
            return
        }
        let camera = DataScannerViewController(recognizedDataTypes: [.text()], qualityLevel: .balanced,
            recognizesMultipleItems: true, isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true, isGuidanceEnabled: false, isHighlightingEnabled: true)
        camera.delegate = self
        error = ""
        result = nil
        controller = camera
    }

    func begin(_ camera: DataScannerViewController) {
        guard camera === controller else { return }
        do { try camera.startScanning() }
        catch { stop(); self.error = "无法使用实时相机，请改用拍照。" }
    }

    func stop() {
        tick?.cancel()
        tick = nil
        pending = []
        controller?.delegate = nil
        controller?.stopScanning()
        controller = nil
    }

    private func update(_ sender: DataScannerViewController, _ items: [RecognizedItem]) {
        guard controller === sender else { return }
        pending = items.prefix(60).compactMap {
            if case .text(let item) = $0 { return item.transcript }
            return nil
        }
        guard tick == nil else { return }
        tick = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                guard let self, !Task.isCancelled, controller === sender else { return }
                let lines = pending
                let scan = await Task.detached(priority: .userInitiated) {
                    PriceScan(lines: lines, receipt: false)
                }.value
                guard !Task.isCancelled, controller === sender else { return }
                if result != scan { result = scan }
                if pending == lines { tick = nil; return }
            }
        }
    }

    func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        update(dataScanner, allItems)
    }
    func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        update(dataScanner, allItems)
    }
    func dataScanner(_ dataScanner: DataScannerViewController, didRemove removedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        update(dataScanner, allItems)
    }
    func dataScanner(_ dataScanner: DataScannerViewController,
                     becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
        guard controller === dataScanner else { return }
        stop()
        self.error = "相机已中断，请重新开始。"
    }
}

// Capture the amounts and source lines from one frame, including during a fast live update.
private struct PriceAnalysisSnapshot: Hashable {
    let request: PriceAnalysisRequest
    let prices: [ScannedPrice]
    let from: String
    let to: String
}

struct TravelPriceView: View {
    @ObservedObject var remote: TravelRateStore
    @ObservedObject var ledger: TripLedger
    let receipt: Bool
    var afterSave: (() -> Void)? = nil
    @EnvironmentObject private var listener: TranslationViewModel
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var local = ConversionStore.shared
    @StateObject private var lens = PriceLens()
    @AppStorage("travel.exchange.from") private var from = "JPY"
    @AppStorage("travel.exchange.to") private var to = "CNY"
    @State private var camera = false
    @State private var initial = true
    @State private var photo: PhotosPickerItem?
    @State private var edit: ScannedPrice?
    @State private var analysis: PriceAnalysisSnapshot?
    @State private var currencySide: Bool?
    @State private var work: Task<Void, Never>?
    @State private var busy = false

    var body: some View {
        List {
            Section {
                if let scanner = lens.controller {
                    CameraPreview(scanner: scanner)
                        .frame(height: 214).clipShape(AudioTheme.cardShape)
                        .onAppear { lens.begin(scanner) }
                }
                HStack {
                    if !receipt && DataScannerViewController.isSupported {
                        Button {
                            if lens.controller != nil { lens.stop() } else { authorize(live: true) }
                        } label: {
                            Label(lens.controller == nil ? "实时" : "定格", systemImage: lens.controller == nil ? "viewfinder" : "pause")
                                .frame(minHeight: 44)
                        }.disabled(!listener.canConfigure)
                        Spacer()
                    }
                    Button { authorize(live: false) } label: {
                        Label(receipt ? "拍小票" : "拍照", systemImage: "camera").frame(minHeight: 44)
                    }.disabled(!listener.canConfigure)
                    Spacer()
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("相册", systemImage: "photo").frame(minHeight: 44)
                    }.simultaneousGesture(TapGesture().onEnded { lens.stop() })
                }.font(.subheadline.weight(.medium)).buttonStyle(.borderless).disabled(busy)
                if busy { ProgressView("本机识别中") }
                if !lens.error.isEmpty { Text(lens.error).font(.footnote).foregroundStyle(AudioTheme.secondary) }
                if !listener.canConfigure { Text("听译中可选相册，暂停后可拍照。").font(.footnote) }
            }.surfaceRow()

            Section {
                AdaptiveRow {
                    HStack(spacing: 8) {
                        Button(from) { lens.stop(); currencySide = true }
                            .frame(minWidth: 44, minHeight: 44).accessibilityLabel("默认币种，" + from)
                        Image(systemName: "arrow.right").foregroundStyle(AudioTheme.secondary)
                        Button(to) { lens.stop(); currencySide = false }
                            .frame(minWidth: 44, minHeight: 44).accessibilityLabel("折算为，" + to)
                    }.font(.subheadline.weight(.semibold))
                    TravelRateButton(remote: remote)
                }.buttonStyle(.borderless)
            }.surfaceRow()

            if !receipt, !busy, let result = lens.result, !result.menuLines.isEmpty {
                Section {
                    Button {
                        lens.stop()
                        analysis = PriceAnalysisSnapshot(request: PriceAnalysisRequest(scan: result),
                                                         prices: result.choices, from: from, to: to)
                    } label: {
                        HStack {
                            Label { Text("AI 分析") } icon: { AssistantGlyph(size: 18) }.font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("菜单与购物").font(.footnote).foregroundStyle(AudioTheme.secondary)
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(AudioTheme.secondary)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityHint("定格当前画面，分析商品、税费和优惠条件")
                }.surfaceRow()
            }
            if let result = lens.result, !result.choices.isEmpty {
                Section {
                    ForEach(result.choices) { item in
                        Button {
                            lens.stop()
                            edit = item
                        } label: { priceRow(item) }.buttonStyle(.plain)
                    }
                } header: { Text(receipt ? "点金额核对入账" : "参考价 · 点按记账") } footer: { Text(receipt ? "请核对币种与实付金额。" : "未标明币种的金额按 \(from) 估算。") }.surfaceRow()
            } else if !busy && lens.error.isEmpty {
                Section {
                    Text(lens.result != nil ? "未找到价格，请靠近金额后重试。" :
                            receipt ? "拍摄清晰的小票，核对合计后保存。" : "对准价签或菜单，金额会显示在这里。")
                        .font(.subheadline).foregroundStyle(AudioTheme.secondary)
                }.surfaceRow()
            }
        }
        .audioList().navigationTitle(receipt ? "扫小票" : "拍照换算").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $analysis) { snapshot in
            PriceAnalysisView(request: snapshot.request, prices: snapshot.prices,
                              from: snapshot.from, to: snapshot.to, rates: remote)
        }
        .navigationDestination(item: $currencySide) { first in
            CurrencyList(selected: first ? from : to) { code in
                if first {
                    if code == to { to = from }
                    from = code
                } else {
                    if code == from { from = to }
                    to = code
                }
            }
        }
        .navigationDestination(item: $edit) { item in
            ExpenseEditor(remote: remote, ledger: ledger, currency: item.resolved(using: from), target: to,
                          scan: item, category: lens.result?.category ?? .other, afterSave: afterSave)
        }
        .onAppear {
            guard initial else { return }
            initial = false
            if !receipt, listener.canConfigure, AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
               DataScannerViewController.isSupported, DataScannerViewController.isAvailable { lens.open() }
        }
        .onChange(of: photo) { _, next in
            guard let next else { return }
            photo = nil
            recognize {
                guard let data = try await next.loadTransferable(type: Data.self) else {
                    throw PipelineError.message("无法读取照片。")
                }
                return data
            }
        }
        .fullScreenCover(isPresented: $camera) {
            VisualStillCamera { output in
                camera = false
                switch output {
                case .success(let data): recognize { data }
                case .failure(let error): if !(error is CancellationError) { lens.error = error.localizedDescription }
                }
            }.ignoresSafeArea()
        }
        .onDisappear { stop() }
        .onChange(of: phase) { _, state in if state == .background { stop(); camera = false } }
        .onChange(of: listener.canConfigure) { _, allowed in
            if !allowed { lens.stop(); camera = false }
        }
    }

    private func priceRow(_ item: ScannedPrice) -> some View {
        let currency = item.resolved(using: from)
        let code = currency ?? from
        let rate = remote.table.quote(from: code, to: to, book: local.book)
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.line).lineLimit(2).font(.footnote).foregroundStyle(AudioTheme.secondary)
            AdaptiveRow {
                if item.total { Text("合计").font(.caption.weight(.semibold)).foregroundStyle(AudioTheme.accent) }
                if currency == nil {
                    Text("请确认币种").foregroundStyle(AudioTheme.accent)
                } else {
                    Text(code + " " + travelMoney(item.amount, currency: code))
                    if code != to {
                        if let rate {
                            Text("≈ \(to) " + travelMoney(item.amount * rate.multiplier, currency: to))
                                .foregroundStyle(AudioTheme.accent)
                        } else { Text("暂无汇率").foregroundStyle(AudioTheme.secondary) }
                    }
                }
            }.font(.subheadline.weight(.semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }

    private func authorize(live: Bool) {
        guard listener.canConfigure, UIImagePickerController.isSourceTypeAvailable(.camera) else {
            lens.error = "相机不可用，请改从相册选择。"
            return
        }
        stop()
        lens.error = ""
        work = Task {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled, listener.canConfigure else { return }
            guard granted else { lens.error = "请在系统设置中允许相机访问，或从相册选择。"; return }
            if live { lens.open() } else { camera = true }
        }
    }

    private func recognize(_ source: @escaping @MainActor () async throws -> Data) {
        stop()
        busy = true
        lens.result = nil
        lens.error = ""
        work = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                let data = try await source()
                try Task.checkCancellation()
                let prices = try await VisualTranslationReader().prices(in: data, receipt: receipt)
                try Task.checkCancellation()
                lens.result = prices
            } catch {
                if !Task.isCancelled { lens.error = error.localizedDescription }
            }
        }
    }

    private func stop() {
        work?.cancel()
        work = nil
        busy = false
        lens.stop()
    }
}
