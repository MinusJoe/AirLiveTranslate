import Foundation

/// Presentation only. Neither the source text nor the translated sentence
/// is changed or fed back into translation, synthesis or meeting minutes.
struct ReferenceConversion: Equatable, Sendable {
    let original: String
    let result: String
    let note: String
    let needsRate: Bool

    static func references(in text: String, book: ReferenceRateBook,
                           now: Date = Date(), localZone: TimeZone = .current) -> [Self] {
        guard !text.isEmpty, text.utf16.count <= 16_000, text.contains(where: \.isNumber) else { return [] }
        var found: [(NSRange, Self)] = []
        let bounds = NSRange(text.startIndex..., in: text)
        func add(_ item: Self, at range: NSRange) {
            guard !found.contains(where: { NSIntersectionRange($0.0, range).length > 0 }) else { return }
            found.append((range, item))
        }
        if book.moneyEnabled {
            for money in ReferenceCurrency.mentions(in: text).prefix(16) where money.code != book.target {
                guard let range = Range(money.range, in: text), standalone(range, in: text) else { continue }
                let item: Self
                switch book.quote(from: money.code, at: now) {
                case .ready(let rate, let date, let manual):
                    let amount = NSDecimalNumber(decimal: money.amount * rate).doubleValue
                    let precision = ["JPY", "KRW", "VND"].contains(book.target) ? 0 : 2
                    let value = number(amount, precision: precision) + " " + book.target
                    let day = dateText(date, zone: manual ? localZone : utc, time: false)
                    item = Self(original: money.raw, result: "≈ " + value,
                                note: (manual ? "手动汇率 · " : "欧洲央行 · ") + day, needsRate: false)
                case .missing:
                    item = Self(original: money.raw, result: "缺少 \(money.code) → \(book.target) 汇率",
                                note: "可下载或手动填写", needsRate: true)
                case .expired(let day):
                    item = Self(original: money.raw, result: "\(money.code) 汇率已过期",
                                note: "上次参考日 " + dateText(day, zone: utc, time: false), needsRate: true)
                }
                add(item, at: money.range)
            }
        }
        if book.unitsEnabled, let units {
            for hit in units.matches(in: text, range: bounds).prefix(16) {
                guard let range = Range(hit.range, in: text), standalone(range, in: text),
                      let numeric = Range(hit.range(at: 1), in: text),
                      let unit = Range(hit.range(at: 2), in: text),
                      let value = ReferenceCurrency.decimal(String(text[numeric])),
                      let converted = convert(NSDecimalNumber(decimal: value).doubleValue, unit: String(text[unit])) else { continue }
                add(Self(original: String(text[range]), result: "≈ " + number(converted.0) + " " + converted.1,
                         note: "单位换算", needsRate: false), at: hit.range)
            }
        }
        if book.timesEnabled, let times {
            for hit in times.matches(in: text, range: bounds).prefix(16) {
                if let result = clock(hit, text: text, now: now, local: localZone) { add(result, at: hit.range) }
            }
        }
        return Array(found.sorted { $0.0.location < $1.0.location }.prefix(12).map { $0.1 })
    }

    private static func standalone(_ range: Range<String.Index>, in text: String) -> Bool {
        let before = String(text[..<range.lowerBound].suffix(28))
        let after = String(text[range.upperBound...].prefix(28))
        guard before.range(of: #"(?i)(?:[+＋\-−－~/～–—]|\d\s*(?:至|到|to)|\d\s+\d{0,2}|每小时|每小時|\bminus|负|負)\s*$"#,
                           options: .regularExpression) == nil else { return false }
        return after.range(of: #"(?i)^\s*(?:[/／²³%％]|per\b|an? hour|每|[–—~～-]\s*\d|to\s+\d|(?:万|萬|亿|億|thousand|million|billion))"#,
                           options: .regularExpression) == nil
    }

    private static let units: NSRegularExpression? = {
        let labels = [
            #"(?:°\s*[cf]|℃|℉|(?:degrees?\s+)?(?:celsius|fahrenheit)|摄氏度|華氏度|华氏度|攝氏度)"#,
            #"(?:square\s+(?:feet|foot|met(?:er|re)s?)|sq\.?\s*(?:ft|m)\.?|ft[²2]|m[²2]|sqm|平方米|平米|平方英尺|平方公尺|公顷|hectares?|acres?|英亩)"#,
            #"(?:kilomet(?:er|re)s?|km|公里|千米|miles?|mi|英里|met(?:er|re)s?|米|公尺|feet|foot|ft|英尺|inches|inch|英寸|centimet(?:er|re)s?|cm|厘米|公分)"#,
            #"(?:kilograms?|kg|公斤|千克|lbs?|磅|grams?|克|ounces?|oz|盎司)"#
        ]
        return try? NSRegularExpression(pattern: ReferenceCurrency.numberStart + "(" + ReferenceCurrency.number +
            ")\\s*(" + labels.joined(separator: "|") + #")(?![a-z0-9²³])"#, options: .caseInsensitive)
    }()

    private static func convert(_ value: Double, unit: String) -> (Double, String)? {
        let key = unit.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace && $0 != "." }
        guard value.isFinite else { return nil }
        switch key {
        case "°f", "fahrenheit", "degreefahrenheit", "degreesfahrenheit", "华氏度", "華氏度":
            return value >= -459.67 ? ((value - 32) * 5 / 9, "°C") : nil
        case "°c", "celsius", "degreecelsius", "degreescelsius", "摄氏度", "攝氏度":
            return value >= -273.15 ? (value * 9 / 5 + 32, "°F") : nil
        default: break
        }
        guard value >= 0 else { return nil }
        switch key {
        case "mi", "mile", "miles", "英里": return (value * 1.609344, "km")
        case "km", "kilometer", "kilometers", "kilometre", "kilometres", "公里", "千米": return (value / 1.609344, "mi")
        case "feet", "foot", "ft", "英尺": return (value * 0.3048, "m")
        case "meter", "meters", "metre", "metres", "米", "公尺": return (value / 0.3048, "ft")
        case "inch", "inches", "英寸": return (value * 2.54, "cm")
        case "cm", "centimeter", "centimeters", "centimetre", "centimetres", "厘米", "公分": return (value / 2.54, "in")
        case "lb", "lbs", "磅": return (value * 0.45359237, "kg")
        case "kg", "kilogram", "kilograms", "千克", "公斤": return (value / 0.45359237, "lb")
        case "oz", "ounce", "ounces", "盎司": return (value * 28.349523125, "g")
        case "gram", "grams", "克": return (value / 28.349523125, "oz")
        case "squarefeet", "squarefoot", "sqft", "ft2", "平方英尺": return (value * 0.09290304, "m²")
        case "squaremeters", "squaremeter", "squaremetres", "squaremetre", "sqm", "m2", "平方米", "平米", "平方公尺":
            return (value / 0.09290304, "ft²")
        case "acre", "acres", "英亩": return (value * 0.40468564224, "ha")
        case "hectare", "hectares", "公顷": return (value / 0.40468564224, "acres")
        default: return nil
        }
    }

    private static func number(_ value: Double, precision: Int = 2) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = precision
        if value != 0, abs(value) < pow(10.0, -Double(precision)) {
            formatter.usesSignificantDigits = true
            formatter.maximumSignificantDigits = 3
        }
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static let utc = TimeZone(secondsFromGMT: 0) ?? .current
    static func dateText(_ date: Date, zone: TimeZone, time: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = time ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// Avoid ambiguous time-zone abbreviations (notably CST and IST). A date
    /// is interpreted in the stated source zone, including at midnight.
    private static let times = try? NSRegularExpression(pattern:
        #"(?<![a-z0-9:./-])(?:(\d{4}-\d{2}-\d{2})[T ])?(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\s*(UTC|GMT|JST|KST|Z)(?:([+\-])(\d{1,2})(?::?(\d{2}))?)?(?![a-z0-9:]|\s*[+\-]\d)"#,
        options: .caseInsensitive)

    private static func clock(_ hit: NSTextCheckingResult, text: String, now: Date, local: TimeZone) -> Self? {
        func group(_ index: Int) -> String? { Range(hit.range(at: index), in: text).map { String(text[$0]) } }
        guard let raw = group(0), var hour = group(2).flatMap(Int.init),
              let zone = group(5)?.uppercased(), group(3) != nil || group(4) != nil else { return nil }
        let minute = group(3).flatMap(Int.init) ?? 0
        if let marker = group(4)?.lowercased() {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (marker == "pm" ? 12 : 0)
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var offset = (zone == "JST" || zone == "KST") ? 540 : 0
        if let sign = group(6) {
            guard zone == "UTC" || zone == "GMT", let hours = group(7).flatMap(Int.init) else { return nil }
            let minutes = group(8).flatMap(Int.init) ?? 0
            guard minutes < 60, hours * 60 + minutes <= 840 else { return nil }
            offset = (hours * 60 + minutes) * (sign == "-" ? -1 : 1)
        }
        guard let source = TimeZone(secondsFromGMT: offset * 60) else { return nil }
        if group(1) == nil {
            guard text.range(of: #"(?i)明天|昨天|后天|明日|昨日|后日|明晚|下周|周[一二三四五六日天]|星期|tomorrow|yesterday|next\s+|\b[a-z]+day\b|\d[/-]\d|\d月|\d日|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s+\d"#,
                             options: .regularExpression) == nil else { return nil }
        }
        let date = group(1) ?? dateText(now, zone: source, time: false)
        let value = date + String(format: " %02d:%02d", hour, minute)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = source
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        guard let instant = formatter.date(from: value), formatter.string(from: instant) == value,
              local.secondsFromGMT(for: instant) != offset * 60 else { return nil }
        return Self(original: raw, result: "→ " + dateText(instant, zone: local, time: true),
                    note: (group(1) == nil ? "按来源地今天 · " : "") + "本机时间 " + local.identifier, needsRate: false)
    }
}
