import SwiftUI

extension AssistantTravelQuery {
    private static let cityIDs: [String: String] = {
        var result = [String: String]()
        for (zone, label) in TravelTimeZones.cities {
            for city in label.components(separatedBy: " · ") { result[city] = zone }
        }
        return result
    }()

    static func local(_ text: String) -> Self? { parse(text, cities: cityIDs) }

    @MainActor
    func response(now: Date = Date()) -> String {
        func amount(_ value: Decimal) -> String { value.formatted(.number.precision(.fractionLength(0...6))) }
        func money(_ value: Decimal, _ code: String) -> String { code + " " + travelMoney(value, currency: code) }
        switch self {
        case .map(let address):
            return "地点 · " + address + "\n确认译文后可在地图中搜索或查看路线。"
        case .reminder(let title):
            return "提醒草稿 · " + title + "\n请在倒计时页选择日期、时间和提前量。"
        case let .expense(value, code, note):
            return "记账草稿 · " + money(value, code) + (note.isEmpty ? "" : " · " + note)
        case let .exchange(value, from, to):
            // Read the current cache even if the Tools tab refreshed while this panel was closed.
            let table = TravelRateStore().table
            guard let quote = table.quote(from: from, to: to, book: ConversionStore.shared.book, now: now) else {
                return "暂无 \(from) → \(to) 的有效汇率。请打开旅行工具，获取汇率或设置手动汇率后重试。"
            }
            return "\(money(value, from)) ≈ \(money(value * quote.multiplier, to))\n\(quote.source) · \(TravelRates.dayFormatter.string(from: quote.day))"
        case let .unit(value, pair, reversed):
            let units = pair.rawValue.components(separatedBy: " / ")
            let result = pair.converted(value, reversed: reversed)
            return "\(amount(value)) \(units[reversed ? 1 : 0]) ≈ \(amount(result)) \(units[reversed ? 0 : 1])"
        case let .split(value, code, tip, people):
            guard let split = TravelCalculator.split(value, tip: tip, people: people) else { return "请检查金额与人数。" }
            return "\(people) 人平分，每人约 \(money(split.each, code))\n含 \(tip)% 小费，共 \(money(split.total, code))"
        case let .tax(price, code, rate, share, fee):
            guard let tax = TaxEstimate(price: price, rate: rate, share: share, fee: fee) else { return "请检查税率和手续费。" }
            return "预计退回 \(money(tax.refund, code))，实付 \(money(tax.net, code))\n按含税价、税率 \(amount(rate))%、可退 \(amount(share))%、手续费 \(money(fee, code)) 估算。"
        case let .time(first, second):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_Hans_CN")
            formatter.dateFormat = "MM月dd日 HH:mm"
            func clock(_ zone: TimeZone) -> String {
                formatter.timeZone = zone
                return "\(TravelTimeZones.name(zone.identifier))  \(formatter.string(from: now)) · \(TravelTimeZones.offset(zone, at: now))"
            }
            guard let a = TimeZone(identifier: first) else { return "找不到该时区。" }
            guard let second, let b = TimeZone(identifier: second) else { return clock(a) }
            let minutes = abs(a.secondsFromGMT(for: now) - b.secondsFromGMT(for: now)) / 60
            let tail = minutes % 60 == 0 ? "" : " \(minutes % 60) 分钟"
            return "\(clock(a))\n\(clock(b))\n当前相差 \(minutes / 60) 小时" + tail
        }
    }
}

struct AssistantDraftDestination: View {
    let query: AssistantTravelQuery
    @StateObject private var ledger = TripLedger()
    @StateObject private var rates = TravelRateStore()
    @AppStorage("travel.exchange.to") private var target = "CNY"

    var body: some View {
        switch query {
        case .map(let text): TravelMapView(query: text)
        case .reminder(let title): DepartureView(draft: title)
        case let .expense(value, code, note):
            ExpenseEditor(remote: rates, ledger: ledger, currency: code, target: target,
                          category: SpendCategory.guess(note), suggestedAmount: value, suggestedNote: note)
                .onAppear { ledger.load() }
        default: EmptyView()
        }
    }
}
