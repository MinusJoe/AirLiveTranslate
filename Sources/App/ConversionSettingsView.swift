import SwiftUI

@MainActor
struct ConversionSettingsView: View {
    @ObservedObject private var store = ConversionStore.shared
    @State private var editingManual = false
    @State private var refreshTask: Task<Void, Never>?
    init() {}

    private func toggle(_ key: WritableKeyPath<ReferenceRateBook, Bool>) -> Binding<Bool> {
        Binding(get: { store.book[keyPath: key] }, set: { store.setEnabled($0, for: key) })
    }

    var body: some View {
        List {
            Section {
                Toggle(isOn: toggle(\.moneyEnabled)) { Label("货币", systemImage: "banknote") }
                if store.book.moneyEnabled {
                    Picker("换算为", selection: Binding(get: { store.targetCode }, set: store.selectTarget)) {
                        ForEach(ReferenceCurrency.choices, id: \.self) { code in
                            Text(ReferenceCurrency.label(code)).tag(code)
                        }
                    }
                }
                Toggle(isOn: toggle(\.unitsEnabled)) { Label("温度、距离、重量与面积", systemImage: "ruler") }
                Toggle(isOn: toggle(\.timesEnabled)) { Label("转换至本机时间", systemImage: AirLiveSymbol.records.rawValue) }
            } footer: {
                Text("按原文换算，仅供参考。单独的 $、¥ 和 CST 可能有多种含义，会跳过换算。")
            }.surfaceRow()

            if store.book.moneyEnabled {
                Section {
                    if let table = store.book.table {
                        LabeledContent("参考日", value: ReferenceConversion.dateText(table.day, zone: ReferenceConversion.utc, time: false))
                        LabeledContent("获取时间") {
                            Text(table.fetched.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                    Button {
                        refreshTask = Task { await store.refresh() }
                    } label: {
                        HStack {
                            Label(store.refreshing ? "正在更新" : "更新汇率", systemImage: "arrow.clockwise")
                            Spacer()
                            if store.refreshing { ProgressView().controlSize(.small) }
                        }
                    }.disabled(store.refreshing)
                    Text(store.offlineStatus).font(.footnote).foregroundStyle(AudioTheme.secondary)
                    if !store.notice.isEmpty { Text(store.notice).font(.footnote).foregroundStyle(AudioTheme.accent) }
                } header: {
                    Text("欧洲央行参考汇率")
                } footer: {
                    Text("点更新才下载整张公开汇率表，不发送金额或对话。超过 7 天的汇率不再用于换算。实际结算以支付机构为准。")
                }.surfaceRow()
                Section {
                    Button { editingManual = true } label: {
                        Label("手动填入汇率", systemImage: "plus")
                    }
                    ForEach(store.manualSources, id: \.self) { code in
                        if let rate = store.book.manual(from: code) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    let value = NSDecimalNumber(decimal: rate.multiplier).stringValue
                                    Text("1 \(code) = \(value) \(store.targetCode)").monospacedDigit()
                                    let stale = !ReferenceRateBook.fresh(rate.entered, at: Date())
                                    Text((stale ? "已过期 · " : "") + rate.entered.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(AudioTheme.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) { store.removeManual(from: code) } label: {
                                    Image(systemName: "trash").frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                                }.buttonStyle(.borderless).accessibilityLabel("删除 \(code) 手动汇率")
                            }
                        }
                    }
                } header: { Text("本机汇率") } footer: {
                    Text("有效的手动汇率优先，仅用于所填币对。过期后有可用的欧洲央行汇率时会自动使用。")
                }.surfaceRow()
            }
        }
        .audioList().font(.subheadline)
        .navigationTitle("参考换算").navigationBarTitleDisplayMode(.inline)
        .audioSheet(isPresented: $editingManual) { ManualRateEditor(store: store) }
        .onDisappear { refreshTask?.cancel() }
    }
}

@MainActor
private struct ManualRateEditor: View {
    @EnvironmentObject private var saveFeedback: SaveFeedback
    @ObservedObject var store: ConversionStore
    @Environment(\.dismiss) private var dismiss
    @State private var source: String
    @State private var amount = ""
    @State private var error = ""

    init(store: ConversionStore) {
        self.store = store
        _source = State(initialValue: store.targetCode == "JPY" ? "USD" : "JPY")
    }
    var body: some View {
        NavigationStack {
            Form {
                Picker("原币种", selection: $source) {
                    ForEach(ReferenceCurrency.choices.filter { $0 != store.targetCode }, id: \.self) { code in
                        Text(ReferenceCurrency.label(code)).tag(code)
                    }
                }
                Section {
                    HStack {
                        Text("1 \(source) =")
                        TextField("汇率", text: $amount).keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing).monospacedDigit()
                        Text(store.targetCode)
                    }
                } footer: {
                    if !error.isEmpty { Text(error) }
                    else { Text("请输入 1 \(source) 可换得的 \(store.targetCode) 数量，不加千位分隔符。") }
                }
            }
            .audioList().navigationTitle("手动汇率").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: AirLiveSymbol.close.rawValue) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", systemImage: AirLiveSymbol.save.rawValue) {
                        do {
                            let value = Locale.current.decimalSeparator == ","
                                ? amount.replacingOccurrences(of: ",", with: ".") : amount
                            try store.setManual(value, from: source)
                            saveFeedback.show("汇率已保存")
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }.disabled(amount.isEmpty)
                }
            }
            .onChange(of: source, initial: true) { _, code in
                amount = store.book.manual(from: code).map { NSDecimalNumber(decimal: $0.multiplier).stringValue } ?? ""
                error = ""
            }
        }
    }
}

/// Only the in-memory rate book and the confirmed source are read here.
/// Rendering or scrolling over a price can never start a network request.
@MainActor
struct ConversionReferenceRow: View {
    let text: String
    @ObservedObject private var store = ConversionStore.shared
    @Environment(\.timeZone) private var zone
    @Environment(\.scenePhase) private var phase
    @State private var expanded = false
    @State private var showSettings = false
    @State private var output: (Key, [ReferenceConversion])?
    private struct Key: Hashable, Sendable {
        let text: String
        let revision: UUID
        let zone: TimeZone
        let active: Bool
    }
    init(text: String) { self.text = text }

    var body: some View {
        let key = Key(text: text, revision: store.revision, zone: zone, active: phase == .active)
        VStack(alignment: .leading, spacing: 4) {
            if let output, output.0 == key, let first = output.1.first {
                Button {
                    if first.needsRate && output.1.count == 1 { showSettings = true }
                    else { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: first.needsRate ? "exclamationmark.circle" : "arrow.left.arrow.right")
                        Text(verbatim: first.original + " " + first.result)
                            .monospacedDigit().lineLimit(2)
                        if output.1.count > 1 { Text("+\(output.1.count - 1)") }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(AudioTheme.accent)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(AudioTheme.accent.opacity(0.1), in: Capsule())
                    .frame(minHeight: 44)
                }.buttonStyle(.plain).accessibilityHint("查看参考换算和汇率设置")
                if expanded {
                    ForEach(output.1.indices, id: \.self) { i in
                        let item = output.1[i]
                        if i > 0 { Text(verbatim: item.original + " " + item.result).font(.footnote).monospacedDigit() }
                        Text(item.note).font(.caption).foregroundStyle(AudioTheme.secondary)
                    }
                    Button("换算设置") { showSettings = true }.font(.footnote).buttonStyle(.borderless)
                }
            }
        }
        .task(id: key) {
            output = nil
            expanded = false
            let book = store.book
            guard key.active, book.moneyEnabled || book.unitsEnabled || book.timesEnabled else { return }
            let task = Task.detached(priority: .utility) {
                ReferenceConversion.references(in: key.text, book: book, localZone: key.zone)
            }
            let values = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled && !values.isEmpty { output = (key, values) }
        }
        .audioSheet(isPresented: $showSettings) {
            NavigationStack {
                ConversionSettingsView().toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: AirLiveSymbol.confirm.rawValue) { showSettings = false } }
                }
            }
        }
    }
}
