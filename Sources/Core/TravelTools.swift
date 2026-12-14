import Foundation

enum TravelCalculator {
    // Reject grouped and partial pasted amounts rather than guessing the separator.
    static func amount(_ raw: String, locale: Locale = .current, signed: Bool = false) -> Decimal? {
        let separator = locale.decimalSeparator ?? "."
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "−", with: "-")
        guard clean.count <= 20, !clean.isEmpty, signed || !clean.hasPrefix("-") else { return nil }
        if separator != ".", clean.contains(".") { return nil }
        let number = clean.replacingOccurrences(of: separator, with: ".")
        guard number.range(of: #"^-?(?:[0-9]{1,12}(?:\.[0-9]{0,6})?|\.[0-9]{1,6})$"#,
                           options: .regularExpression) != nil else { return nil }
        return Decimal(string: number, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func split(_ bill: Decimal, tip: Int, people: Int) -> (total: Decimal, each: Decimal)? {
        guard bill >= 0, (0...100).contains(tip), (1...100).contains(people) else { return nil }
        let total = bill * Decimal(100 + tip) / 100
        return (total, total / Decimal(people))
    }

    enum UnitPair: String, CaseIterable {
        case distance = "英里 / 公里", weight = "磅 / 千克", temperature = "华氏度 / 摄氏度"
        case height = "英尺 / 米", volume = "美制加仑 / 升", size = "英寸 / 厘米"

        func converted(_ value: Decimal, reversed: Bool) -> Decimal {
            let factor: Decimal
            switch self {
            case .temperature: return reversed ? value * 9 / 5 + 32 : (value - 32) * 5 / 9
            case .distance: factor = 1_609_344 / Decimal(1_000_000)
            case .weight: factor = 45_359_237 / Decimal(100_000_000)
            case .height: factor = 3048 / Decimal(10_000)
            case .volume: factor = 3_785_411_784 / Decimal(1_000_000_000)
            case .size: factor = 254 / Decimal(100)
            }
            return reversed ? value / factor : value * factor
        }
    }
}

struct TravelRates: Sendable {
    struct Rate: Equatable, Sendable {
        let perEuro: Decimal
        let day: Date
    }
    struct Quote: Equatable, Sendable {
        let multiplier: Decimal
        let day: Date
        let source: String
    }

    private struct Row: Decodable {
        let base: String
        let quote: String
        let rate: Decimal
        let date: String
    }

    private(set) var rates: [String: Rate] = [:]
    static var dayFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }

    // Reference days have no time component. A local calendar day may
    // already have started while UTC is still on the previous date.
    static func current(_ day: Date, at now: Date, zone: TimeZone = .current) -> Bool {
        if day <= now { return ReferenceRateBook.fresh(day, at: now) }
        return day <= now.addingTimeInterval(TimeInterval(max(0, zone.secondsFromGMT(for: now))))
    }

    // One public table covers both directions. Dates can differ across central banks.
    static func read(_ data: Data, at now: Date = Date()) throws -> Self {
        let invalid = PipelineError.message("汇率表无效，保留原有数据。")
        guard data.count <= ECBReferenceReader.maximumBytes,
              let rows = try? JSONDecoder().decode([Row].self, from: data), rows.count <= 512 else { throw invalid }
        let formatter = dayFormatter
        let currencies = Set(Locale.commonISOCurrencyCodes).union(ReferenceCurrency.codes)
        var result = Self()
        for row in rows {
            guard row.base == "EUR" else { throw invalid }
            guard currencies.contains(row.quote), row.quote != "EUR" else { continue }
            guard row.rate > 0, row.rate < 1_000_000_000, row.rate >= 1 / Decimal(1_000_000_000),
                  let day = formatter.date(from: row.date), formatter.string(from: day) == row.date,
                  result.rates[row.quote] == nil else { throw invalid }
            guard day <= now.addingTimeInterval(86_400) else { continue }
            result.rates[row.quote] = Rate(perEuro: row.rate, day: day)
        }
        guard let newest = result.rates.values.map(\.day).filter({ $0 <= now }).max() ?? result.rates["USD"]?.day else { throw invalid }
        result.rates["EUR"] = Rate(perEuro: 1, day: newest)
        return result
    }

    func canReplace(_ previous: Self, now: Date = Date()) -> Bool {
        guard rates.count >= 30, let usd = rates["USD"], Self.current(usd.day, at: now) else { return false }
        for (code, old) in previous.rates where Self.current(old.day, at: now) {
            guard let new = rates[code], new.day >= old.day else { return false }
        }
        return true
    }

    func quote(from: String, to: String, book: ReferenceRateBook, now: Date = Date()) -> Quote? {
        guard from != to else { return nil }
        var local = book
        local.target = to
        var fallback: Quote?
        if case let .ready(rate, day, manual) = local.quote(from: from, at: now) {
            if manual { return Quote(multiplier: rate, day: day, source: "手动") }
            fallback = Quote(multiplier: rate, day: day, source: "欧洲央行")
        }
        local.target = from
        if case let .ready(inverse, day, true) = local.quote(from: to, at: now) {
            return Quote(multiplier: 1 / inverse, day: day, source: "手动")
        }
        guard let a = rates[from], let b = rates[to] else { return fallback }
        guard (from == "EUR" || Self.current(a.day, at: now)), (to == "EUR" || Self.current(b.day, at: now)) else { return fallback }
        let day = from == "EUR" ? b.day : (to == "EUR" ? a.day : min(a.day, b.day))
        if let fallback, fallback.day > day { return fallback }
        return Quote(multiplier: b.perEuro / a.perEuro, day: day, source: "Frankfurter")
    }
}
