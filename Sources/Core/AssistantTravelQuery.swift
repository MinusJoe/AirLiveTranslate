import Foundation

/// Only complete, unambiguous user questions are handled as local calculations.
/// Never parse an attachment, a previous answer or a model output as an action.
enum AssistantTravelQuery: Equatable {
    case exchange(Decimal, String, String)
    case split(Decimal, String, Int, Int)
    case tax(Decimal, String, Decimal, Decimal, Decimal)
    case unit(Decimal, TravelCalculator.UnitPair, Bool)
    case time(String, String?)
    case map(String)
    case reminder(String)
    case expense(Decimal, String, String)

    var title: String {
        switch self {
        case .exchange: return "汇率换算"
        case .split: return "分账与小费"
        case .tax: return "退税估算"
        case .unit: return "单位换算"
        case .time: return "世界时间"
        case .map: return "地图翻译"
        case .reminder: return "出行倒计时"
        case .expense: return "旅行记账"
        }
    }

    static let examples = ["10000日元换算成人民币", "120美元，3人平分，小费15%", "退税 11000日元 税率10% 可退100% 手续费300",
                           "86华氏度是多少摄氏度", "东京现在几点", "北京和伦敦时差",
                           "记账 1200日元 午餐", "地图翻译 东京站附近的药店", "提醒我 退房"]

    var isDraft: Bool {
        switch self {
        case .map, .reminder, .expense: return true
        default: return false
        }
    }

    /// A malformed tool command must not silently become an online message.
    static func expectsLocalInput(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let commands = ["地图翻译", "地图搜索", "导航到", "提醒我", "添加提醒", "出行倒计时",
                        "帮我记账", "记账", "记一笔", "分账", "平分", "退税估算"]
        if commands.contains(where: { text.hasPrefix($0) }) { return true }
        return text.hasPrefix("退税") && text.contains(where: \.isNumber)
    }

    private static let units: [(TravelCalculator.UnitPair, [String], [String])] = [
        (.distance, ["英里", "mile", "miles", "mi"], ["公里", "千米", "km"]),
        (.weight, ["磅", "lb", "lbs"], ["千克", "公斤", "kg"]),
        (.temperature, ["华氏度", "华氏", "°f"], ["摄氏度", "摄氏", "°c"]),
        (.height, ["英尺", "ft", "feet"], ["米", "m"]),
        (.volume, ["美制加仑", "美加仑", "usgal"], ["升", "l"]),
        (.size, ["英寸", "in", "inch"], ["厘米", "公分", "cm"])
    ]

    private static let currencies: [String: String] = {
        var codes = [String: String]()
        for code in Set(Locale.commonISOCurrencyCodes).union(ReferenceCurrency.codes) {
            for word in (ReferenceCurrency.aliases[code] ?? []) + [code] {
                codes[word.lowercased().replacingOccurrences(of: " ", with: "")] = code
            }
        }
        return codes
    }()

    // Only constant grammar strings are cached. Never cache a user's input.
    private static let patterns = NSCache<NSString, NSRegularExpression>()
    private static func match(_ pattern: String, _ text: String) -> [String]? {
        let key = pattern as NSString
        let regex: NSRegularExpression
        if let cached = patterns.object(forKey: key) { regex = cached }
        else {
            guard let compiled = try? NSRegularExpression(pattern: "^" + pattern + "$") else { return nil }
            patterns.setObject(compiled, forKey: key)
            regex = compiled
        }
        guard let result = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<result.numberOfRanges).map { n in
            Range(result.range(at: n), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static func money(_ text: String) -> (Decimal, String)? {
        let amount = #"([0-9]{1,12}(?:\.[0-9]{1,6})?|[0-9]{1,3}(?:,[0-9]{3}){1,3}(?:\.[0-9]{1,6})?)"#
        let currency = #"([^0-9.,+\-]{1,24})"#
        let parts: [String]
        if let forward = match(amount + currency, text) { parts = forward }
        else if let reverse = match(currency + amount, text) { parts = [reverse[1], reverse[0]] }
        else { return nil }
        guard let code = currencies[parts[1]], let value = ReferenceCurrency.decimal(parts[0]) else { return nil }
        return (value, code)
    }

    static func parse(_ input: String, cities: [String: String] = [:]) -> Self? {
        guard !input.isEmpty, input.utf8.count <= 512 else { return nil }
        let original = input.trimmingCharacters(in: .whitespacesAndNewlines)
        func argument(_ commands: [String]) -> String? {
            guard let command = commands.first(where: { original.hasPrefix($0) }) else { return nil }
            let body = String(original.dropFirst(command.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: " ：:\t"))
            return body.isEmpty ? nil : body
        }
        if let address = argument(["地图翻译", "地图搜索", "导航到"]), address.count <= 500 {
            return .map(address)
        }
        if let title = argument(["提醒我", "添加提醒", "出行倒计时"]), title.count <= 60 {
            return .reminder(title)
        }
        if let entry = argument(["帮我记账", "记账", "记一笔"]),
           let mention = ReferenceCurrency.mentions(in: entry).first,
           mention.amount > 0, mention.range.location == 0,
           let range = Range(mention.range, in: entry) {
            let note = String(entry[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,，、"))
            guard note.count <= 120, !note.contains(where: \.isNumber) else { return nil }
            return .expense(mention.amount, mention.code, note)
        }
        let text = input.precomposedStringWithCompatibilityMapping.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: " ?。！!\n\t"))
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: #"^(?:请问|帮我算一下|帮我算算|帮我算|请帮我算|算一下|换算一下)"#,
                                  with: "", options: .regularExpression)
        let join = #"(?:换算成|换算为|换算|兑换成|换成|换|等于|是|转为|转成|转|折合|到|=|→|to|多少|几)(?:多少|几)?"#
        if let parts = match(#"(-?[0-9]{1,12}(?:\.[0-9]{1,6})?)([a-z°\p{Han}]{1,6}?)"# + join +
                             #"([a-z°\p{Han}]{1,6})"#, text), let amount = ReferenceCurrency.decimal(parts[0]) {
            for (pair, left, right) in units where amount >= 0 || pair == .temperature {
                if left.contains(parts[1]), right.contains(parts[2]) { return .unit(amount, pair, false) }
                if right.contains(parts[1]), left.contains(parts[2]) { return .unit(amount, pair, true) }
            }
        }
        if let parts = match(#"(?:分账|平分)?(.+?)(?:[,、]|(?<![0-9]))([0-9]{1,3})(?:个)?人(?:平分|均分|分账|分摊|分)?(?:[,、]?(?:加|另加)?小费([0-9]{1,3})%)?(?:[,、]?每人(?:多少|付多少|多少钱))?"#, text),
           let (value, code) = money(parts[0]), let people = Int(parts[1]), (1...100).contains(people),
           let tip = Int(parts[2].isEmpty ? "0" : parts[2]), (0...100).contains(tip) {
            return .split(value, code, tip, people)
        }
        if let parts = match(#"(?:退税估算|退税)(.+?)[,、]?税率([0-9.]+)%(?:[,、]?可退([0-9.]+)%)?(?:[,、]?手续费([0-9.]+))?"#, text),
           let (price, code) = money(parts[0]) {
            let locale = Locale(identifier: "en_US_POSIX")
            guard let rate = TravelCalculator.amount(parts[1], locale: locale),
                  let share = TravelCalculator.amount(parts[2].isEmpty ? "100" : parts[2], locale: locale),
                  let fee = TravelCalculator.amount(parts[3].isEmpty ? "0" : parts[3], locale: locale),
                  TaxEstimate(price: price, rate: rate, share: share, fee: fee) != nil else { return nil }
            return .tax(price, code, rate, share, fee)
        }
        if let parts = match(#"(.+?)(?:和|与)(.+?)(?:的)?时差(?:是多少|多少小时)?"#, text),
           let a = cities[parts[0]], let b = cities[parts[1]] { return .time(a, b) }
        if let parts = match(#"(?:现在)?(.+?)(?:现在|当地)?(?:几点了|几点|时间|的时间)"#, text),
           let zone = cities[parts[0]] { return .time(zone, nil) }
        if let parts = match(#"(.+?)(?:换算成|换算为|换算|兑换成|兑换|换成|换|等于|是|转为|转成|转|折合|=|→|to|多少)(?:多少)?(.+)"#, text),
           let (value, from) = money(parts[0]), let to = currencies[parts[1]], from != to {
            return .exchange(value, from, to)
        }
        return nil
    }
}
