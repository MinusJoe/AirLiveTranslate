import SwiftUI

/// Pull the same public table as Tools. The selected pair and amount stay on device.
struct TravelRateButton: View {
    @ObservedObject var remote: TravelRateStore
    @EnvironmentObject private var services: MeetingModelPreferences
    @State private var request: Task<Void, Never>?

    var body: some View {
        Group {
            if services.travelLocalOnly {
                Label("仅用缓存汇率", systemImage: "internaldrive").foregroundStyle(AudioTheme.secondary)
            } else if remote.loading {
                ProgressView("更新汇率")
            } else {
                Button(remote.table.rates.isEmpty ? "获取汇率" : "更新汇率", systemImage: "arrow.clockwise") {
                    request = Task { await remote.refresh { !services.travelLocalOnly } }
                }
                if !remote.notice.isEmpty { Text(remote.notice).foregroundStyle(AudioTheme.secondary) }
            }
        }
        .font(.footnote)
        .onChange(of: services.travelLocalOnly) { _, offline in if offline { request?.cancel() } }
        .onDisappear { request?.cancel() }
    }
}

struct ExpenseBookView: View {
    @ObservedObject var remote: TravelRateStore
    @ObservedObject var ledger: TripLedger
    @AppStorage("travel.exchange.from") private var from = "JPY"
    @AppStorage("travel.exchange.to") private var target = "CNY"
    @State private var scanning = false
    @State private var month = Date()
    @State private var allDates = false

    private var visible: [TripExpense] {
        ledger.entries.filter { allDates || Calendar.current.isDate($0.date, equalTo: month, toGranularity: .month) }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        let records = visible
        let snapshot = TripExpense.Summary(records, target: target)
        List {
            if ledger.readable {
                Section {
                    HStack {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                            .disabled(allDates).accessibilityLabel("上个月")
                        Spacer()
                        Button {
                            allDates.toggle()
                        } label: {
                            Text(allDates ? "全部日期" : month.formatted(.dateTime.year().month(.wide)))
                                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                        }.accessibilityHint("切换本月或全部")
                        Spacer()
                        Button { shift(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                            .disabled(allDates).accessibilityLabel("下个月")
                    }.buttonStyle(.borderless)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(records.count) 笔 · 折合 \(target)").font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                        Text(records.count == snapshot.withoutConversion && !records.isEmpty
                             ? "—" : travelMoney(snapshot.total, currency: target))
                            .font(.title2.weight(.semibold)).foregroundStyle(AudioTheme.accent).monospacedDigit()
                        if snapshot.withoutConversion > 0 {
                            Text("\(snapshot.withoutConversion) 笔未折算，未计入合计。").font(.footnote)
                        }
                    }
                    let groups = TripSettlement.groups(records, target: target)
                    if !groups.isEmpty {
                        DisclosureGroup("同行结算") {
                            ForEach(groups, id: \.currency) { group in
                                Text("\(group.count) 笔 · \(group.currency)").font(.footnote).foregroundStyle(.secondary)
                                if group.transfers.isEmpty { Text("已平账") }
                                ForEach(group.transfers.indices, id: \.self) { i in
                                    let line = group.transfers[i]
                                    LabeledContent(line.from + " → " + line.to,
                                                   value: travelMoney(line.value, currency: group.currency))
                                }
                            }
                        }
                    }
                    if !snapshot.byCategory.isEmpty {
                        DisclosureGroup("分类小计") {
                            ForEach(SpendCategory.allCases, id: \.self) { kind in
                                if let amount = snapshot.byCategory[kind] {
                                    LabeledContent(kind.rawValue, value: travelMoney(amount, currency: target))
                                }
                            }
                        }
                    }
                }.surfaceRow()
                Section {
                    Button("扫小票", systemImage: "doc.viewfinder") { scanning = true }
                    NavigationLink {
                        ExpenseEditor(remote: remote, ledger: ledger, currency: from, target: target)
                    } label: { Label("手动记账", systemImage: "plus") }
                }.surfaceRow()
                Section {
                    if records.isEmpty { Text("暂无支出").font(.subheadline).foregroundStyle(AudioTheme.secondary) }
                    ForEach(records) { entry in
                        NavigationLink {
                            ExpenseEditor(remote: remote, ledger: ledger, currency: entry.currency, target: target, original: entry)
                        } label: {
                            HStack {
                                Image(systemName: entry.category.icon).foregroundStyle(AudioTheme.accent).frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.note.isEmpty ? entry.category.rawValue : entry.note).lineLimit(2)
                                    HStack {
                                        Text(entry.date, format: .dateTime.month().day())
                                        if let group = entry.sharing { Text("\(group.people.count) 人 · \(group.payer) 付") }
                                    }.font(.caption).foregroundStyle(AudioTheme.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(entry.currency + " " + travelMoney(entry.amount, currency: entry.currency))
                                    if let quote = entry.conversion, let value = entry.cost(in: quote.target) {
                                        Text("≈ " + quote.target + " " + travelMoney(value, currency: quote.target))
                                            .font(.caption).foregroundStyle(AudioTheme.secondary)
                                    }
                                }.monospacedDigit()
                            }.font(.subheadline).frame(minHeight: 44)
                        }
                    }
                }.surfaceRow()
            } else {
                Section {
                    Text("账本暂时无法读取，请解锁后重试。")
                    Button("重试") { ledger.load() }
                }.surfaceRow()
            }
        }
        .audioList().navigationTitle("旅行记账").navigationBarTitleDisplayMode(.inline)
        .onAppear { ledger.load() }
        .navigationDestination(isPresented: $scanning) {
            TravelPriceView(remote: remote, ledger: ledger, receipt: true, afterSave: { scanning = false })
        }
    }

    private func shift(_ delta: Int) {
        month = Calendar.current.date(byAdding: .month, value: delta, to: month) ?? month
    }
}

struct ExpenseEditor: View {
    @ObservedObject var remote: TravelRateStore
    @ObservedObject var ledger: TripLedger
    @ObservedObject private var local = ConversionStore.shared
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var feedback: SaveFeedback
    private let original: TripExpense?
    private let afterSave: (() -> Void)?
    private let scan: ScannedPrice?
    @State private var amount: String
    @State private var currency: String
    @State private var target: String
    @State private var category: SpendCategory
    @State private var note: String
    @State private var date: Date
    @State private var names: String
    @State private var payer: String
    private var people: [String] { TravelShare.names(names) }
    private var paidBy: String { people.contains(payer) ? payer : (people.first ?? "") }
    @State private var revalue = false
    @State private var confirm = false
    @State private var message = ""

    init(remote: TravelRateStore, ledger: TripLedger, currency: String?, target: String,
         original: TripExpense? = nil, scan: ScannedPrice? = nil, category: SpendCategory = .other,
         suggestedAmount: Decimal? = nil, suggestedNote: String = "",
         afterSave: (() -> Void)? = nil) {
        self.remote = remote
        self.ledger = ledger
        self.original = original
        self.scan = scan
        self.afterSave = afterSave
        let value = (original?.amount ?? scan?.amount ?? suggestedAmount).map {
            NSDecimalNumber(decimal: $0).stringValue.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
        }
        _amount = State(initialValue: value ?? "")
        _currency = State(initialValue: currency ?? "")
        _target = State(initialValue: original?.conversion?.target ?? target)
        _category = State(initialValue: original?.category ?? category)
        _note = State(initialValue: original?.note ?? suggestedNote)
        _names = State(initialValue: original?.sharing?.people.joined(separator: "、") ?? "")
        _payer = State(initialValue: original?.sharing?.payer ?? "")
        _date = State(initialValue: original?.date ?? Date())
    }

    private var retainingRate: Bool {
        !revalue && original?.currency == currency && original?.conversion?.target == target
    }

    private var draft: TripExpense? {
        guard let number = TravelCalculator.amount(amount), !currency.isEmpty else { return nil }
        var entry = original ?? TripExpense(category: category, amount: number, currency: currency)
        entry.amount = number
        entry.currency = currency
        entry.category = category
        entry.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.date = date
        entry.sharing = people.isEmpty ? nil : TravelShare(payer: paidBy, people: people)
        if !retainingRate {
            entry.conversion = remote.table.quote(from: currency, to: target, book: local.book)
                .map { TripExpense.Conversion(target: target, quote: $0) }
        }
        return entry.valid ? entry : nil
    }

    var body: some View {
        let candidate = draft
        List {
            Section {
                if let scan {
                    Text(scan.line).font(.footnote).foregroundStyle(AudioTheme.secondary).lineLimit(3)
                }
                LabeledContent("金额") {
                    TextField("0", text: $amount).multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                }
                NavigationLink {
                    CurrencyList(selected: currency) { currency = $0 }
                } label: { LabeledContent("币种", value: currency.isEmpty ? "请确认" : ReferenceCurrency.label(currency)) }
                Picker("分类", selection: $category) {
                    ForEach(SpendCategory.allCases, id: \.self) { item in
                        Label(item.rawValue, systemImage: item.icon).tag(item)
                    }
                }
                DatePicker("日期", selection: $date, displayedComponents: .date)
                TextField("备注（选填）", text: $note, axis: .vertical)
                DisclosureGroup(people.isEmpty ? "同行分摊" : "\(people.count) 人分摊 · \(paidBy) 付款") {
                    TextField("所有参与人，用逗号分隔", text: $names, axis: .vertical)
                    if people.isEmpty, let last = ledger.entries.last(where: { $0.sharing != nil })?.sharing {
                        Button("沿用上次同行人") { names = last.people.joined(separator: "、"); payer = last.payer }
                    }
                    if !people.isEmpty {
                        Picker("付款人", selection: Binding(get: { paidBy }, set: { payer = $0 })) {
                            ForEach(people, id: \.self) { Text($0).tag($0) }
                        }
                        if !TravelShare(payer: paidBy, people: people).valid {
                            Text("请填 2–30 个不同的名字，每个最多 32 字。").font(.footnote)
                        }
                        Button("取消分摊") { names = ""; payer = "" }
                    }
                }
                if note.count > 120 { Text("备注最多 120 字。").font(.footnote) }
            }.surfaceRow()
            Section {
                NavigationLink {
                    CurrencyList(selected: target) { target = $0 }
                } label: { LabeledContent("折算为", value: target) }
                if let candidate, let value = candidate.cost(in: target) {
                    Text("≈ \(target) " + travelMoney(value, currency: target))
                        .font(.headline).foregroundStyle(AudioTheme.accent).monospacedDigit()
                    if let info = candidate.conversion {
                        Text(info.provider + " · " + TravelRates.dayFormatter.string(from: info.day))
                            .font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                    }
                } else if !currency.isEmpty && currency != target && candidate != nil {
                    Text("暂无有效汇率，可只记原币。").font(.footnote)
                }
                if retainingRate {
                    Button("改用当前参考汇率") { revalue = true }
                        .disabled(remote.table.quote(from: currency, to: target, book: local.book) == nil)
                }
                if currency != target { TravelRateButton(remote: remote) }
            }.surfaceRow()
            Section {
                Button("保存", systemImage: AirLiveSymbol.save.rawValue) {
                    guard let candidate else { return }
                    do {
                        try ledger.save(candidate, replacing: original)
                        feedback.show("账目已保存")
                        if let afterSave { afterSave() } else { dismiss() }
                    } catch { message = error.localizedDescription }
                }.disabled(candidate == nil || !ledger.readable || candidate == original)
                if original != nil {
                    Button("删除", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) { confirm = true }
                }
                if !ledger.readable { Text("账本无法读取，请解锁后重试。") }
                if !message.isEmpty { Text(message).font(.footnote) }
            }.surfaceRow()
        }.audioList().navigationTitle(original != nil ? "编辑支出" : scan == nil ? "记一笔" : "核对账目")
            .navigationBarTitleDisplayMode(.inline).scrollDismissesKeyboard(.interactively)
            .onAppear { if !ledger.readable { ledger.load() } }
            .actionPrompt("删除这笔支出？", isPresented: $confirm, action: "删除", icon: .trash, destructive: true) {
                guard let original else { return }
                do { try ledger.delete(original); dismiss() } catch { message = error.localizedDescription }
            }
    }
}
