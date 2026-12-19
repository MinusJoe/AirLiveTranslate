import Foundation

enum SpendCategory: String, Codable, CaseIterable, Sendable {
    case food = "餐饮", ride = "交通", lodging = "住宿", shopping = "购物", leisure = "游玩", other = "其他"

    var icon: String {
        switch self {
        case .food: "fork.knife"
        case .ride: "car"
        case .lodging: "bed.double"
        case .shopping: "bag"
        case .leisure: "ticket"
        case .other: "receipt"
        }
    }

    static func guess(_ text: String) -> Self {
        let patterns: [(Self, String)] = [
            (.ride, "taxi|uber|grab|metro|railway|transit|train|parking|toll|rental car|地铁|出租|打车|高速|交通|空港|タクシー|택시|주차"),
            (.food, "restaurant|coffee|café|cafe|kitchen|ramen|pizza|dining|bistro|bakery|餐厅|餐饮|咖啡|寿司|焼肉|食堂|ラーメン|レストラン|카페|식당"),
            (.lodging, "hotel|lodging|hostel|resort|motel|酒店|住宿|宾馆|旅館|ホテル|호텔"),
            (.leisure, "museum|admission|zoo|theme park|cinema|景区|门票|博物館|入場|입장"),
            (.shopping, "store|market|mart|mall|pharmacy|department|shop|超市|商场|药店|便利店|コンビニ|ストア|薬局|백화점|편의점")
        ]
        let input = String(text.prefix(8_000)).lowercased()
        return patterns.first { input.range(of: $0.1, options: .regularExpression) != nil }?.0 ?? .other
    }
}

struct ScannedPrice: Identifiable, Hashable, Sendable {
    let id: Int
    let line: String
    let lineNumber: Int
    let amount: Decimal
    var currency: String?
    let symbol: String?
    var needsCurrency = false
    let total: Bool

    // A bare dollar sign or yen/yuan sign has no unique ISO currency.
    func resolved(using selected: String) -> String? {
        if needsCurrency { return nil }
        if let currency { return currency }
        switch symbol {
        case "¥": return ["JPY", "CNY"].contains(selected) ? selected : nil
        case "$": return ["USD", "CAD", "AUD", "HKD", "SGD", "TWD", "NZD", "MXN", "ARS", "CLP", "COP"].contains(selected) ? selected : nil
        default: return selected
        }
    }
}

/// Menu prices and receipt totals have different priorities. Never persist OCR text.
struct PriceScan: Equatable, Sendable {
    let choices: [ScannedPrice]
    let category: SpendCategory
    // Retain nearby conditions and product names in memory until the user leaves the scan.
    let menuLines: [String]
    private static let aliases: [String: String] = {
        var map: [String: String] = [:]
        for code in Set(Locale.commonISOCurrencyCodes).union(ReferenceCurrency.codes) {
            map[code] = code
            for name in ReferenceCurrency.aliases[code] ?? [] {
                map[name.precomposedStringWithCompatibilityMapping.uppercased()] = code
            }
        }
        map["元"] = "CNY"
        return map
    }()
    private static let money: NSRegularExpression? = {
        let tokens = (Array(aliases.keys) + ["$", "¥"]).sorted { $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        // Commas, dots, apostrophes and thin spaces are checked again by parseNumber.
        let marker = "(?:" + tokens + ")"
        let number = #"[0-9]+(?:[.,'][0-9]+| [0-9]{3}(?![0-9]))*"#
        return try? NSRegularExpression(pattern:
            #"(?<![A-Z0-9.,/+\-])(?<![0-9]:)("# + marker + #")?\s*("# + number + #")\s*("# + marker + #")?(?![A-Z0-9%:/+\-]|[.,][0-9])"#,
            options: .caseInsensitive)
    }()
    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func parseNumber(_ raw: String) -> Decimal? {
        var text = raw
        if matches(text, #"^[0-9]{1,3}([ '.,])[0-9]{3}(?:\1[0-9]{3})*(?:[.,][0-9]{1,2})?$"#) {
            guard let separator = text.first(where: { !$0.isNumber }) else { return nil }
            let cleaned = text.filter { $0 != separator }
            if text.filter({ $0 == separator }).count > 1,
               text.split(separator: separator).last?.count != 3 { return nil }
            text = cleaned
        }
        guard matches(text, #"^[0-9]{1,12}(?:[.,][0-9]{1,2})?$"#),
              let value = Decimal(string: text.replacingOccurrences(of: ",", with: "."),
                                  locale: Locale(identifier: "en_US_POSIX")), value > 0 else { return nil }
        return value
    }

    static func lines(_ blocks: [VisualTextBlock]) -> [String] {
        let sorted = blocks.prefix(500).sorted { ($0.box?.midY ?? 0) < ($1.box?.midY ?? 0) }
        var rows: [[VisualTextBlock]] = []
        for block in sorted {
            if let box = block.box, let row = rows.last?.first?.box,
               abs(row.midY - box.midY) < min(row.height, box.height) * 0.58 {
                rows[rows.count - 1].append(block)
            } else { rows.append([block]) }
        }
        return rows.map { row in
            row.sorted { ($0.box?.minX ?? 0) < ($1.box?.minX ?? 0) }.map(\.original).joined(separator: "  ")
        }
    }

    init(lines: [String], receipt: Bool) {
        var prices: [ScannedPrice] = []
        var input: [String] = []
        for line in lines.prefix(500) {
            for part in line.prefix(4_000).split(whereSeparator: { $0.isNewline }) {
                input.append(String(part.prefix(240)).precomposedStringWithCompatibilityMapping)
                if input.count == 500 { break }
            }
            if input.count == 500 { break }
        }
        menuLines = receipt ? [] : Array(input.prefix(120))
        category = SpendCategory.guess(input.joined(separator: "\n"))
        guard let pattern = Self.money else { choices = []; return }
        var pendingTotal = false
        for (index, line) in input.enumerated() {
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "−", with: "-")
            guard !value.isEmpty else { continue }
            let excluded = Self.matches(value, #"sub[\s-]*total|小[計计]|소계|找零|找[銭錢]|お釣|割引|折扣|优惠|잔돈|거스름|(?:^|\s)(?:vat|tax|discount|change|cash tendered|refund|savings|tip)\b|税額|消费税|消費税額|税额|返金|退款"#)
            let hasTotal = Self.matches(value, #"\b(?:grand total|total(?:e)?|amount due|balance due|to pay|net payable|montant|gesamt(?:betrag)?|summe|importe)\b|合[计計]|总[额计价]|總[額計價]|实[付收]|實[付收]|应付|應付|お会計|請求金額|お支払|합계|총액|결제금액|ยอดรวม"#)
            let total = !excluded && (hasTotal || pendingTotal)
            pendingTotal = false
            if receipt && excluded { continue }
            if Self.matches(value, #"(?i)^(?:tel|phone|order\s*(?:no|#)|card\s*(?:no|#)|invoice\s*(?:no|#)|ref\s*[:#]|電話|电话|订单号|卡号|流水号|交易编号|批准号|승인번호)"#) { continue }
            let start = prices.count
            for match in pattern.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
                func part(_ n: Int) -> String? {
                    Range(match.range(at: n), in: value).map { String(value[$0]) }
                }
                guard let raw = part(2), let number = Self.parseNumber(raw),
                      let location = Range(match.range(at: 2), in: value) else { continue }
                let before = value[..<location.lowerBound].trimmingCharacters(in: .whitespaces)
                let after = value[location.upperBound...].trimmingCharacters(in: .whitespaces)
                let markerStart = Range(match.range(at: 1), in: value)?.lowerBound ?? location.lowerBound
                let lead = value[..<markerStart].trimmingCharacters(in: .whitespaces)
                guard !after.hasPrefix("%"), !before.hasSuffix("-"), !lead.hasSuffix("-"),
                      !lead.hasSuffix("(") || !after.hasSuffix(")"),
                      !before.hasSuffix("#"), !before.hasSuffix("/"), !after.hasPrefix("/") else { continue }
                let tags = [part(1), part(3)].compactMap { $0?.uppercased() }
                let codes = Set(tags.compactMap { Self.aliases[$0] })
                guard codes.count <= 1 else { continue }
                let symbol = tags.first { $0 == "$" || $0 == "¥" }
                if tags.isEmpty {
                    let standalone = before.isEmpty && after.isEmpty
                    let formatted = raw.contains(".") || raw.contains(",")
                    guard raw.filter(\.isNumber).count <= 9, !raw.hasPrefix("00"),
                          total || standalone || formatted || (after.isEmpty && raw.count >= 2 && !receipt) else { continue }
                    if !total && Self.matches(value, #"\d[./:-]\d{1,2}[./:-]\d|\b(?:tel|phone|date|time|qty|table|room|points)\b|数量|日時|日期|桌号|桌號"#) { continue }
                }
                prices.append(ScannedPrice(id: prices.count, line: value, lineNumber: index + 1, amount: number, currency: codes.first,
                                           symbol: symbol, total: total))
            }
            pendingTotal = hasTotal && !excluded && prices.count == start
        }
        if receipt {
            // An unmarked total can inherit one explicit currency from this receipt.
            // Mixed-currency bills require confirmation instead of guessing.
            let explicit = Set(prices.compactMap(\.currency))
            if let only = explicit.first {
                for i in prices.indices where prices[i].currency == nil {
                    if explicit.count == 1 && prices[i].resolved(using: only) == only {
                        prices[i].currency = only
                    } else { prices[i].needsCurrency = true }
                }
            }
            prices.sort { $0.total != $1.total ? $0.total : ($0.total ? $0.id > $1.id : $0.id < $1.id) }
        }
        choices = Array(prices.prefix(80))
    }
}

struct TripExpense: Identifiable, Equatable, Codable, Sendable {
    struct Conversion: Equatable, Codable, Sendable {
        let target: String
        let rate: Decimal
        let day: Date
        let provider: String

        init(target: String, quote: TravelRates.Quote) {
            self.target = target
            rate = quote.multiplier
            day = quote.day
            provider = quote.source
        }
    }
    var id = UUID()
    var date = Date()
    var category: SpendCategory
    var amount: Decimal
    var currency: String
    var note = ""
    var conversion: Conversion?
    var sharing: TravelShare?

    private static let allowed = Set(Locale.commonISOCurrencyCodes).union(ReferenceCurrency.codes)
    var valid: Bool {
        guard Self.allowed.contains(currency), amount > 0, amount < 1_000_000_000_000, note.count <= 120 else { return false }
        guard sharing?.valid != false else { return false }
        guard let conversion else { return true }
        return conversion.rate > 0 && conversion.rate < 1_000_000_000 && conversion.target != currency &&
            Self.allowed.contains(conversion.target) && conversion.provider.count <= 40
    }

    func cost(in target: String) -> Decimal? {
        if target == currency { return amount }
        guard let conversion, conversion.target == target else { return nil }
        return amount * conversion.rate
    }

    struct Summary {
        var total: Decimal = 0
        var withoutConversion = 0
        var byCategory: [SpendCategory: Decimal] = [:]
        init(_ records: [TripExpense], target: String) {
            for record in records {
                guard let cost = record.cost(in: target) else { withoutConversion += 1; continue }
                total += cost
                byCategory[record.category, default: 0] += cost
            }
        }
    }
}
