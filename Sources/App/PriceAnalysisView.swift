import SwiftUI

@MainActor
enum PriceAnalysisService {
    static func online(_ request: PriceAnalysisRequest, confirmed: MeetingConnection,
                       allowed: @MainActor () -> Bool) async throws -> [PriceAnalysisRequest.Explanation] {
        try Task.checkCancellation()
        guard allowed() else { throw CancellationError() }
        let key = try MeetingKeychain.read(confirmed.endpoint(), slot: confirmed.credentialSlot ?? .legacy(.live))
        let session = CustomMeetingModel.makeSession(for: .live, repair: true)
        defer { session.invalidateAndCancel() }
        let client = CustomMeetingModel(connection: confirmed, key: key, session: session)
        let items = try await client.analyzePrices(request)
        try Task.checkCancellation()
        guard allowed() else { throw CancellationError() }
        return items
    }
}

struct PriceAnalysisView: View {
    typealias Explanation = PriceAnalysisRequest.Explanation
    let request: PriceAnalysisRequest
    let prices: [ScannedPrice]
    let from: String
    let to: String
    @ObservedObject var rates: TravelRateStore
    @ObservedObject private var localRates = ConversionStore.shared
    @EnvironmentObject private var workspace: TranslationWorkspace
    @EnvironmentObject private var services: MeetingModelPreferences
    @Environment(\.scenePhase) private var phase
    @State private var selection: TranslationModelRoute = .inherited
    @State private var omitted: Set<Int> = []
    @State private var items: [Explanation] = []
    @State private var error = ""
    @State private var busy = false
    @State private var work: Task<Void, Never>?
    @State private var generation = UUID()

    private var offline: Bool { services.travelLocalOnly || workspace.preferLocal }
    private var connection: MeetingConnection? {
        guard !offline else { return nil }
        switch selection {
        case .local: return nil
        case .inherited: return workspace.profile(for: .image).connection ?? services.assistant
        case .provider(let choice): return services.catalog.resolve(choice)
        }
    }
    private var selected: PriceAnalysisRequest { request.excluding(omitted) }

    var body: some View {
        let active = connection
        let hints = selected.hints
        List {
            if request.lines.isEmpty {
                Section {
                    Text("未找到可分析的商品文字。请靠近价签，避开电话或订单信息。")
                }.surfaceRow()
            } else {
                Section {
                    if offline {
                        Label("仅限本机", systemImage: "lock")
                    } else {
                        modelMenu
                    }
                    if busy {
                        HStack {
                            ProgressView()
                            Text("正在分析").font(.subheadline)
                            Spacer()
                            Button("取消") { cancel() }
                        }
                    } else if let active {
                        if items.isEmpty {
                            Button {
                                analyze(using: active)
                            } label: {
                                Label("发送所选 \(selected.lines.count) 行并分析", systemImage: "sparkles")
                            }.disabled(selected.lines.isEmpty)
                        }
                    } else if !offline {
                        NavigationLink { ModelServiceEditor(service: nil) } label: {
                            Label("添加 DeepSeek、Kimi 或其他服务", systemImage: "plus")
                        }
                    }
                    if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(AudioTheme.secondary) }
                } footer: {
                    if let active {
                        Text("仅发送勾选文字到 \(active.baseURL) · \(active.model)，不发送照片。")
                    }
                }.surfaceRow()

                if !items.isEmpty {
                    explanations(items, title: "AI 解读")
                } else if !busy && !hints.isEmpty {
                    explanations(hints, title: "本机关键词提示")
                }
                Section {
                    ForEach(request.lines) { line in
                        Button {
                            if omitted.contains(line.number) { omitted.remove(line.number) }
                            else { omitted.insert(line.number) }
                            cancel()
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: omitted.contains(line.number) ? "circle" : "checkmark.circle.fill")
                                    .foregroundStyle(omitted.contains(line.number) ? AudioTheme.secondary : AudioTheme.accent)
                                Text(verbatim: line.text).font(.subheadline)
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(busy)
                        .accessibilityValue(omitted.contains(line.number) ? "未选中" : "已选中")
                    }
                } header: { Text("识别文字 · 可取消勾选") } footer: {
                    if request.limited { Text("文字较多，仅选取部分内容。可靠近目标后重新拍摄。") }
                }.surfaceRow()
            }
        }
        .audioList().navigationTitle("AI 分析").navigationBarTitleDisplayMode(.inline)
        .onChange(of: selection) { _, _ in cancel() }
        .onChange(of: connection) { _, _ in cancel() }
        .onChange(of: offline) { _, _ in cancel() }
        .onChange(of: phase) { _, state in if state == .background { cancel() } }
        .onDisappear { cancel() }
    }

    private var modelMenu: some View {
        Menu {
            Button("跟随图片翻译或 AI 助手") { selection = .inherited }
            ForEach(services.catalog.services) { provider in
                Menu(provider.title) {
                    ForEach(provider.options, id: \.self) { name in
                        Button(name) {
                            selection = .provider(ModelChoice(serviceID: provider.id, model: name))
                        }
                    }
                }
            }
            NavigationLink("管理模型服务") { ModelCenterDestination(showServices: true) }
        } label: {
            HStack {
                Label(connection?.model ?? "选择 AI 模型",
                      systemImage: connection == nil ? "slider.horizontal.3" : "cloud")
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }.font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }.disabled(busy)
    }

    private func explanations(_ answers: [Explanation], title: String) -> some View {
        Section {
            ForEach(answers) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: entry.meaning).font(.subheadline.weight(.semibold))
                    Text(verbatim: entry.source.text).font(.footnote).foregroundStyle(AudioTheme.secondary)
                    ForEach(prices.filter { $0.lineNumber == entry.id }) { price in
                        Text(verbatim: amount(price)).font(.footnote.weight(.medium)).monospacedDigit()
                            .foregroundStyle(AudioTheme.accent)
                    }
                }.padding(.vertical, 4).textSelection(.enabled)
            }
        } header: { Text(title) } footer: {
            Text("金额由本机换算，请对照原价签核对。")
        }.surfaceRow()
    }

    private func amount(_ item: ScannedPrice) -> String {
        guard let code = item.resolved(using: from) else { return "请确认币种" }
        let original = code + " " + travelMoney(item.amount, currency: code)
        guard code != to else { return original }
        guard let rate = rates.table.quote(from: code, to: to, book: localRates.book) else {
            return original + " · 暂无汇率"
        }
        return original + " ≈ " + to + " " + travelMoney(item.amount * rate.multiplier, currency: to)
    }

    private func analyze(using approved: MeetingConnection) {
        guard !busy, connection == approved, !selected.lines.isEmpty, phase == .active else { return }
        cancel()
        let token = generation
        let input = selected
        busy = true
        work = Task {
            defer { if token == generation { busy = false; work = nil } }
            do {
                let output = try await PriceAnalysisService.online(input, confirmed: approved) {
                    token == generation && connection == approved && !offline && selected == input && phase == .active
                }
                try Task.checkCancellation()
                guard token == generation, connection == approved, selected == input else { return }
                items = output
            } catch {
                guard !Task.isCancelled, token == generation else { return }
                self.error = (error as? PipelineError)?.localizedDescription ?? "分析失败，请减少所选文字或更换模型。"
            }
        }
    }

    private func cancel() {
        generation = UUID()
        work?.cancel()
        work = nil
        busy = false
        items = []
        error = ""
    }
}
