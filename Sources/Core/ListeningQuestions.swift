import Foundation

struct ListeningQuestion: Identifiable, Equatable, Sendable {
    static let maximumCharacters = 120
    let id: UUID
    var text: String

    init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// No generated answer or confidence score. The quote must be a contiguous
/// portion of a specific, confirmed, still-visible transcript line.
struct QuestionEvidence: Equatable, Sendable {
    let questionID: UUID
    let lineID: UUID
    let quote: String
}

enum QuestionMatcher {
    private struct Pattern {
        let expression: NSRegularExpression?
        init(_ pattern: String) { expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) }
        func has(_ value: String) -> Bool {
            expression?.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
        }
        func removing(from value: String) -> String {
            expression?.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value),
                                                 withTemplate: " ") ?? value
        }
    }

    private enum Need: Sendable { case amount, time, included, refund, required, location, person, password, gate, available, detail }

    // Topic words are separate from requested facts. A speaker mentioning
    // breakfast at seven has not said whether breakfast is included.
    private static let topics = [
        Pattern(#"押金|保证金|保證金|预授权|預授權|订金|訂金|定金|\b(?:deposits?|security hold|damage hold|pre[- ]?authori[sz]ation)\b"#),
        Pattern(#"早餐|早饭|早飯|早膳|包早|含早|\bbreakfasts?\b"#),
        Pattern(#"退房|退租|离店|離店|\b(?:check[ -]?outs?|check(?:ing)? out|vacate (?:the|your) room)\b"#),
        Pattern(#"入住|办理入住|辦理入住|\bcheck[ -]?ins?\b|\bchecking in\b"#),
        Pattern(#"会议|會議|开会|開會|例会|例會|会面|會面|见面|見面|\b(?:meetings?|meet|conference|briefing|team call|stand[ -]?up)\b"#),
        Pattern(#"停车|停車|车位|車位|\b(?:parking|car park)\b"#),
        Pattern(#"无线网|無線網|上网|网络密码|網路密碼|wi[ -]?fi|wireless internet"#),
        Pattern(#"接送|接驳|接駁|班车|班車|接机|接機|\b(?:shuttle|airport transfer)\b"#),
        Pattern(#"还车|還車|\b(?:drop[ -]?off|return (?:the|your) (?:car|vehicle))\b"#),
        Pattern(#"交付|交稿|截止|期限|\b(?:deadline|deliver(?:y|ed)?|due date|due by)\b"#),
        Pattern(#"取消|撤销|撤銷|\bcancell?(?:ed|ation|ing)?\b"#),
        Pattern(#"保险|保險|\b(?:insurance|liability coverage|collision coverage)\b"#),
        Pattern(#"预约|預約|预订|預訂|订位|訂位|\b(?:reservations?|appointments?|booking|book in advance)\b"#),
        Pattern(#"服务费|服務費|小费|小費|\b(?:service (?:fee|charge)|gratuity)\b"#),
        Pattern(#"登机口|登機口|\bgate\b"#),
        Pattern(#"登机(?!口)|登機(?!口)|\bboarding\b"#),
        Pattern(#"行李|提取处|提取處|\b(?:baggage|luggage|suitcases?|bags?)\b"#),
        Pattern(#"打折|折后|折後|优惠|優惠|折扣|\b(?:discount\w*|sale price|reduced price|after (?:the )?discount)\b"#),
        Pattern(#"退货|退貨|退换|退換|\b(?:returns|returnable|return (?:this|the item))\b"#),
        Pattern(#"退税|退稅|\b(?:(?:tax|vat) refund\w*|tax[- ]free)\b"#),
        Pattern(#"跟进|跟進|\bfollow[ -]?up\b"#),
        Pattern(#"一共|总计|合计|总共|總共|\b(?:total|altogether|grand total)\b"#)
    ]
    private static let starts = Pattern(#"开始|開始|\b(?:starts?|begins?|kick[ -]?off)\b"#)
    private static let ends = Pattern(#"结束|結束|散会|散會|\b(?:ends?|finishes?|wraps? up)\b"#)
    private static let clockQuestion = Pattern(#"几点|幾點|几时|幾時|\bwhat time\b"#)
    private static let clockValue = Pattern(#"\d{1,2}:\d{2}|[0-9一二两兩三四五六七八九十]+\s*(?:点|點|时|時)|中午|正午|午夜|\b(?:noon|midnight)\b|\d+\s*(?:a\.?m\.?|p\.?m\.?)\b|\b(?:at|by|before|until)\s+(?:\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b"#)
    private static let dateQuestion = Pattern(#"哪天|几号|幾號|哪一天|日期|\b(?:which day|what day|date)\b"#)
    private static let dayValue = Pattern(#"今天|明天|后天|後天|今晚|明早|明晚|[0-9一二两兩三四五六七八九十]+\s*(?:号|號|月|日)|周[一二三四五六日天]|星期[一二三四五六日天]|\b(?:today|tomorrow|tonight|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s+\d|\d{1,4}[-/]\d{1,2}[-/]\d{1,4}"#)
    private static let excludedWaiver = Pattern(#"不免费|不免費|并非免费|\b(?:not|isn['’]t|never)\s+(?:free|waived|complimentary)\b"#)
    private static let incomplete = Pattern(#"[吧嗎吗呢呀][~。.!！]*$|(?:为|為|是|在|包括|包含|需要|\b(?:is|are|was|requires?|includes?|at|by|for|the|discussed))[:：。，.!！\s]*$"#)
    private static let conditional = Pattern(#"能不能|有没有|可不可以|含不含|包不包|收不收|要不要|可否|确认一下|確認一下|我想了解|对吗|對嗎|\b(?:not sure|perhaps|possibly|could you|wonder if|have to check|yet to be decided)\b"#)
    private static let placeWord = Pattern(#"地点|地點|室|层|樓|楼|大厅|大廳|门口|門口|站|前台|厅|区|地址|\b(?:room|lobby|floor|hall|reception|office|desk|at the|location|address|venue)\b"#)
    private static let semanticInclusion = Pattern(#"随房|算在|算进|不另付|\b(?:comes? with|part of|on us|at no extra cost|on the house|pay separately)\b"#)
    private static let gateQuestion = Pattern(#"登机口|登機口|\bgate\b"#)
    private static let gateNumber = Pattern(#"(?:登机口|登機口|\bgate)\s*(?:是|为|為|号|number|is|:|：)?\s*[a-z]?\d{1,3}[a-z]?|[a-z]?\d+号登机口"#)
    private static let waived = Pattern(#"免押金|无需押金|不收押金|不收费|不收費|免费|免費|\b(?:free|complimentary|waived|no (?:security )?deposit|no charge|not required)\b"#)
    private static let discussion = Pattern(#"讨论|討論|提到|谈到|聊聊|问一下|問一下|想了解|还没决定|還沒決定|请确认|請確認|\b(?:talk(?:ed|ing)? about|discuss(?:ed|ing)?|mentioned|please (?:confirm|check)|wondering|remind me|would|might|should be|could be)\b"#)
    private static let lateCheckout = Pattern(#"延迟退房|延遲退房|晚退房|迟退房|\blate check[ -]?out\b"#)
    private static let explicitRate = Pattern(#"多少钱|多少錢|多少|费用是多少|价格|\b(?:how much|what (?:is )?the (?:price|cost|fee))\b"#)
    private static let interval = Pattern(#"\bfrom\s+\d{1,2}\s+(?:to|until|through)\s+\d{1,2}\b|退房时(?!间)|退房時(?!間)|离店时(?!间)|離店時(?!間)|当场|立即|\b(?:upon|after|at) check[ -]?out\b"#)
    private static let decision = Pattern(#"可退|可办|可以|不接受|接受|不允许|允许|支持|提供|不提供|不收|需收|收取|另加|加收|\b(?:accept(?:ed)?|allow(?:ed)?|applies|added|possible|non[- ]?returnable|no (?:returns|service charge|service fee|deposit|refunds))\b"#)
    private static let ask = Pattern(
        #"[?？]|多少|几[点點时時号號天日周週个個月晚位年分人钱錢]|幾|何时|何時|什么时候|什麼時候|什么|什麼|是否|能否|可否|有没|有沒|是不是|要不要|包不包|行不行|可不可以|需要不需要|哪[儿兒里裡裏天个個位家种種一]|谁|誰|怎么|怎麼|如何|请问|請問|[吗嗎呢么嘛][。！!，,\s]*$|\b(?:who|where|when|why|how|what|which|whose|whether)\b|^(?:(?:so|and|but|please|then|well|sorry|hello|hi)[,\s]+)*(?:is|isn['’]t|are|aren['’]t|was|were|can|could|do|does|did|will|would|should|may|might|must|have|has|shall|tell me|let me know)\b|\b(?:right|correct|isn['’]t it|aren['’]t they)[.!]*$"#)
    private static let uncertain = Pattern(
        #"不确定|不確定|没确定|未定|未确认|未確認|待确认|待確認|待定|还没定|還沒定|不知道|不清楚|不一定|说不准|可能|也许|也許|或许|或許|大概|预计|預計|假设|假設|如果|要是|除非|比如|举例|例如|听说|聽說|我猜|我想问|我想知道|需要确认|需要確認|再确认|再確認|稍后|讨论一下|討論一下|\b(?:if|unless|maybe|perhaps|possibly|probably|might|could|guess|think|believe|assume|suppose|apparently|tentative(?:ly)?|unconfirmed|pending|tbd|unknown|unclear|undecided|uncertain|unlikely|example|hypothetical|wonder(?:ing)?|asked|asking|subject to|yet to|need to (?:confirm|check)|not (?:sure|confirmed|decided|known)|don['’]t know|do not know|to be (?:confirmed|decided))\b"#)
    private static let exclusion = Pattern(
        #"不是|并非|並非|不要在|不能在|禁止在|未安排|未确定|未確定|[改换換]前|原定|原本|取消了|\b(?:not at|not on|not until|instead of|previously|originally|used to|cancelled|canceled|rescheduled from|moved from|won['’]t|don['’]t|do not|will not|is not|isn['’]t)\b"#)
    private static let amountQuestion = Pattern(#"多少钱|多少錢|金额|金額|价钱|價錢|价格|價格|费用|費用|多贵|收多少|要多少|\b(?:how much|cost|price|pricing|amount|fee|rate|charge)\b"#)
    private static let timeQuestion = Pattern(#"几点|幾點|何时|何時|时间|時間|时候|時候|多久|多长|多長|多少天|几[天日号周月分]|幾|哪天|日期|截止|最晚|何日|\b(?:when|time|long|date|deadline|how many days|how many hours|day|late|early)\b"#)
    private static let includedQuestion = Pattern(#"含|包|免费|免費|赠送|贈送|另付|收费|收費|\b(?:inclu\w*|free|complimentary|extra|covered|part of)\b"#)
    private static let refundQuestion = Pattern(#"退还|退還|退款|返还|返還|退回|退押金|押金.{0,8}退|\b(?:refund\w*|return(?:ed)?|get .{0,20} back|released?)\b"#)
    private static let requiredQuestion = Pattern(#"需要|要不要|必须|必須|要交|要付|要收|\b(?:need|require\w*|mandatory|necessary|have to|must)\b"#)
    private static let locationQuestion = Pattern(#"哪里|哪裡|哪儿|哪兒|地点|地點|地址|位置|在哪|哪间|哪間|\b(?:where|location|address|venue|which room)\b"#)
    private static let personQuestion = Pattern(#"谁|誰|负责人|負責人|哪位|\b(?:who|whose|owner|person in charge)\b"#)
    private static let passwordQuestion = Pattern(#"密码|密碼|口令|\b(?:password|passcode|access code)\b"#)
    private static let availableQuestion = Pattern(#"有没|有沒|提供|可用|可以|能否|有.{1,12}[吗嗎]|\b(?:available|provide|offer|have|there|allowed|can)\b"#)
    private static let amountValue = Pattern(
        #"[\p{Sc}]\s*\d|\d[\d,.]*\s*(?:美元|美金|元|块|塊|人民币|日圆|日圓|欧元|歐元|円|英镑|英鎊|usd|eur|cny|gbp|jpy|rmb|dollars?|euros?|pounds?|yen)|[一二两三四五六七八九十百千万]+\s*(?:元|块|塊|美元|日元|欧元)|\b(?:usd|eur|cny|gbp|jpy|rmb)\s*\d|\b(?:one|two|three|four|five|six|seven|eight|nine|ten|hundred|thousand|[a-z]+teen|[a-z]+ty)\s+(?:dollars?|euros?|pounds?|yen)\b|免押金|无需押金|不收押金|不收费|不收費|免费|免費|\b(?:free|complimentary|waived|no (?:security )?deposit|no charge)\b"#)
    private static let plainAmount = Pattern(#"(?:押金|金额|费用|收取|价格|收費|費用|\b(?:deposit|price|costs?|fee|charge))\s*(?:是|为|為|为每晚|is|of|:|：)?\s*\d+(?:[,.]\d+)?(?:[。.!！]?|\s+(?:per|each)\b.*)$"#)
    private static let timeValue = Pattern(
        #"(?<!\d)\d{1,2}[:：]\d{2}|[0-9一二两兩三四五六七八九十百]+\s*(?:点|點|时|時|天|号|號|月|日|小时|小時|分钟|分鐘|周|週)|今天|明天|后天|後天|今早|今晚|上午|下午|中午|周[一二三四五六日天]|星期[一二三四五六日天]|下周|下週|明早|明晚|\b(?:today|tomorrow|tonight|noon|midnight|morning|afternoon|evening|monday|tuesday|wednesday|thursday|friday|saturday|sunday|next (?:week|month)|immediately|upon (?:departure|arrival|check[ -]?out))\b|\d+\s*(?:a\.?m\.?|p\.?m\.?|(?:business )?(?:days?|hours?|minutes?|weeks?))\b|\b(?:at|by|before|until)\s+(?:[0-9]{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s+\d|\d{1,4}[-/]\d{1,2}[-/]\d{1,4}"#)
    private static let inclusion = Pattern(
        #"包[含括早]|含早餐|含早饭|[不另]收[取费費]|免费|免費|另付|另计|另計|赠送|贈送|不含|不包|自费|自費|\b(?:included|includes?|including|excluded|covered|free|complimentary|extra charge|costs? extra|charged separately|not part of|part of (?:the|your) (?:rate|price|package|booking))\b"#)
    private static let refund = Pattern(#"可退|可以退|能退|不退|退还|退還|退回|退给|退給|返还|返還|退到|不予退|无法退|\b(?:non[- ]?refundable|refundable|refunded|returned|released|will refund|will return|give .{0,20} back)\b"#)
    private static let requirement = Pattern(#"必须|必須|需要|无需|無需|须付|需付|不用|要交|要付|不收|免押金|\b(?:required|mandatory|necessary|optional|waived|must|need to|no (?:security )?deposit)\b"#)
    private static let location = Pattern(#"(?:地点|地點|地址|位置|位于|位於|安排在|设在|在|于|於)[是为為：:\s]*[\p{L}\d]{2,}|\b(?:in|at|inside|outside|near|next to|opposite|on|located|venue is)\s+(?!(?:noon|midnight|[a-z]+day|[0-9]+(?:[:.]|\s*[ap]m\b)|the (?:morning|afternoon|evening))\b)(?:the\s+)?[a-z][\p{L}\d-]+|\broom\s+[a-z]?\d+"#)
    private static let ownership = Pattern(#"(?:由|负责人是|负责人为|負責人是|负责的是|交给|交給)\s*[\p{L}]{2,}|[\p{L}]{2,}(?:负责|負責|牵头)|\b(?:is responsible|is in charge|will (?:own|handle|lead|manage|follow[ -]?up)|assigned to|owner is|led by)\b"#)
    private static let password = Pattern(#"(?:密码|密碼|口令|password|passcode|access code)\s*(?:是|为|為|:|：|is|equals)?\s*[a-z0-9@#_\-]{3,}"#)
    private static let availability = Pattern(#"提供|没有|沒有|可用|不可用|有免费|有免費|设有|設有|配有|可以使用|不提供|\b(?:available|unavailable|provide[ds]?|offers?|included|free|there is|there are|we have|we don['’]t have)\b"#)
    private static let assertion = Pattern(#"(?:是|为|為|在|有|由|需要|必须|将于|从|包含|定于|安排|负责|已|改为|包括|提供|允许|不支持|不接受|可以)[^。！？]{1,}|\b(?:is|are|will|has|have|starts?|ends?|costs?|requires?|includes?|accepts?|allows?|opens?|closes?|must)\s+[\p{L}\p{N}\p{Sc}]"#)
    private static let filler = Pattern(
        #"请问|告诉我|幫我|帮我|想知道|一下|多少钱|多少|什么时候|什麼時候|何时|几点|哪个|哪里|是否|需要|为什么|谁|怎么|如何|几号|哪天|多久|什么|多少天|时间|日期|价格|费用|金额|负责人|地点|地址|包含|是|的|在|有|吗|呢|了|\b(?:how|much|does|do|did|is|are|was|will|who|what|which|whose|where|when|why|can|could|the|a|an|and|to|of|be|by|with|for|on|at|in|i|you|we|it|my|your|our|this|that|please|tell|me|time|day|date|price|cost|fee|amount|location|responsible|available|included|need|long)\b"#)
    private static let splitClauses = try? NSRegularExpression(pattern: #",(?!(?:\d{3})\b)|[，、]|\b(?:and|but|whereas)\b|但是|不过|另外"#,
                                                              options: .caseInsensitive)

    private struct Query: Sendable {
        let topics: Set<Int>
        let anchors: [String]
        let need: Need
        let asksRefund: Bool
        let genericStart: Bool
        let startOnly: Bool
        let endOnly: Bool
        let late: Bool
        let needsClock: Bool
        let needsDay: Bool

        init?(_ question: ListeningQuestion) {
            let value = normalize(question.text)
            guard !value.isEmpty, value.count <= ListeningQuestion.maximumCharacters else { return nil }
            topics = Set(QuestionMatcher.topics.indices.filter { QuestionMatcher.topics[$0].has(value) })
            asksRefund = refundQuestion.has(value) && !value.contains("还车") && !value.contains("還車") && !value.contains(" car") && !value.contains(" vehicle")
            startOnly = starts.has(value)
            endOnly = ends.has(value)
            late = lateCheckout.has(value)
            needsClock = clockQuestion.has(value)
            needsDay = dateQuestion.has(value)
            if passwordQuestion.has(value) { need = .password }
            else if personQuestion.has(value) { need = .person }
            else if gateQuestion.has(value) { need = .gate }
            else if locationQuestion.has(value) { need = .location }
            else if timeQuestion.has(value) { need = .time }
            else if explicitRate.has(value) { need = .amount }
            else if asksRefund { need = .refund }
            else if includedQuestion.has(value) { need = .included }
            else if requiredQuestion.has(value) { need = .required }
            else if availableQuestion.has(value) { need = .available }
            else if amountQuestion.has(value) { need = .amount }
            else { need = .detail }
            let remainder = topics.reduce(value) { QuestionMatcher.topics[$1].removing(from: $0) }
            let words = starts.removing(from: filler.removing(from: remainder)).split { !$0.isLetter && !$0.isNumber }
            anchors = words.map(String.init).filter { $0.count >= 2 || $0.contains(where: \.isNumber) }
            genericStart = topics.isEmpty && startOnly && anchors.isEmpty
            guard !topics.isEmpty || !anchors.isEmpty || need == .amount || genericStart else { return nil }
        }

        func supports(_ clause: String, semantic: Bool) -> Bool {
            if !topics.isEmpty {
                guard topics.allSatisfy({ QuestionMatcher.topics[$0].has(clause) }) else { return false }
                if need == .detail, !anchors.isEmpty, !anchors.contains(where: { clause.contains($0) }) { return false }
            } else if genericStart {
                guard starts.has(clause) else { return false }
            } else {
                let hits = anchors.filter { clause.contains($0) }
                guard hits.count == anchors.count || (semantic && !hits.isEmpty) else { return false }
            }
            if asksRefund && !refund.has(clause) { return false }
            if late && !lateCheckout.has(clause) { return false }
            switch need {
            case .amount:
                guard !excludedWaiver.has(clause) else { return false }
                return waived.has(clause) || (!exclusion.has(clause) && (amountValue.has(clause) || plainAmount.has(clause)
                    || !ReferenceCurrency.mentions(in: clause).isEmpty))
            case .time:
                guard !exclusion.has(clause), !endOnly || ends.has(clause),
                      !startOnly || !ends.has(clause) || starts.has(clause),
                      !needsClock || clockValue.has(clause) || (interval.has(clause) && clause.contains(where: \.isNumber)),
                      !needsDay || dayValue.has(clause) else { return false }
                return timeValue.has(clause) || interval.has(clause)
            case .included: return inclusion.has(clause) || (semantic && semanticInclusion.has(clause))
            case .refund: return refund.has(clause)
            case .required: return requirement.has(clause)
            case .location:
                return !exclusion.has(clause) && location.has(clause) && (!timeValue.has(clause) || placeWord.has(clause))
            case .person: return ownership.has(clause)
            case .password: return password.has(clause)
            case .gate: return !exclusion.has(clause) && gateNumber.has(clause)
            case .available: return availability.has(clause) || decision.has(clause)
            case .detail:
                return assertion.has(clause) || inclusion.has(clause) || requirement.has(clause) ||
                    refund.has(clause) || amountValue.has(clause) || timeValue.has(clause)
            }
        }
    }

    private static func normalize(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func match(_ question: ListeningQuestion, line: MeetingLine) -> QuestionEvidence? {
        guard let query = Query(question) else { return nil }
        return match(question, query: query, line: line)
    }

    /// Reuse parsed questions across a batch, especially when a question
    /// is added near the end of a long meeting.
    struct Prepared: Sendable {
        private let entries: [(ListeningQuestion, Query)]
        init(_ questions: [ListeningQuestion]) {
            entries = questions.compactMap { question in Query(question).map { (question, $0) } }
        }
        func matches(_ line: MeetingLine) -> [QuestionEvidence] {
            entries.compactMap { question, query in QuestionMatcher.match(question, query: query, line: line) }
        }
    }

    /// Two facts in a single ASR window may belong to different questions.
    /// The relevant clause must contain both the requested topic and value.
    static func links(_ question: ListeningQuestion, quote: String, value: String,
                      kind: KeyInformationKind, semantic: Bool, translatedQuote: Bool = false) -> Bool {
        guard let query = Query(question), !value.isEmpty else { return false }
        switch query.need {
        case .amount: guard kind == .amount || kind == .number else { return false }
        case .time: guard kind == .dateTime || kind == .number else { return false }
        case .gate, .location: guard kind == .number else { return false }
        case .detail: break
        default: return false
        }
        let text = normalize(quote)
        let clauses = splitClauses?.stringByReplacingMatches(in: text,
            range: NSRange(text.startIndex..., in: text), withTemplate: "\n") ?? text
        let token = normalize(value)
        return clauses.split(separator: "\n").contains { part in
            let clause = String(part)
            guard query.supports(clause, semantic: semantic) else { return false }
            if translatedQuote {
                return TranslationCheck.containsEquivalent(value, kind: kind, in: clause)
            }
            return part.contains(token)
        }
    }

    private static func match(_ question: ListeningQuestion, query: Query, line: MeetingLine) -> QuestionEvidence? {
        guard line.isIncoming, !line.replacedInReading, !line.original.isEmpty else { return nil }
        let original = statements(line.original)
        guard !original.isEmpty else { return nil }
        for text in original.reversed() where supports(query, quote: text) {
            return QuestionEvidence(questionID: question.id, lineID: line.id, quote: text)
        }
        // A translation must not turn a question or a tentative statement
        // into a claim. Never mix a topic from one language with a fact from another.
        let source = normalize(line.original)
        guard !line.translated.isEmpty, line.translated != line.original,
              !ask.has(source), !uncertain.has(source), !discussion.has(source),
              !conditional.has(source), !incomplete.has(source) else { return nil }
        // Never "upgrade" a bare heading into a claim on the other side.
        let residue = query.topics.reduce(source) { topics[$1].removing(from: $0) }
        guard filler.removing(from: residue).contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        for text in statements(line.translated).reversed() where supports(query, quote: text) {
            return QuestionEvidence(questionID: question.id, lineID: line.id, quote: text)
        }
        return nil
    }

    static func latest(questions: [ListeningQuestion], lines: [MeetingLine]) throws -> [QuestionEvidence] {
        var queries = questions.compactMap { question in Query(question).map { (question, $0) } }
        var answers: [UUID: QuestionEvidence] = [:]
        for line in lines.reversed() {
            try Task.checkCancellation()
            guard !queries.isEmpty else { break }
            for (question, query) in queries {
                if let answer = match(question, query: query, line: line) { answers[question.id] = answer }
            }
            queries.removeAll { answers[$0.0.id] != nil }
        }
        return questions.compactMap { answers[$0.id] }
    }

    /// Model output is only a pair of one-based indexes. Revalidate the
    /// selected source sentence using the same exclusions and answer type.
    static func acceptsSemantic(_ question: ListeningQuestion, quote: String) -> Bool {
        guard let query = Query(question), statements(quote) == [quote] else { return false }
        return supports(query, quote: quote, semantic: true)
    }

    private static func supports(_ query: Query, quote: String, semantic: Bool = false) -> Bool {
        let normalized = normalize(quote)
        if let parts = splitClauses {
            let divided = parts.stringByReplacingMatches(in: normalized,
                range: NSRange(normalized.startIndex..., in: normalized), withTemplate: "\n")
            return divided.split(separator: "\n").contains { query.supports(String($0), semantic: semantic) }
        }
        return query.supports(normalized, semantic: semantic)
    }

    static func statements(_ text: String) -> [String] {
        guard !text.isEmpty, text.utf16.count <= 4096 else { return [] }
        var values: [String] = []
        var start = text.startIndex
        func append(until end: String.Index) {
            let raw = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = normalize(raw)
            if value.count >= 3, value.count <= 400, !ask.has(value), !uncertain.has(value),
               !discussion.has(value), !conditional.has(value), !incomplete.has(value) { values.append(raw) }
        }
        for index in text.indices {
            let char = text[index]
            let after = text.index(after: index)
            if char == ".", after != text.endIndex, !text[after].isWhitespace { continue }
            if char.isNewline || ".。!?！？;；".contains(char) {
                append(until: after)
                start = after
            }
        }
        if start != text.endIndex { append(until: text.endIndex) }
        return values
    }
}

/// Bounded input for the optional on-device semantic pass. The model sees
/// numbered questions and original sentences only, never speaker identities,
/// audio, profile information, credentials or the rest of the transcript.
struct QuestionEvidenceBatch: Sendable {
    struct Sentence: Sendable {
        let lineID: UUID
        let quote: String
    }
    let questions: [ListeningQuestion]
    let sentences: [Sentence]
    private let excludedSentenceNumbers: [[Int]]

    init(questions: [ListeningQuestion], lines: [MeetingLine], excluding: [UUID: Set<UUID>] = [:]) {
        let requests = Array(questions.lazy.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                $0.text.count <= ListeningQuestion.maximumCharacters && $0.text.utf8.count <= 480
        }.prefix(5))
        self.questions = requests
        var picked: [Sentence] = []
        var remaining = 1150
        for line in lines.suffix(24).reversed() where line.isIncoming && !line.replacedInReading {
            // Only remove an entire line when no question can use it. A
            // dismissal belongs to a (question, line) pair, not the speaker.
            guard requests.contains(where: { excluding[$0.id]?.contains(line.id) != true }) else { continue }
            for quote in QuestionMatcher.statements(line.original).reversed() {
                guard quote.count <= remaining, quote.utf8.count <= 800 else { continue }
                remaining -= quote.count
                picked.append(Sentence(lineID: line.id, quote: quote))
                if picked.count == 12 { break }
            }
            if picked.count == 12 { break }
        }
        sentences = picked
        excludedSentenceNumbers = requests.map { request in
            guard let blocked = excluding[request.id] else { return [] }
            return picked.indices.compactMap { blocked.contains(picked[$0].lineID) ? $0 + 1 : nil }
        }
    }

    func input() throws -> String {
        struct Input: Encodable {
            let questions: [String]
            let sentences: [String]
            let excludedSentenceNumbers: [[Int]]
        }
        let data = try JSONEncoder().encode(Input(questions: questions.map(\.text), sentences: sentences.map(\.quote),
                                                  excludedSentenceNumbers: excludedSentenceNumbers))
        return String(decoding: data, as: UTF8.self)
    }

    func evidence(questionNumber: Int, sentenceNumber: Int) -> QuestionEvidence? {
        guard questionNumber > 0, sentenceNumber > 0, questionNumber <= questions.count,
              sentenceNumber <= sentences.count,
              !excludedSentenceNumbers[questionNumber - 1].contains(sentenceNumber) else { return nil }
        let question = questions[questionNumber - 1], sentence = sentences[sentenceNumber - 1]
        guard QuestionMatcher.acceptsSemantic(question, quote: sentence.quote) else { return nil }
        return QuestionEvidence(questionID: question.id, lineID: sentence.lineID, quote: sentence.quote)
    }
}
