import SwiftUI
import Translation

enum InstalledTranslation {
    static func translate(_ text: String, from source: AppLanguage, to target: AppLanguage) async throws -> String {
        if source == target { return text }
        let from = Locale.Language(identifier: source.rawValue)
        let to = Locale.Language(identifier: target.rawValue)
        let status = await LanguageAvailability().status(from: from, to: to)
        try Task.checkCancellation()
        guard status == .installed else {
            throw MissingTranslationPack(pair: .init(source: source, target: target), supported: status == .supported)
        }
        let session = TranslationSession(installedSource: from, target: to)
        let result = try await session.translate(text).targetText
        try Task.checkCancellation()
        return result
    }
}

struct TravelMapView: View {
    @EnvironmentObject private var workspace: TranslationWorkspace
    @AppStorage("travel.destination") private var destination = "JP"
    @AppStorage("travel.language") private var preferred = ""
    @State private var chosen: AppLanguage?
    @State private var query = ""
    @State private var translated = ""
    @State private var error = ""
    @State private var task: Task<Void, Never>?
    init(query: String = "") { _query = State(initialValue: query) }

    private var language: AppLanguage {
        chosen ?? AppLanguage(rawValue: preferred) ?? TravelDestination.places.first { $0.id == destination }?.language ?? .english
    }
    private var input: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    LanguageChooser(title: "当地语言", languages: AppLanguage.allCases, selected: language) { chosen = $0 }
                } label: { LabeledContent("当地语言", value: language.localizedName) }
                TextField("地点、地址或想找的服务", text: $query, axis: .vertical).lineLimit(1...4)
                Button("本机翻译", systemImage: "translate") { translate() }
                    .disabled(task != nil || input.isEmpty || input.count > 500)
                if task != nil { ProgressView() }
                if input.count > 500 { Text("最多 500 字").font(.footnote) }
                if !error.isEmpty { Text(error).font(.footnote) }
                if !translated.isEmpty { Text(translated).textSelection(.enabled).foregroundStyle(AudioTheme.accent) }
            }.surfaceRow()
            let value = translated.isEmpty ? input : translated
            if !value.isEmpty && value.count <= 500 {
                Section {
                    if let search = url(value, for: "q") { Link("在地图中搜索", destination: search) }
                    if let route = url(value, for: "daddr") { Link("查看路线", destination: route) }
                } footer: { Text("打开 Apple 地图时使用" + (translated.isEmpty ? "原文" : "译文")) }.surfaceRow()
            }
        }.audioList().navigationTitle("地图翻译")
            .onChange(of: query) { reset() }.onChange(of: language) { reset() }
            .onDisappear { task?.cancel(); task = nil }
    }

    private func url(_ value: String, for key: String) -> URL? {
        var parts = URLComponents(string: "https://maps.apple.com/")
        parts?.queryItems = [URLQueryItem(name: key, value: value)]
        return parts?.url
    }

    private func reset() { task?.cancel(); task = nil; translated = ""; error = "" }
    private func translate() {
        reset()
        let text = input, target = language
        let source = workspace.detectLanguage(text) ?? workspace.listener.homeLanguage
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                let value = try await InstalledTranslation.translate(text, from: source, to: target)
                try Task.checkCancellation()
                translated = value
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct ShoppingCalculator: View {
    @State var currency: String
    @State private var tab = 0
    @State private var price = ""
    @State private var rate = ""
    @State private var share = "100"
    @State private var fee = ""
    @State private var shoe = 8
    @State private var top = 3
    private let eu = ["35.5","36","36.5","37.5","38","38.5","39","40","40.5","41","42","42.5","43","44","44.5","45","45.5","46"]
    private let jp = ["22.5","23","23.5","23.5","24","24","24.5","25","25.5","26","26.5","27","27.5","28","28.5","29","29.5","30"]
    private let tops = ["XXS","XS","S","M","L","XL","XXL"]
    private var estimate: TaxEstimate? {
        guard let cost = TravelCalculator.amount(price), let percent = TravelCalculator.amount(rate),
              let fraction = TravelCalculator.amount(share), let fixed = TravelCalculator.amount(fee.isEmpty ? "0" : fee)
        else { return nil }
        return TaxEstimate(price: cost, rate: percent, share: fraction, fee: fixed)
    }

    var body: some View {
        List {
            Picker("换算", selection: $tab) {
                Text("退税").tag(0); Text("鞋码").tag(1); Text("女装").tag(2)
            }.pickerStyle(.segmented).surfaceRow()
            if tab == 0 {
                Section {
                    NavigationLink {
                        CurrencyList(selected: currency) { currency = $0 }
                    } label: { LabeledContent("币种", value: currency) }
                    field("含税价格", $price)
                    field("税率 %", $rate)
                    field("税款可退比例 %", $share)
                    field("固定手续费", $fee)
                } footer: { Text("按含税价反算，税率和可退比例请以商户单据为准。") }.surfaceRow()
                if let estimate {
                    Section {
                        LabeledContent("含税款", value: travelMoney(estimate.included, currency: currency))
                        LabeledContent("预计退回", value: travelMoney(estimate.refund, currency: currency))
                            .foregroundStyle(AudioTheme.accent)
                        LabeledContent("预计实付", value: travelMoney(estimate.net, currency: currency))
                    }.surfaceRow()
                } else if !price.isEmpty && !rate.isEmpty {
                    Text("请检查金额与比例，比例不能超过 100%。").font(.footnote)
                }
            } else if tab == 1 {
                Section {
                    Picker("欧码", selection: $shoe) {
                        ForEach(eu.indices, id: \.self) { Text(eu[$0]).tag($0) }
                    }
                    LabeledContent("US 男", value: half(shoe + 7))
                    LabeledContent("US 女", value: half(shoe + 10))
                    LabeledContent("UK", value: half(shoe + (shoe < 7 ? 6 : 5)))
                    LabeledContent("JP", value: jp[shoe])
                } footer: { Text("参考 Nike 男鞋尺码表。JP 是鞋标尺码，并非实测脚长。") }.surfaceRow()
            } else {
                Section {
                    Picker("上装", selection: $top) {
                        ForEach(tops.indices, id: \.self) { Text(tops[$0]).tag($0) }
                    }
                    LabeledContent("US", value: ["0","0–2","4–6","8–10","12–14","16–18","20–22"][top])
                    LabeledContent("UK", value: ["2","4–6","8–10","12–14","16–18","20–22","24–26"][top])
                    LabeledContent("EU", value: ["30","32–34","36–38","40–42","44–46","48–50","52–54"][top])
                } footer: { Text("参考 Nike 女款上装，其他品牌版型可能不同。") }.surfaceRow()
            }
        }.audioList().navigationTitle("购物换算").scrollDismissesKeyboard(.interactively)
    }

    private func half(_ n: Int) -> String { String(n / 2) + (n.isMultiple(of: 2) ? "" : ".5") }
    private func field(_ title: String, _ value: Binding<String>) -> some View {
        LabeledContent(title) { TextField("0", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
    }
}
