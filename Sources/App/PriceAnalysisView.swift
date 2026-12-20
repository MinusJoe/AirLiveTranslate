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
    @State private var purpose = PriceAnalysisRequest.Purpose.general
    @State private var portions: [Int: Int] = [:]
    private var selected: PriceAnalysisRequest {
        var result = request.excluding(omitted)
        result.purpose = purpose
        return result
    }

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
                    Picker("类型", selection: $purpose) {
                        ForEach(PriceAnalysisRequest.Purpose.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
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
                                Label { Text("发送所选 \(selected.lines.count) 行并分析") } icon: { AssistantGlyph(size: 18) }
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

                if purpose == .menu { order }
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
        .onChange(of: purpose) { cancel() }
        .onChange(of: selection) { _, _ in cancel() }
        .onChange(of: connection) { _, _ in cancel() }
        .onChange(of: offline) { _, _ in cancel() }
        .onChange(of: phase) { _, state in if state == .background { cancel() } }
        .onDisappear { if busy { cancel() } }
    }

    @ViewBuilder private var order: some View {
        let rows = selected.lines.filter { row in
            !prices.contains { $0.lineNumber == row.number && $0.total }
        }
        let chosen = rows.filter { portions[$0.number, default: 0] > 0 }
        Section {
            DisclosureGroup("点菜单 · \(chosen.reduce(0) { $0 + portions[$1.number, default: 0] }) 份") {
                ForEach(rows) { row in
                    Stepper(value: Binding(get: { portions[row.number, default: 0] },
                                           set: { portions[row.number] = $0 }), in: 0...30) {
                        VStack(alignment: .leading) {
                            Text(verbatim: "\(portions[row.number, default: 0]) × " + row.text)
                            if let meaning = items.first(where: { $0.id == row.number })?.meaning {
                                Text(verbatim: meaning).foregroundStyle(.secondary)
                            }
                        }.font(.subheadline)
                    }
                }
            }
            if !chosen.isEmpty {
                Text(total(chosen)).font(.subheadline).monospacedDigit()
                NavigationLink {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            ForEach(chosen) { row in
                                HStack(alignment: .firstTextBaseline) {
                                    Text("×\(portions[row.number, default: 0])").foregroundStyle(AudioTheme.accent)
                                    Text(verbatim: row.text)
                                }.font(.title2.weight(.semibold))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding()
                    }.audioPage().navigationTitle("点菜单")
                } label: { Label("给店员看", systemImage: "rectangle.portrait") }
            }
        } footer: { Text("仅看明示配料，过敏信息请与店员确认。") }.surfaceRow()
    }

    private func total(_ lines: [PriceAnalysisRequest.Line]) -> String {
        var totals = [String: Decimal]()
        for row in lines {
            let values = prices.filter { $0.lineNumber == row.number }
            guard values.count == 1, let price = values.first, let code = price.resolved(using: from) else {
                return "单价或币种不明，请向店员核对总价"
            }
            totals[code, default: 0] += price.amount * Decimal(portions[row.number, default: 0])
        }
        var result = totals.keys.sorted().map { $0 + " " + travelMoney(totals[$0] ?? 0, currency: $0) }.joined(separator: " + ")
        var converted: Decimal = 0
        for (code, value) in totals {
            if code == to { converted += value; continue }
            guard let rate = rates.table.quote(from: code, to: to, book: localRates.book) else { return result }
            converted += value * rate.multiplier
        }
        if totals.count > 1 || totals[to] == nil { result += " ≈ " + to + " " + travelMoney(converted, currency: to) }
        return result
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
