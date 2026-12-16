import SwiftUI

struct TravelToolsView: View {
    @ObservedObject var workspace: TranslationWorkspace
    @Environment(\.dynamicTypeSize) private var size
    @State private var currencySide: Bool?
    @StateObject private var ledger = TripLedger()
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @ObservedObject private var local = ConversionStore.shared
    @StateObject private var remote = TravelRateStore()
    @AppStorage("travel.exchange.from") private var from = "JPY"
    @AppStorage("travel.exchange.to") private var to = "CNY"
    @State private var amount = "100"
    @State private var updating: Task<Void, Never>?
    @FocusState private var typing: Bool

    var body: some View {
        List {
            Section {
                TimelineView(.periodic(from: .now, by: 60)) { tick in
                    exchange(at: tick.date)
                }
            }.surfaceRow()
            Section {
                item("拍照换算", "camera.viewfinder") {
                    TravelPriceView(remote: remote, ledger: ledger, receipt: false)
                }
                item("旅行记账", "list.bullet.rectangle") {
                    ExpenseBookView(remote: remote, ledger: ledger)
                }
            }.surfaceRow()
            Section {
                item("地图翻译", "map") { TravelMapView() }
                item("出行倒计时", "calendar.badge.clock") { DepartureView() }
                item("打车地址卡", "car") { TripCardEditor(kind: .taxi) }
                item("紧急求助卡", "cross.case") { TripCardEditor(kind: .help) }
                item("旅行包", "suitcase") { TravelPackView(workspace: workspace) }
            }.surfaceRow()
            Section {
                item("分账与小费", "person.2") { BillView(currency: from, initialAmount: amount) }
                item("时差换算", "globe.asia.australia") { WorldClockView() }
                item("单位换算", "ruler") { TravelUnitsView() }
                item("购物换算", "bag") { ShoppingCalculator(currency: from) }
            }.surfaceRow()
        }
        .scrollDismissesKeyboard(.interactively)
        .audioList().navigationTitle("工具").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    TranslationHistoryView(workspace: workspace)
                } label: { Label("记录", systemImage: AirLiveSymbol.records.rawValue).labelStyle(.titleAndIcon) }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { typing = false }
            }
        }
        .navigationDestination(item: $currencySide) { first in
            CurrencyList(selected: first ? from : to) { next in
                if next == (first ? to : from) { swapCurrencies() }
                else if first { from = next } else { to = next }
            }
        }
        .onChange(of: preferences.travelLocalOnly) { _, offline in
            if offline { updating?.cancel() }
        }
        .onDisappear { updating?.cancel() }
    }

    private func item<Destination: View>(_ name: String, _ icon: String,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
        } label: {
            Label {
                Text(name).font(.subheadline.weight(.medium))
            } icon: {
                Image(systemName: icon).foregroundStyle(AudioTheme.accent)
            }.frame(minHeight: AudioTheme.touchTarget)
        }
    }

    private func exchange(at date: Date) -> some View {
        let quote = remote.table.quote(from: from, to: to, book: local.book, now: date)
        let input = TravelCalculator.amount(amount)
        return VStack(alignment: .leading, spacing: AudioTheme.itemGap) {
            HStack {
                Text("汇率换算").font(.subheadline.weight(.semibold))
                Spacer()
                if preferences.travelLocalOnly {
                    Label("离线", systemImage: "internaldrive").font(.caption)
                } else if remote.loading {
                    ProgressView().frame(minHeight: 44).accessibilityLabel("更新汇率")
                } else {
                    Button {
                        typing = false
                        updating = Task {
                            await remote.refresh { !preferences.travelLocalOnly }
                        }
                    } label: {
                        Label(quote == nil ? "获取汇率" : "更新", systemImage: "arrow.clockwise")
                            .font(.footnote.weight(.medium)).frame(minHeight: 44)
                    }.foregroundStyle(AudioTheme.accent)
                }
            }.frame(minHeight: 44)

            moneyRow(from, first: true) {
                TextField("金额", text: $amount)
                    .focused($typing).keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing).accessibilityLabel("原币金额")
            }
            HStack(spacing: 10) {
                Rectangle().fill(AudioTheme.separator).frame(height: 1)
                Button(action: swapCurrencies) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(AudioTheme.accent)
                        .frame(width: 36, height: 36).glassSurface(in: Circle(), role: .tool)
                        .frame(width: 44, height: 44)
                }.accessibilityLabel("互换币种")
                Rectangle().fill(AudioTheme.separator).frame(height: 1)
            }
            moneyRow(to, first: false) {
                if let input, let quote {
                    Text(travelMoney(input * quote.multiplier, currency: to))
                        .foregroundStyle(AudioTheme.accent).textSelection(.enabled)
                } else { Text("—").foregroundStyle(AudioTheme.secondary) }
            }
            Group {
                if input == nil && !amount.isEmpty {
                    Text("请输入金额，不含千分位。")
                } else if let quote {
                    let day = TravelRates.dayFormatter.string(from: quote.day)
                    let rate = quote.multiplier.formatted(.number.precision(.significantDigits(1...6)))
                    Text("1 \(from) ≈ \(rate) \(to) · \(quote.source) · \(day)")
                } else if preferences.travelLocalOnly {
                    Text("暂无有效汇率，联网更新后可离线使用。")
                } else if remote.table.rates.isEmpty {
                    Text("点「获取汇率」缓存参考价，金额仅在本机计算。")
                } else {
                    Text("当前币种暂无有效汇率，请更新或更换币种。")
                }
                if !remote.notice.isEmpty && !preferences.travelLocalOnly { Text(remote.notice) }
            }
            .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary).padding(.top, 4)
        }.buttonStyle(.borderless)
    }

    private func moneyRow<Value: View>(_ code: String, first: Bool, @ViewBuilder value: () -> Value) -> some View {
        let stacked = size >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button { typing = false; currencySide = first } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(code).font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    Text(Locale(identifier: "zh-Hans").localizedString(forCurrencyCode: code) ?? code)
                        .font(.caption).foregroundStyle(AudioTheme.secondary).lineLimit(2)
                }
                .frame(minWidth: 68, maxWidth: stacked ? nil : 108, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((first ? "原币，" : "目标币种，") + ReferenceCurrency.label(code))
            value().font(.title2.weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.56)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
        }
    }

    private func swapCurrencies() {
        let old = from
        from = to
        to = old
    }
}

struct CurrencyList: View {
    let selected: String
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    private static let codes = ReferenceCurrency.common +
        Set(Locale.commonISOCurrencyCodes).union(ReferenceCurrency.codes).subtracting(ReferenceCurrency.common).sorted()
    private static let labels: [String: String] = {
        var index: [String: String] = [:]
        let chinese = Locale(identifier: "zh-Hans")
        let english = Locale(identifier: "en")
        for code in codes {
            index[code] = [ReferenceCurrency.label(code), english.localizedString(forCurrencyCode: code) ?? "",
                           ReferenceCurrency.aliases[code]?.joined(separator: " ") ?? ""].joined(separator: " ")
        }
        for region in Locale.Region.isoRegions {
            let id = region.identifier
            guard let code = Locale(identifier: "und_" + id).currency?.identifier else { continue }
            let names = [chinese.localizedString(forRegionCode: id), english.localizedString(forRegionCode: id)]
            index[code, default: ""] += " " + names.compactMap { $0 }.joined(separator: " ")
        }
        return index
    }()

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = Self.codes.filter { query.isEmpty || Self.labels[$0]?.localizedCaseInsensitiveContains(query) == true }
        List {
            ForEach(matches, id: \.self) { code in
                Button {
                    choose(code)
                    dismiss()
                } label: {
                    HStack {
                        Text(ReferenceCurrency.label(code))
                        Spacer()
                        if code == selected { Image(airLive: .confirm).foregroundStyle(AudioTheme.accent) }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).surfaceRow()
            }
        }
        .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
        .audioList().navigationTitle("币种").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "国家、地区或币种")
    }
}

func travelMoney(_ value: Decimal, currency: String) -> String {
    let format = NumberFormatter()
    format.numberStyle = .currency
    format.currencyCode = currency
    format.currencySymbol = ""
    return (format.string(from: value as NSDecimalNumber) ?? "—").trimmingCharacters(in: .whitespacesAndNewlines)
}

private struct BillView: View {
    let currency: String
    @State private var bill: String
    @State private var tip = 0
    @State private var people = 2

    init(currency: String, initialAmount: String) {
        self.currency = currency
        _bill = State(initialValue: initialAmount)
    }

    var body: some View {
        List {
            Section {
                LabeledContent("账单 · " + currency) {
                    TextField("金额", text: $bill).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
                Stepper("小费 \(tip)%", value: $tip, in: 0...100)
                Stepper("\(people) 人分账", value: $people, in: 1...100)
            }.surfaceRow()
            Section {
                if let value = TravelCalculator.amount(bill),
                   let result = TravelCalculator.split(value, tip: tip, people: people) {
                    LabeledContent("每人约付", value: travelMoney(result.each, currency: currency))
                        .font(.headline).foregroundStyle(AudioTheme.accent)
                    LabeledContent("含小费合计", value: travelMoney(result.total, currency: currency))
                } else { Text("请输入有效金额。") }
            }.monospacedDigit().surfaceRow()
        }
        .audioList().navigationTitle("分账与小费").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct TravelUnitsView: View {
    @State private var pair = TravelCalculator.UnitPair.distance
    @State private var reversed = false
    @State private var entry = "1"
    var body: some View {
        let names = pair.rawValue.components(separatedBy: " / ")
        List {
            Section {
                Picker("单位", selection: $pair) {
                    ForEach(TravelCalculator.UnitPair.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                LabeledContent(names[reversed ? 1 : 0]) {
                    TextField("数值", text: $entry)
                        .keyboardType(pair == .temperature ? .numbersAndPunctuation : .decimalPad)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent(names[reversed ? 0 : 1]) {
                    if let value = TravelCalculator.amount(entry, signed: pair == .temperature) {
                        Text(pair.converted(value, reversed: reversed).formatted(.number.precision(.fractionLength(0...6))))
                            .font(.headline).monospacedDigit().foregroundStyle(AudioTheme.accent).textSelection(.enabled)
                    } else { Text("—") }
                }
                Button { reversed.toggle() } label: { Label("互换单位", systemImage: "arrow.up.arrow.down") }
            }.surfaceRow()
        }.audioList().navigationTitle("单位换算").navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
    }
}

private struct WorldClockView: View {
    @AppStorage("travel.time.first") private var first = TimeZone.current.identifier
    @AppStorage("travel.time.second") private var second = TimeZone.current.identifier == "Asia/Shanghai" ? "Asia/Tokyo" : "Asia/Shanghai"
    @State private var instant = Date()

    var body: some View {
        List {
            clock($first)
            clock($second)
            Button("回到现在", systemImage: "clock") { instant = Date() }.surfaceRow()
        }.audioList().navigationTitle("时差换算").navigationBarTitleDisplayMode(.inline)
    }

    private func clock(_ id: Binding<String>) -> some View {
        let zone = TimeZone(identifier: id.wrappedValue) ?? .current
        return Section {
            NavigationLink {
                TimeZoneList(selected: id)
            } label: {
                LabeledContent(TravelTimeZones.name(zone.identifier), value: TravelTimeZones.offset(zone, at: instant))
            }
            DatePicker("当地时间", selection: $instant, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden().environment(\.timeZone, zone)
                .accessibilityLabel(TravelTimeZones.name(zone.identifier) + "当地时间")
        }.surfaceRow()
    }
}

private enum TravelTimeZones {
    static let cities = [
        "Asia/Shanghai": "北京 · 上海", "Asia/Hong_Kong": "香港", "Asia/Taipei": "台北",
        "Asia/Tokyo": "东京", "Asia/Seoul": "首尔", "Asia/Singapore": "新加坡", "Asia/Bangkok": "曼谷",
        "Asia/Kuala_Lumpur": "吉隆坡", "Asia/Dubai": "迪拜", "Asia/Kolkata": "新德里",
        "Europe/London": "伦敦", "Europe/Paris": "巴黎", "Europe/Berlin": "柏林",
        "Europe/Madrid": "马德里", "Europe/Rome": "罗马", "Australia/Sydney": "悉尼",
        "America/New_York": "纽约", "America/Chicago": "芝加哥", "America/Los_Angeles": "洛杉矶",
        "America/Vancouver": "温哥华", "America/Toronto": "多伦多", "Pacific/Auckland": "奥克兰"
    ]
    static let choices: [String] = {
        var seen = Set<String>()
        return ([TimeZone.current.identifier] + cities.keys.sorted() + TimeZone.knownTimeZoneIdentifiers)
            .filter { TimeZone(identifier: $0) != nil && seen.insert($0).inserted }
    }()
    static func name(_ id: String) -> String {
        cities[id] ?? id.replacingOccurrences(of: "_", with: " ")
    }
    static func offset(_ zone: TimeZone, at date: Date) -> String {
        let minutes = zone.secondsFromGMT(for: date) / 60
        return String(format: "UTC%@%02d:%02d", minutes < 0 ? "−" : "+", abs(minutes) / 60, abs(minutes) % 60)
    }
}

private struct TimeZoneList: View {
    @Binding var selected: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let matches = TravelTimeZones.choices.filter {
            search.isEmpty || TravelTimeZones.name($0).localizedCaseInsensitiveContains(search)
                || $0.replacingOccurrences(of: "_", with: " ").localizedCaseInsensitiveContains(search)
        }
        List {
            ForEach(matches, id: \.self) { id in
                Button {
                    selected = id
                    dismiss()
                } label: {
                    HStack {
                        Text(TravelTimeZones.name(id))
                        Spacer()
                        if id == selected { Image(airLive: .confirm).foregroundStyle(AudioTheme.accent) }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).surfaceRow()
            }
        }.audioList().navigationTitle("选择时区").navigationBarTitleDisplayMode(.inline)
            .overlay { if matches.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search, prompt: "城市或时区")
    }
}
