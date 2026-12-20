import Foundation

/// A hint about two values explicitly spoken aloud. The transcript remains
/// authoritative. Both values and the cue are slices of the original text.
struct SpokenRevision: Identifiable, Equatable, Sendable {
    let id: UUID
    let previousID: UUID
    let oldValue: String
    let newValue: String
    let marker: String
    let kind: KeyInformationKind
    var sameLine: Bool { previousID == id }

    /// Pass only the immediate predecessor from the same meeting. Never look
    /// through an intervening question, speaker change, or withdrawn line.
    static func detect(previous: MeetingLine?, current: MeetingLine) -> Self? {
        guard usable(current), let values = Grammar.values else { return nil }
        let original = current.original
        let previous = previous.flatMap { adjacent($0, current) ? $0 : nil }
        if let cut = cueRange(in: original) {
            let before = String(original[..<cut.lowerBound])
            let after = String(original[cut.upperBound...])
            let marker = String(original[cut])
            guard !isQuestion(original), !after.isEmpty else { return nil }
            if let old = detail(in: before, using: values) {
                return compare(old, before: before, after: after, marker: marker,
                               previousID: current.id, currentID: current.id, values: values)
            }
            guard let previous, leadIns.contains(compact(before)), !isQuestion(previous.original),
                  let old = detail(in: previous.original, using: values) else { return nil }
            return compare(old, before: previous.original, after: after, marker: marker,
                           previousID: previous.id, currentID: current.id, values: values)
        }
        // Speech recognition may put the cue at the end of the earlier line.
        guard let previous else { return nil }
        let prior = previous.original
        guard let cut = cueRange(in: prior), compact(String(prior[cut.upperBound...])).isEmpty,
              !isQuestion(original), !isQuestion(prior) else { return nil }
        let before = String(prior[..<cut.lowerBound])
        guard let old = detail(in: before, using: values) else { return nil }
        return compare(old, before: before, after: original, marker: String(prior[cut]),
                       previousID: previous.id, currentID: current.id, values: values)
    }

    private static func cueRange(in text: String) -> Range<String.Index>? {
        if let cue = Grammar.cues?.matches(in: text, range: NSRange(text.startIndex..., in: text)).last {
            return Range(cue.range, in: text)
        }
        // In "不是三点是四点" the second 是 is a cue only because
        // the earlier value was expressly negated. ASR may omit commas.
        guard text.contains("是"), text.contains("不") || text.contains("非"),
              let negative = text.range(of: #"不是|并非|並非"#, options: .regularExpression) else { return nil }
        return text.range(of: "是", range: negative.upperBound..<text.endIndex)
    }

    private static func usable(_ line: MeetingLine) -> Bool {
        guard line.isIncoming, !line.replacedInReading, !line.original.isEmpty, line.original.utf16.count <= 800 else { return false }
        guard let speaker = line.participant else { return true }
        let name = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !line.separateReadingTurn && name != "我" && name != "对方" && name != "中文发言"
            && !["unknown", "unidentified", "speaker unknown"].contains(name.lowercased())
            && !["待确认", "未确认", "多人", "填写", "未知"].contains(where: { name.contains($0) })
    }

    private static func adjacent(_ old: MeetingLine, _ current: MeetingLine) -> Bool {
        guard old.id != current.id, usable(old), old.participant == current.participant,
              let source = current.sourceLanguage, old.sourceLanguage == source else { return false }
        let gap = current.time.timeIntervalSince(old.time)
        return gap.isFinite && (0...10).contains(gap)
    }

    private enum Form: Int { case amount = 1, clock, day, quantity }
    private struct Detail {
        let raw: String
        let form: Form
        let unit: String
        let prefix: String
        let suffix: String
        var plain: Bool { form == .quantity && unit.isEmpty }
    }

    /// The long forms go first, so an amount, date or clock time cannot be
    /// split into independent numbers. Reject lists instead of guessing a pair.
    private static func detail(in text: String, using pattern: NSRegularExpression) -> Detail? {
        let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard let last = matches.last, matches.count <= 2, let cut = Range(last.range, in: text) else { return nil }
        if matches.count == 2 {
            // A day may qualify a time ("tomorrow at 3 pm"). It cannot
            // qualify another date or an unrelated price.
            guard last.range(at: 2).location != NSNotFound,
                  matches[0].range(at: 3).location != NSNotFound,
                  let day = Range(matches[0].range, in: text),
                  ["", "at"].contains(compact(String(text[day.upperBound..<cut.lowerBound]))) else { return nil }
        }
        guard let index = (1...4).first(where: { last.range(at: $0).location != NSNotFound }),
              let form = Form(rawValue: index) else { return nil }
        let unit = Range(last.range(at: 5), in: text).map {
            String(text[$0]).precomposedStringWithCompatibilityMapping.lowercased()
        } ?? ""
        return Detail(raw: String(text[cut]), form: form, unit: unit,
                      prefix: String(text[..<cut.lowerBound]), suffix: String(text[cut.upperBound...]))
    }

    private static let leadIns: Set<String> = ["", "oh", "uh", "um", "wait", "ohwait", "嗯", "啊", "ええと", "あ"]
    private static let bridges: Set<String> = [
        "", "its", "itis", "itwas", "itshouldbe", "thatshouldbe", "itsat", "itisat", "at", "on",
        "itison", "itson", "for", "the", "makeit", "是", "是要", "应该是", "應該是", "应为", "應為",
        "是到", "改为", "改為", "改成", "正しくは", "ええと", "は"
    ]
    private static let endings: Set<String> = [
        "", "please", "thanks", "thankyou", "instead", "sharp", "only", "exactly", "才对", "才對",
        "整", "的", "了", "才是", "谢谢", "謝謝", "です", "でした", "になります", "にしてください",
        "でお願いします", "に変更します", "お願いします", "입니다", "이에요", "예요"
    ]

    private static func compare(_ old: Detail, before: String, after: String, marker: String,
                                previousID: UUID, currentID: UUID, values: NSRegularExpression) -> Self? {
        guard let new = detail(in: after, using: values) else { return nil }
        let earlierTail = compact(old.suffix)
        let latestTail = compact(new.suffix)
        // A repeated short predicate carries its own topic evidence
        // ("三点出发，不对，四点出发"). Do not accept a different predicate.
        let repeated = earlierTail == latestTail && !earlierTail.isEmpty && earlierTail.count <= 18
        guard repeated || (["", "です", "でした", "だ", "に", "の", "で"].contains(earlierTail)
                           && endings.contains(latestTail)) else { return nil }
        let incoming = compact(new.prefix)
        let outgoing = compact(old.prefix)
        guard bridges.contains(incoming) || (!incoming.isEmpty && incoming == outgoing),
              !isList(before), !isList(after) else { return nil }
        // Contrast without a prior explicit negation is just a conjunction.
        let cue = compact(marker)
        if cue == "but" && old.prefix.range(of: #"(?i)\bnot\s*$"#, options: .regularExpression) == nil { return nil }
        if ["而是", "是"].contains(cue), !outgoing.hasSuffix("不是") && !outgoing.hasSuffix("并非") &&
            !outgoing.hasSuffix("並非") { return nil }
        if ["不是", "并非", "並非"].contains(where: { outgoing.hasSuffix($0) }),
           !["而是", "是"].contains(cue) { return nil }
        guard old.form == new.form || old.plain || new.plain else { return nil }
        if (old.form == .day) != (new.form == .day) { return nil }
        if !old.unit.isEmpty && !new.unit.isEmpty,
           singular(old.unit) != singular(new.unit) { return nil }
        if old.plain, !new.plain, !outgoing.isEmpty, !bridges.contains(outgoing) {
            // "Room 3, actually four nights" changes subject.
            if old.prefix.range(of: #"(?i)\b(?:room|gate|flight|table|platform|bus|train|seat)\s*(?:is|number|no\.?)?\s*$|(?:房间|房間|房号|房號|登机口|登機口|部屋|座席)(?:是|为|為)?\s*$"#,
                                options: .regularExpression) != nil { return nil }
        }
        let kind: KeyInformationKind
        switch old.plain ? new.form : old.form {
        case .amount: kind = .amount
        case .clock, .day: kind = .dateTime
        case .quantity: kind = .number
        }
        let retainCurrency = old.form == .amount && new.form == .amount
        guard identity(old, retainCurrency: retainCurrency) != identity(new, retainCurrency: retainCurrency) else { return nil }
        return Self(id: currentID, previousID: previousID, oldValue: old.raw, newValue: new.raw,
                    marker: marker, kind: kind)
    }

    private static func compact(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func singular(_ unit: String) -> String {
        unit.hasSuffix("s") ? String(unit.dropLast()) : unit
    }

    private static func isQuestion(_ text: String) -> Bool {
        text.range(of: #"(?i)[?？]|^\s*(?:how|what|which|why|when|where|who|whether|can|could|would|should|did|does|do|is|are|was|were)\b|是不是|是否|吗|嗎|么[。！]?$|(?:です|ます|でしょう|なの)か[。！]?$"#,
                   options: .regularExpression) != nil
    }

    private static func isList(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:or|either|versus|between|plus|also|another|alternatively)\b|或者|还是|還是|另外|加上|または|あるいは|もしくは"#,
                   options: .regularExpression) != nil
    }

    /// Equivalent spellings are not a change. Normalization is used only
    /// for comparison, never for the strings shown or passed to the caller.
    private static func identity(_ value: Detail, retainCurrency: Bool) -> String {
        var key = value.raw.precomposedStringWithCompatibilityMapping.lowercased()
        if value.form == .day {
            return key.replacingOccurrences(of: "/", with: "-").filter { !$0.isWhitespace }
        }
        if !value.unit.isEmpty { key = String(key.dropLast(value.unit.count)) }
        key = key.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        if value.form == .amount {
            if let money = ReferenceCurrency.mentions(in: value.raw).first, money.raw == value.raw {
                return (retainCurrency ? money.code.lowercased() : "") + NSDecimalNumber(decimal: money.amount).stringValue
            }
            for (code, names) in Grammar.money {
                if let label = names.first(where: { key.hasPrefix($0) || key.hasSuffix($0) }) {
                    let quantity = key.replacingOccurrences(of: label, with: "").trimmingCharacters(in: .whitespaces)
                    return (retainCurrency ? code : "") + numberKey(quantity)
                }
            }
        }
        if value.form == .clock {
            key = key.replacingOccurrences(of: ".", with: "")
            let am = ["am", "上午", "凌晨", "早上", "午前"].contains { key.contains($0) }
            let pm = ["pm", "下午", "晚上", "午後"].contains { key.contains($0) }
            key = key.replacingOccurrences(of: #"上午|下午|晚上|凌晨|早上|午前|午後|am|pm|o['’]?clock|分|钟|鐘"#,
                                           with: "", options: .regularExpression)
            let parts = key.split { ":点點時".contains($0) }
                .map { numberKey(String($0).trimmingCharacters(in: .whitespaces)) }
            guard let first = parts.first, var hour = Int(first) else { return key }
            if am && hour == 12 { hour = 0 }
            if pm && hour < 12 { hour += 12 }
            let minute = parts.count < 2 ? "0" : (parts[1] == "半" ? "30" : parts[1])
            return "clock\(hour):\(minute):\(parts.count < 3 ? "0" : parts[2])"
        }
        return numberKey(key)
    }

    private static func numberKey(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "−", with: "-")
        if text.allSatisfy({ $0.isNumber || ".+-".contains($0) }),
           let number = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) {
            return NSDecimalNumber(decimal: number).stringValue
        }
        if let han = hanValue(text) { return han }
        var total = 0
        for word in text.split(whereSeparator: { $0.isWhitespace || $0 == "-" }) {
            if word == "and" { continue }
            if word == "hundred" { total *= 100 }
            else if let n = Grammar.digitNames[String(word)] { total += n }
            else { return text }
        }
        return String(total)
    }

    private static func hanValue(_ text: String) -> String? {
        guard !text.isEmpty, text.count <= 12 else { return nil }
        var sum = 0, limit = 10_000
        var digits = ""
        for token in text {
            if let n = Grammar.hanDigits[token] { digits += String(n) }
            else if let place = Grammar.places[token], place < limit {
                guard digits.isEmpty || (Int(digits) ?? 10) < 10 else { return nil }
                sum += (Int(digits) ?? 1) * place
                limit = place
                digits = ""
            } else { return nil }
        }
        return String(sum + (Int(digits) ?? 0))
    }

    private enum Grammar {
        static let hanDigits: [Character: Int] = ["零":0,"〇":0,"一":1,"二":2,"两":2,"兩":2,"三":3,
                                                 "四":4,"五":5,"六":6,"七":7,"八":8,"九":9]
        static let places: [Character: Int] = ["十":10, "百":100, "千":1_000]
        static let digitNames: [String: Int] = {
            let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                         "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
            let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
            var result = Dictionary(uniqueKeysWithValues: small.enumerated().map { ($0.element, $0.offset) })
            for (i, word) in tens.enumerated() { result[word] = (i + 2) * 10 }
            return result
        }()
        static let money = [
            ("usd", ["usd","$","dollars","dollar","美元","美金"]), ("eur", ["eur","€","euros","euro","欧元","歐元"]),
            ("gbp", ["gbp","£","pounds","pound","英镑","英鎊"]), ("jpy", ["jpy","yen","日元","日圓","円"]),
            ("cny", ["cny","rmb","人民币","人民幣","块钱","塊錢","块","塊"]), ("cent", ["cents","cent"]),
            ("yuan", ["元"]), ("yen-symbol", ["¥"])
        ]

        static let cues: NSRegularExpression? = {
            let english = #"(?:i(?:['’]m| am) sorry|sorry|actually|i mean(?:t)?|i should say|make that|correction|let me correct that|scratch that|or rather|no(?=\s*[,，—-]))"#
            let local = #"(?:说错了|說錯了|我说错了|我說錯了|口误|口誤|不对|不對|对不起|對不起|抱歉|更正一下|更正为|更正為|更正|纠正一下|應該是|应该是|其實是|其实是|改成|改为|改為|正しくは|すみません|ごめんなさい|失礼しました|間違えました|訂正します|訂正|ではなくて|ではなく|じゃなくて|じゃなく|いや|いえ)"#
            let korean = #"(?:정정합니다|정정할게요|잘못 말했어요)"#
            let cue = #"(?:(?<![a-z])\#(english)(?![a-z])|\#(local)|\#(korean))"#
            let pattern = #"\#(cue)(?:[\s,，、.。—-]*\#(cue)){0,2}|(?<![a-z])but(?![a-z])|而是"#
            return try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        }()

        static let values: NSRegularExpression? = {
            let single = #"(?:one|two|three|four|five|six|seven|eight|nine)"#
            let small = #"(?:(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(?:[ -]+\#(single))?|zero|\#(single)|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen)"#
            let words = #"(?:\#(single)\s+hundred(?:\s+(?:and\s+)?\#(small))?|\#(small))"#
            let digits = #"[0-9０-９]"#
            let number = #"[+\-−]?(?:\#(digits){1,3}(?:[,，]\#(digits){3}){1,3}|\#(digits){1,15})(?:[.．]\#(digits){1,4})?"#
            let han = #"[零〇一二两兩三四五六七八九十百千万萬億亿]{1,12}"#
            let count = #"(?:\#(number)|\#(words)|\#(han))"#
            let priced = #"(?:\#(han)[点點]\#(han)|\#(count))"#
            let currency = ReferenceCurrency.tokenPattern
            let price = #"(?:(?:\#(currency)|USD|EUR|GBP|JPY|CNY|RMB|[$＄€£¥￥])\s*\#(priced)|\#(priced)\s*(?:\#(currency)|USD|EUR|GBP|JPY|CNY|RMB|dollars?|euros?|pounds?|yen|cents?|美元|美金|人民币|人民幣|日元|日圓|欧元|歐元|英镑|英鎊|块钱|塊錢|块|塊|元|円))"#
            let hour = #"(?:\#(digits){1,2}|\#(han))"#
            let meridian = #"(?:am|pm|a\.m\.?|p\.m\.?)"#
            let clock = #"(?:(?:上午|下午|晚上|凌晨|早上|午前|午後)?(?:\#(digits){1,2}[:：]\#(digits){2}(?:[:：]\#(digits){2})?(?:\s*\#(meridian))?|\#(hour)(?:点|點|時)(?:半|\#(hour)分)?(?:钟|鐘)?)|(?:\#(digits){1,2}|\#(small))\s*(?:\#(meridian)|o['’]?clock))"#
            let month = #"(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"#
            let date = #"(?:\#(digits){4}[-/]\#(digits){1,2}[-/]\#(digits){1,2}|\#(month)\s+\#(digits){1,2}(?:st|nd|rd|th)?(?:,?\s+\#(digits){4})?|\#(digits){1,2}(?:st|nd|rd|th)?\s+\#(month)(?:\s+\#(digits){4})?|(?:next\s+)?(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)|today|tomorrow|(?:\#(count)年)?\#(hour)月\#(hour)(?:号|號|日)|\#(hour)(?:号|號|日)|(?:下|这|這)?(?:周|週|星期|礼拜|禮拜)[一二三四五六日天]|[月火水木金土日]曜日|今天|明天|后天|後天|今日|明日|明後日)"#
            let unit = #"(?:rooms?|nights?|days?|weeks?|months?|years?|hours?|minutes?|guests?|people|tickets?|passengers?|percent|[%％]|间|間|晚|人|名|位|张|張|天|泊|个|個|小时|小時|分钟|分鐘)"#
            let pattern = #"(?<![a-z0-9０-９])(?:(\#(price))|(\#(clock))|(\#(date))|((?:[a-z]{1,3}\#(digits){1,5}|\#(count))(?:\s*(\#(unit)))?))(?![a-z0-9０-９])"#
            return try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        }()
    }
}
