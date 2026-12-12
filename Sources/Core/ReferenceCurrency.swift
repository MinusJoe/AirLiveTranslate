import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Shared by the local travel converter, evidence linking and literal review.
/// An unqualified $, ¥ or 元 never chooses a currency for the user.
enum ReferenceCurrency {
    static let aliases: [String: [String]] = [
        "CNY": ["RMB", "人民币", "人民幣", "Chinese yuan"],
        "USD": ["US$", "美元", "美金", "US dollars", "US dollar"],
        "EUR": ["€", "欧元", "歐元", "euros", "euro", "ユーロ", "유로"],
        "GBP": ["£", "英镑", "英鎊", "pounds sterling", "pound sterling"],
        "JPY": ["円", "日元", "日圓", "日圆", "日币", "日幣", "yen", "Japanese yen"],
        "KRW": ["₩", "￦", "韩元", "韓元", "韩币", "韓幣", "원", "Korean won"],
        "HKD": ["HK$", "港元", "港币", "港幣", "Hong Kong dollars", "Hong Kong dollar"],
        "TWD": ["NT$", "新台币", "新臺幣", "新台幣", "台币", "台幣", "臺幣"],
        "SGD": ["SG$", "新加坡元", "新币", "新幣", "Singapore dollars", "Singapore dollar"],
        "AUD": ["AU$", "A$", "澳元", "澳币", "澳幣", "Australian dollars", "Australian dollar"],
        "CAD": ["CA$", "C$", "加元", "加币", "加幣", "Canadian dollars", "Canadian dollar"],
        "NZD": ["NZ$", "新西兰元", "紐西蘭元"], "THB": ["฿", "泰铢", "泰銖", "baht"],
        "INR": ["₹", "印度卢比"], "IDR": ["印尼盾"], "MYR": ["林吉特", "马币", "馬幣"],
        "VND": ["₫", "越南盾"], "PHP": ["₱", "菲律宾比索"], "CHF": ["瑞士法郎"],
        "BRL": ["R$", "巴西雷亚尔"], "MXN": ["MX$", "墨西哥比索"], "AED": ["迪拉姆"],
        "CZK": [], "DKK": [], "HUF": [], "PLN": [], "RON": [], "SEK": [], "ISK": [],
        "NOK": [], "TRY": ["₺"], "ILS": ["₪"], "ZAR": []
    ]
    static let codes = aliases.keys.sorted()
    static let common = ["CNY", "USD", "JPY", "KRW", "HKD", "EUR", "GBP", "TWD", "SGD", "AUD", "CAD", "THB"]
    static let choices = common + codes.filter { !common.contains($0) }
    static func label(_ code: String) -> String {
        let name = Locale(identifier: "zh-Hans").localizedString(forCurrencyCode: code) ?? code
        return name == code ? code : "\(name) · \(code)"
    }

    private static let codeMap: [String: String] = {
        var table: [String: String] = [:]
        for (code, labels) in aliases {
            for name in labels + [code] { table[name.precomposedStringWithCompatibilityMapping.lowercased()] = code }
        }
        return table
    }()

    static let tokenPattern: String = {
        let names = codeMap.keys.sorted { $0.count > $1.count }
        let alternatives = names.map { name in
            name == "try" ? "(?-i:TRY)" : NSRegularExpression.escapedPattern(for: name)
        }
        return "(?:" + alternatives.joined(separator: "|") + "|￦)(?![a-z])"
    }()

    /// Exclude malformed groupings and partial values such as the 50 in
    /// "12,50", the 1 in "1.200,00", or the 10 in "10–15 USD".
    static let number = #"[+＋\-−－]?(?:[0-9０-９]{1,3}(?:[,，][0-9０-９]{3}){1,3}|[0-9０-９]{1,12})(?:[.．][0-9０-９]{1,4})?"#
    static let numberStart = #"(?<![a-z0-9０-９_+＋\-−－–—])(?<![0-9０-９][.,，．])"#
    static let numberEnd = #"(?![a-z0-9０-９万萬亿億千百％%]|[.,，．][0-9０-９])"#

    struct Mention: Equatable, Sendable {
        let raw: String
        let range: NSRange
        let code: String
        let amount: Decimal
    }

    private static let pattern = try? NSRegularExpression(
        pattern: numberStart + "(?:([+＋\\-−－]?)(" + tokenPattern + ")\\s*(" + number + ")" + numberEnd +
            "|(" + number + ")\\s*(" + tokenPattern + "))",
        options: .caseInsensitive)

    static func decimal(_ value: String) -> Decimal? {
        let plain = value.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: "")
        return Decimal(string: plain, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func mentions(in text: String) -> [Mention] {
        guard let pattern, !text.isEmpty, text.utf16.count <= 16_000, text.contains(where: \.isNumber) else { return [] }
        let bounds = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: bounds).compactMap { match in
            let prefix = match.range(at: 2).location != NSNotFound
            guard let range = Range(match.range, in: text),
                  let name = Range(match.range(at: prefix ? 2 : 5), in: text),
                  let numeric = Range(match.range(at: prefix ? 3 : 4), in: text),
                  let code = codeMap[String(text[name]).precomposedStringWithCompatibilityMapping.lowercased()],
                  var amount = decimal(String(text[numeric])) else { return nil }
            if prefix, let sign = Range(match.range(at: 1), in: text), !sign.isEmpty {
                guard text[numeric].first?.isNumber == true else { return nil }
                if "-−－".contains(text[sign.lowerBound]) { amount = -amount }
            }
            return Mention(raw: String(text[range]), range: match.range, code: code, amount: amount)
        }
    }
}

/// The dates below are either the ECB reference *day* (UTC midnight)
/// or the time at which the user entered a rate for one specific pair.
struct ReferenceRateBook: Codable, Equatable, Sendable {
    struct Manual: Codable, Equatable, Sendable {
        let multiplier: Decimal
        let entered: Date
    }
    struct Table: Codable, Equatable, Sendable {
        let day: Date
        let fetched: Date
        let perEuro: [String: Decimal]
    }
    enum Quote: Equatable, Sendable {
        case ready(multiplier: Decimal, date: Date, manual: Bool)
        case missing
        case expired(Date)
    }

    static let maximumAge: TimeInterval = 7 * 86_400
    var target = "CNY"
    var moneyEnabled = true
    var unitsEnabled = true
    var timesEnabled = true
    var table: Table?
    private(set) var overrides: [String: Manual] = [:]

    static func fresh(_ date: Date, at now: Date) -> Bool {
        (0...maximumAge).contains(now.timeIntervalSince(date))
    }

    static func parseRate(_ raw: String) -> Decimal? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^[0-9]{1,8}(?:\.[0-9]{1,10})?$"#, options: .regularExpression) != nil,
              let value = ReferenceCurrency.decimal(text), value > 0 else { return nil }
        return value
    }

    mutating func setManual(_ raw: String, from code: String, now: Date = Date()) throws {
        guard code != target, ReferenceCurrency.codes.contains(code), ReferenceCurrency.codes.contains(target),
              let value = Self.parseRate(raw) else {
            throw PipelineError.message("请输入正数，最多 8 位整数和 10 位小数。")
        }
        overrides[code + target] = Manual(multiplier: value, entered: now)
    }

    mutating func removeManual(from code: String) { overrides.removeValue(forKey: code + target) }
    func manual(from code: String) -> Manual? { overrides[code + target] }

    func quote(from code: String, at now: Date = Date()) -> Quote {
        guard code != target, ReferenceCurrency.codes.contains(code), ReferenceCurrency.codes.contains(target) else {
            return .missing
        }
        let manual = manual(from: code)
        if let manual, manual.multiplier > 0, Self.fresh(manual.entered, at: now) {
            return .ready(multiplier: manual.multiplier, date: manual.entered, manual: true)
        }
        if let table, let from = table.perEuro[code], let to = table.perEuro[target], from > 0, to > 0 {
            if Self.fresh(table.day, at: now) {
                return .ready(multiplier: to / from, date: table.day, manual: false)
            }
            return .expired(max(table.day, manual?.entered ?? table.day))
        }
        if let manual { return .expired(manual.entered) }
        return .missing
    }

    func hasRate(for code: String, at now: Date = Date()) -> Bool {
        if code == target { return ReferenceCurrency.codes.contains(code) }
        if case .ready = quote(from: code, at: now) { return true }
        return false
    }
}

/// Accept only a single public daily table. Never overwrite a valid cache
/// with an HTML error page, a malformed currency, a partial or stale download.
final class ECBReferenceReader: NSObject, XMLParserDelegate {
    static let maximumBytes = 128 * 1024
    private var day: Date?
    private var rates: [String: Decimal] = ["EUR": 1]
    private var depth = 0
    private var dayDepth: Int?
    private var rejected = false
    private static let invalid = PipelineError.message("未获得有效的欧洲央行参考汇率，保留原有数据。")

    static func read(_ data: Data, now: Date = Date()) throws -> ReferenceRateBook.Table {
        guard data.count <= maximumBytes, let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw invalid }
        let reader = ECBReferenceReader()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(), parser.parserError == nil, !reader.rejected, reader.depth == 0,
              let day = reader.day, day <= now,
              ["USD", "CNY", "JPY", "KRW", "HKD"].allSatisfy({ reader.rates[$0] != nil }) else { throw invalid }
        guard ReferenceRateBook.fresh(day, at: now) else {
            throw PipelineError.message("发布日已超过七天，未替换本机汇率。")
        }
        return .init(day: day, fetched: now, perEuro: reader.rates)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        depth += 1
        guard depth <= 8, !Task.isCancelled else { reject(parser); return }
        guard name == "Cube", namespaceURI == "http://www.ecb.int/vocabulary/2002-08-01/eurofxref" else { return }
        if let raw = attributes["time"] {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(secondsFromGMT: 0)
            format.dateFormat = "yyyy-MM-dd"
            guard day == nil, let date = format.date(from: raw), format.string(from: date) == raw else {
                reject(parser); return
            }
            day = date
            dayDepth = depth
        } else if attributes["currency"] != nil || attributes["rate"] != nil {
            guard let dayDepth, depth == dayDepth + 1, let code = attributes["currency"], code.count == 3,
                  code.allSatisfy({ $0.isASCII && $0.isUppercase }), rates[code] == nil,
                  let raw = attributes["rate"], let value = ReferenceRateBook.parseRate(raw) else {
                reject(parser); return
            }
            rates[code] = value
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if dayDepth == depth { dayDepth = nil }
        depth -= 1
    }
    private func reject(_ parser: XMLParser) {
        rejected = true
        parser.abortParsing()
    }
}
