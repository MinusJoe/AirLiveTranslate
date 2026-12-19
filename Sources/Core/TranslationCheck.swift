import Foundation

/// A local comparison of explicit details, never a prediction that the
/// rest of the translation is correct. Keep the exact source for review.
struct TranslationCheck: Equatable, Sendable {
    enum Concern: String, Equatable, Sendable {
        case money = "核对金额或币种"
        case timing = "核对日期或时间"
        case numbers = "核对数字"
        case negative = "核对否定含义"
    }

    struct Detail: Equatable, Sendable {
        let raw: String
        let kind: KeyInformationKind
        let value: String?
        let excluded: Bool
    }

    let original: [Detail]
    let translated: [Detail]
    let concerns: [Concern]

    init?(original sourceText: String, translated targetText: String, source: AppLanguage?, target: AppLanguage?) {
        guard !sourceText.isEmpty, !targetText.isEmpty, sourceText != targetText,
              sourceText.utf16.count <= 16_000, targetText.utf16.count <= 16_000,
              source == nil || source != target else { return nil }
        let a = Self.details(sourceText)
        let b = Self.details(targetText)
        guard !a.isEmpty || !b.isEmpty else { return nil }
        original = a
        translated = b
        var flags: [Concern] = []
        func values(_ list: [Detail], _ kind: KeyInformationKind) -> [String] {
            list.filter { $0.kind == kind }.compactMap(\.value).sorted()
        }
        let amountA = values(a, .amount), amountB = values(b, .amount)
        let numbersA = values(a, .number), numbersB = values(b, .number)
        // A currency glyph can be ambiguous (¥, 元). Compare the amount
        // independently; require explicit currency on both sides to flag a swap.
        let sumsA = amountA.map { String($0.dropFirst(3)) }.sorted()
        let sumsB = amountB.map { String($0.dropFirst(3)) }.sorted()
        if sumsA != sumsB || !Self.currenciesFit(amountA, amountB) { flags.append(.money) }
        if values(a, .dateTime) != values(b, .dateTime) { flags.append(.timing) }
        if numbersA != numbersB && !flags.contains(.money) && !flags.contains(.timing) { flags.append(.numbers) }
        if let source, let target, AppLanguage.eastAsianModelLanguages.contains(source),
           AppLanguage.eastAsianModelLanguages.contains(target) {
            let left = a.filter { $0.kind == .negation }, right = b.filter { $0.kind == .negation }
            // “150, not 50” and “50, not 150” have identical sets of amounts.
            let rejectedA = a.filter(\.excluded).compactMap(\.value).sorted()
            let rejectedB = b.filter(\.excluded).compactMap(\.value).sorted()
            if left.isEmpty != right.isEmpty || (!rejectedA.isEmpty && !rejectedB.isEmpty && rejectedA != rejectedB) {
                flags.append(.negative)
            }
        }
        concerns = flags
    }

    private static func currenciesFit(_ lhs: [String], _ rhs: [String]) -> Bool {
        // Match explicit codes first. A bare 元/¥ can cover one remaining
        // currency for the same value, not other amounts in the sentence.
        func grouped(_ list: [String]) -> [String: [String]] {
            Dictionary(grouping: list, by: { String($0.dropFirst(3)) }).mapValues { items in
                items.map { String($0.prefix(3)) }
            }
        }
        let a = grouped(lhs), b = grouped(rhs)
        for (sum, codes) in a {
            guard let other = b[sum], other.count == codes.count else { return false }
            var counts: [String: Int] = [:]
            var wildcards = 0
            for code in other {
                if code == "???" { wildcards += 1 } else { counts[code, default: 0] += 1 }
            }
            for code in codes where code != "???" {
                if counts[code, default: 0] > 0 { counts[code, default: 0] -= 1 }
                else if wildcards > 0 { wildcards -= 1 }
                else { return false }
            }
        }
        return true
    }

    /// A translated quotation can support a revision only through the same
    /// numeric fact. Never match an unrelated currency or a substring of a price.
    static func containsEquivalent(_ source: String, kind: KeyInformationKind, in quote: String) -> Bool {
        if kind == .amount {
            guard let original = ReferenceCurrency.mentions(in: source).first, original.raw == source else { return false }
            return ReferenceCurrency.mentions(in: quote).contains { $0.code == original.code && $0.amount == original.amount }
        }
        guard kind == .number || kind == .dateTime,
              let value = details(source).first(where: { $0.kind == kind })?.value else { return false }
        return details(quote).contains { $0.kind == kind && $0.value == value }
    }

    private static func details(_ text: String) -> [Detail] {
        let spans = KeyInformationHighlighter.highlights(in: text)
        var found: [(NSRange, Detail)] = []
        func add(_ range: NSRange, kind: KeyInformationKind, amountKey: String? = nil) {
            guard let span = Range(range, in: text) else { return }
            let raw = String(text[span]).trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = raw.precomposedStringWithCompatibilityMapping.lowercased()
            let value: String?
            switch kind {
            case .amount:
                value = amountKey ?? quantity(normalized).map { currency(normalized) + $0 }
            case .number:
                value = quantity(normalized).map { $0 + (normalized.contains("%") ? "%" : "") }
            case .dateTime:
                value = timeKey(normalized)
            case .negation:
                // “Room No. 202” is not a negative statement.
                if normalized == "no", String(text[span.upperBound...].prefix(10))
                    .range(of: #"^[.．]\s*(?:[A-Za-z]{0,3})[0-9０-９]"#, options: .regularExpression) != nil { return }
                value = nil
            }
            let before = String(text[..<span.lowerBound].suffix(14)).lowercased()
            let excluded = kind != .negation && before.range(of: #"(?:\bnot|\bno|不是|并非|並非|不要)\s*$"#,
                                                               options: .regularExpression) != nil
            found.append((range, Detail(raw: raw, kind: kind, value: value, excluded: excluded)))
        }
        for match in spans { add(match.range, kind: match.kind) }
        for money in ReferenceCurrency.mentions(in: text) {
            found.removeAll { ($0.1.kind == .amount || $0.1.kind == .number) &&
                NSIntersectionRange($0.0, money.range) == $0.0 }
            guard !found.contains(where: { NSIntersectionRange($0.0, money.range).length > 0 }) else { continue }
            add(money.range, kind: .amount, amountKey: money.code + NSDecimalNumber(decimal: money.amount).stringValue)
        }
        // Include commonly missed negatives and short flight / gate codes.
        // Respect boundaries already claimed by the subtitle highlighter.
        let bounds = NSRange(text.startIndex..., in: text)
        for (regex, kind) in extras {
            for match in regex.matches(in: text, range: bounds) {
                if kind == .dateTime {
                    found.removeAll { ($0.1.kind == .number || $0.1.kind == .dateTime) &&
                        NSIntersectionRange($0.0, match.range) == $0.0 }
                }
                guard !found.contains(where: { NSIntersectionRange($0.0, match.range).length > 0 }) else { continue }
                add(match.range, kind: kind)
            }
        }
        return found.sorted { $0.0.location < $1.0.location }.map { $0.1 }
    }

    private static let extras: [(NSRegularExpression, KeyInformationKind)] = {
        let word = "(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand)"
        let patterns: [(String, KeyInformationKind)] = [
            (#"(?i)\b"# + word + "(?:[ -]+(?:and[ -]+)?" + word + #"){0,7}\s+(?:dollars?|euros?|pounds?|yen)\b"#, .amount),
            (#"(?i)\b(?:without|none|non-refundable|nonrefundable)\b|不可退|不退款|不退|不包括|不含|不提供|无须|不必|不支持|不允许|できず|含まれない|아니|않|없|금지|못|(?<!\p{L})안(?!\p{L})"#, .negation),
            (#"(?i)(?<![a-z0-9])[a-z]{1,3}\d{1,5}(?![a-z0-9])"#, .number),
            (#"(?i)(?<![0-9０-９])(?:上午|下午|晚上|凌晨|早上|午前|午後)?\s*[0-9０-９]{1,2}[:：][0-9０-９]{2}(?:[:：][0-9０-９]{2})?(?:\s*(?:a\.?m\.?|p\.?m\.?))?(?![0-9０-９])"#, .dateTime),
            (#"(?i)(?<![\p{L}\d])(?:1[0-2]|0?[1-9])\s*(?:a\.?m\.?|p\.?m\.?)(?![a-z])"#, .dateTime)
        ]
        return patterns.compactMap { pattern, kind in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (regex, kind)
        }
    }()

    /// Source editing needs the literal detail even when its numeric value
    /// cannot be interpreted. Keep these matches in addition to the original
    /// highlighter spans rather than resolving overlaps for display.
    static func protectedSupplements(in normalized: String) -> [String] {
        let bounds = NSRange(normalized.startIndex..., in: normalized)
        var facts = ReferenceCurrency.mentions(in: normalized).map {
            "money:" + $0.code + ":" + NSDecimalNumber(decimal: $0.amount).stringValue
        }
        for (regex, kind) in extras {
            for match in regex.matches(in: normalized, range: bounds) {
                guard let range = Range(match.range, in: normalized) else { continue }
                let raw = String(normalized[range].filter { !$0.isWhitespace })
                // A trailing sentence period can belong to "PM." or "P.M.".
                let key = kind == .dateTime ? raw.replacingOccurrences(of: ".", with: "") : raw
                facts.append("extra-\(kind.rawValue):\(key)")
            }
        }
        return facts
    }

    private static func currency(_ text: String) -> String {
        let aliases = [("USD", ["usd", "$", "dollar", "美元", "美金"]), ("EUR", ["eur", "€", "欧元", "歐元"]),
                       ("GBP", ["gbp", "£", "pound", "英镑", "英鎊"]), ("JPY", ["jpy", "yen", "日元", "日圆", "日圓", "円"]),
                       ("CNY", ["rmb", "cny", "人民币", "人民幣"])]
        for (code, names) in aliases where names.contains(where: { text.contains($0) }) { return code }
        return "???"
    }

    private static func quantity(_ raw: String) -> String? {
        let text = raw.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "−", with: "-")
        if let range = text.range(of: #"[0-9]+(?:\.[0-9]+)?"#, options: .regularExpression) {
            let digits = String(text[range])
            let letters = text.prefix { $0.isASCII && $0.isLetter }
            if !letters.isEmpty, letters.count <= 3, currency(text) == "???", text == String(letters) + digits {
                return String(letters) + digits
            }
            let sign = text.contains("-") ? "-" : ""
            guard digits.contains(".") else { return sign + digits }
            var result = digits
            while result.last == "0" { result.removeLast() }
            if result.last == "." { result.removeLast() }
            return sign + result
        }
        if text.first?.isASCII == true && text.first?.isLetter == true { return spokenAmount(text) }
        guard let range = text.range(of: #"[零〇一二两兩三四五六七八九十百千]+"#, options: .regularExpression),
              !text.contains("万"), !text.contains("萬"), !text.contains("亿"), !text.contains("億") else { return nil }
        return hanNumber(String(text[range]))
    }

    /// Parse only explicit price phrases, so unrelated words like “one”
    /// in “this one” cannot become verification warnings.
    private static func spokenAmount(_ text: String) -> String? {
        let small = ["zero","one","two","three","four","five","six","seven","eight","nine","ten",
                     "eleven","twelve","thirteen","fourteen","fifteen","sixteen","seventeen","eighteen","nineteen"]
        let tens = ["twenty","thirty","forty","fifty","sixty","seventy","eighty","ninety"]
        var total = 0, group = 0, previous = 0
        let words = text.split { $0.isWhitespace || $0 == "-" }.dropLast()
        guard !words.isEmpty else { return nil }
        for word in words {
            if word == "and" { continue }
            if let n = small.firstIndex(of: String(word)) {
                guard previous == 0 || (previous >= 20 && n < 10) else { return nil }
                group += n
                previous = n
            } else if let n = tens.firstIndex(of: String(word)), previous == 0 {
                previous = (n + 2) * 10
                group += previous
            } else if word == "hundred", (1...9).contains(group) {
                group *= 100
                previous = 0
            } else if word == "thousand", group > 0, total == 0 {
                total = group * 1000
                group = 0
                previous = 0
            } else { return nil }
        }
        return String(total + group)
    }

    private static func hanNumber(_ value: String) -> String? {
        let digits: [Character: Int] = ["〇": 0, "零": 0, "一": 1, "二": 2, "两": 2, "兩": 2,
                                        "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let scales: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
        guard !value.isEmpty, value.count <= 16 else { return nil }
        if value.allSatisfy({ digits[$0] != nil }) { return value.compactMap { digits[$0].map(String.init) }.joined() }
        var total = 0, previous = 10_000
        var digit: Int?
        for char in value {
            if let number = digits[char] { digit = number }
            else if let scale = scales[char], scale < previous {
                total += (digit ?? 1) * scale
                previous = scale
                digit = nil
            } else { return nil }
        }
        return String(total + (digit ?? 0))
    }

    private static func timeKey(_ raw: String) -> String? {
        let text = raw.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: "")
        let words = ["today": "today", "今天": "today", "今日": "today", "tomorrow": "tomorrow",
                     "明天": "tomorrow", "明日": "tomorrow", "yesterday": "yesterday", "昨天": "yesterday", "昨日": "yesterday"]
        if let match = words[text] { return match }
        let days = [["monday","周一","週一","月曜日"], ["tuesday","周二","週二","火曜日"], ["wednesday","周三","週三","水曜日"],
                    ["thursday","周四","週四","木曜日"], ["friday","周五","週五","金曜日"], ["saturday","周六","週六","土曜日"],
                    ["sunday","周日","週日","日曜日"]]
        if let index = days.firstIndex(where: { $0.contains(text) }) { return "weekday" + String(index) }
        let units = text.split { !$0.isNumber && !"零〇一二两兩三四五六七八九十百千".contains($0) }
            .compactMap { quantity(String($0)).flatMap(Int.init) }
        guard let first = units.first else { return nil }
        if text.contains(":") || text.hasSuffix("am") || text.hasSuffix("pm") ||
            text.contains("点") || text.contains("點") || text.contains("時") {
            var hour = first
            let afternoon = ["pm","下午","晚上","午後"].contains { text.contains($0) }
            let morning = ["am","上午","凌晨","午前"].contains { text.contains($0) }
            if afternoon && hour < 12 { hour += 12 }
            if morning && hour == 12 { hour = 0 }
            let minute = units.count > 1 ? units[1] : (text.contains("半") ? 30 : 0)
            let second = units.count > 2 ? units[2] : 0
            guard hour < 24, minute < 60, second < 60 else { return nil }
            return "time\(hour):\(minute):\(second)"
        }
        if units.count == 3 { return "date\(first)-\(units[1])-\(units[2])" }
        if text.contains("月"), units.count == 2 { return "date\(first)-\(units[1])" }
        let months = ["jan","feb","mar","apr","may","jun","jul","aug","sep","oct","nov","dec"]
        if let index = months.firstIndex(where: { text.contains($0) }) {
            return units.count == 2 ? "date\(units[1])-\(index + 1)-\(first)" : "date\(index + 1)-\(first)"
        }
        return nil
    }
}
