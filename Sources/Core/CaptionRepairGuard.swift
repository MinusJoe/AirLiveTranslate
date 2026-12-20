import Foundation

extension CaptionRepairPlan {
    /// Validate both structured Apple output and remote JSON at the same
    /// boundary. A rejected proposal never substitutes for the source.
    func candidate(original proposed: String, translated answer: String) throws -> CaptionRepairCandidate {
        let source = request.text
        let corrected: String
        if request.mode == .correct {
            corrected = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !corrected.isEmpty, corrected.count <= CaptionRepairRequest.maximumCharacters,
                  corrected.utf8.count <= 4096 else { throw Self.unsafeEdit }
            guard !Self.changesProtectedFacts(source, corrected) else {
                throw PipelineError.message("AI 改动了数字、编号、金额、时间或否定含义。请核对后手动改字。")
            }
            let glossary = TranslationPreferences(terms: terms)
            let authorized = glossary.corrected(source, source: request.source)
            guard acceptableEdit(from: source, to: corrected) ||
                    (authorized != source && acceptableEdit(from: authorized, to: corrected)) else { throw Self.unsafeEdit }
        } else {
            guard source.trimmingCharacters(in: .whitespacesAndNewlines) ==
                    proposed.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw PipelineError.message("模型改动了指定原文，请重试或切换翻译服务。")
            }
            corrected = source
        }

        // JSON escape sequences may decode into a second layer of hidden tags.
        let translated = try TranslationStreamDecoder.visible(answer, final: true)
        guard translated.utf8.count <= 8192, translated.count <= min(2400, max(60, corrected.count * 6 + 20)),
              !translated.contains("⟦AL"), !Self.hasHiddenTag(corrected) else { throw Self.unsafeEdit }
        let suppliedContacts = Set(Self.matches(Self.contacts, in: source.lowercased()))
        for value in [corrected, translated] {
            guard Self.matches(Self.contacts, in: value.lowercased()).allSatisfy(suppliedContacts.contains) else {
                throw PipelineError.message("结果加入了原文中没有的链接或邮箱，请核对后重试。")
            }
        }
        for neighbour in [request.previous, request.next].compactMap({ $0 }) {
            let fragment = Self.comparable(neighbour)
            if fragment.count >= 8, !Self.comparable(source).contains(fragment),
               Self.comparable(corrected).contains(fragment) || Self.comparable(translated).contains(fragment) {
                throw PipelineError.message("结果可能混入了相邻字幕，请关闭上下文后重试。")
            }
        }
        var warnings: [String] = []
        if request.mode == .manual, Self.changesProtectedFacts(request.original, source) {
            warnings.append("手动修改涉及数字、编号、金额、时间或否定含义，请核对原文。")
        }
        if request.mode == .correct && corrected != request.original {
            warnings.append("原文有改动，请核对人名、术语和原意。")
        }
        let check = TranslationCheck(original: corrected, translated: translated, source: request.source, target: request.target)
        var concerns = check?.concerns ?? []
        if !concerns.contains(.negative), Self.containsNegative(corrected) != Self.containsNegative(translated) {
            concerns.append(.negative)
        }
        if !concerns.contains(.numbers), !concerns.contains(.money), !concerns.contains(.timing),
           Self.matches(Self.digits, in: corrected).sorted() != Self.matches(Self.digits, in: translated).sorted() {
            concerns.append(.numbers)
        }
        warnings += concerns.map(\.rawValue)
        if Self.comparable(corrected) == Self.comparable(translated), corrected.contains(where: \.isLetter) {
            warnings.append("译文与原文相同，请确认目标语种。")
        }
        return CaptionRepairCandidate(original: corrected, translated: translated, warnings: warnings)
    }

    private static var unsafeEdit: PipelineError {
        .message("本次修改缺少足够依据，已保留原文。请尝试只重译或手动改字。")
    }

    private static func comparable(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isNumber || $0.isLetter }
    }

    private static func hasHiddenTag(_ value: String) -> Bool {
        value.range(of: #"</?(?:think|thinking|analysis|reasoning)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Only small spelling or spacing repairs are eligible. A newly introduced
    /// name must be present in an allowed neighbour or a matching glossary item.
    private func acceptableEdit(from baseline: String, to proposed: String) -> Bool {
        let before = Self.comparable(baseline), after = Self.comparable(proposed)
        if before == after { return true }
        guard !before.isEmpty, !after.isEmpty else { return false }
        let edits = after.difference(from: before)
        guard max(edits.insertions.count, edits.removals.count) <= max(1, min(24, before.count / 4)) else { return false }
        let sourceWords = Self.matches(Self.words, in: baseline)
        let correctedWords = Self.matches(Self.words, in: proposed)
        guard sourceWords.count == correctedWords.count else { return false }
        let context = [request.previous, request.next].compactMap { $0 } + terms.map(\.term)
        let supported = Set(Self.matches(Self.words, in: context.joined(separator: " ")).map { $0.lowercased() })
        let originals = Set(sourceWords.map { $0.lowercased() })
        for word in correctedWords {
            let lower = word.lowercased()
            if originals.contains(lower) || supported.contains(lower) { continue }
            // Permit a locally plausible typo, not a new ungrounded entity.
            guard word.first?.isUppercase != true, word.count >= 4,
                  originals.contains(where: { old in
                      guard old.first == lower.first, abs(old.count - lower.count) <= 1 else { return false }
                      let change = lower.difference(from: old)
                      return change.insertions.count <= 1 && change.removals.count <= 1
                  }) else { return false }
        }
        // CJK text does not have whitespace-separated words. Require inserted
        // characters to be grounded in the user-selected context or glossary.
        for case let .insert(_, character, _) in edits.insertions {
            let value = String(character)
            if !Self.matches(Self.cjk, in: value).isEmpty, !context.contains(where: { $0.contains(value) }) {
                return false
            }
        }
        return true
    }

    static func changesProtectedFacts(_ source: String, _ corrected: String) -> Bool {
        let before = source.precomposedStringWithCompatibilityMapping.lowercased()
        let after = corrected.precomposedStringWithCompatibilityMapping.lowercased()
        guard before != after else { return false }
        if protectedFacts(before) != protectedFacts(after) { return true }
        // "Not tax, only insurance" can be reversed by moving the objects
        // while leaving the same negation at exactly the same position.
        guard !matches(negatives, in: before).isEmpty else { return false }
        let originalOrder = matches(words, in: before) + matches(cjk, in: before)
        let newOrder = matches(words, in: after) + matches(cjk, in: after)
        return originalOrder != newOrder && originalOrder.sorted() == newOrder.sorted()
    }

    private static func protectedFacts(_ normalized: String) -> [String] {
        let spans = KeyInformationHighlighter.highlights(in: normalized)
        let labels = spans.compactMap { span -> String? in
            guard let range = Range(span.range, in: normalized) else { return nil }
            return span.kind.rawValue + ":" + String(normalized[range].filter { !$0.isWhitespace })
        }
        var facts = labels
        facts += matches(digits, in: normalized)
        facts += matches(identifiers, in: normalized)
        facts += matches(quantities, in: normalized)
        facts += TranslationCheck.protectedSupplements(in: normalized)
        facts += matches(periods, in: normalized).map { String($0.filter { !$0.isWhitespace && $0 != "." }) }
        for regex in [travelCodes, signedAmounts, currencies] {
            facts += matches(regex, in: normalized).map { String($0.filter { !$0.isWhitespace }) }
        }
        // Moving the same negative into another clause also changes the
        // meaning. Track its word/CJK-character position, not UTF-16 offsets.
        if let negatives {
            let bounds = NSRange(normalized.startIndex..., in: normalized)
            for match in negatives.matches(in: normalized, range: bounds) {
                guard let range = Range(match.range, in: normalized) else { continue }
                let prefix = String(normalized[..<range.lowerBound])
                let position = matches(words, in: prefix).count + matches(cjk, in: prefix).count
                facts.append("\(position):\(normalized[range])")
            }
        }
        return facts
    }

    static func containsNegative(_ text: String) -> Bool {
        KeyInformationHighlighter.highlights(in: text).contains(where: { $0.kind == .negation }) ||
            !matches(negatives, in: text).isEmpty
    }

    private static func matches(_ regex: NSRegularExpression?, in text: String) -> [String] {
        guard let regex else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    private static let words = try? NSRegularExpression(pattern: #"[\p{Latin}\p{Cyrillic}\p{Greek}\p{Arabic}\p{Hebrew}]+"#)
    private static let cjk = try? NSRegularExpression(pattern: #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]"#)
    private static let digits = try? NSRegularExpression(pattern: #"[+\-−]?\p{Nd}+(?:[,.]\p{Nd}+)*[%％]?"#)
    private static let identifiers = try? NSRegularExpression(pattern: #"(?i)[a-z]+\d+[a-z0-9]*|\d+[a-z]+|[\p{Sc}%]"#)
    // Speech recognition often separates the letters of a gate, seat or
    // flight number from the digits. Limit single letters to explicit labels.
    private static let travelCodes = try? NSRegularExpression(pattern:
        #"(?:\b(?:gate|terminal|flight|seat|room|platform)|登机口|登機口|航班|航站楼|航站樓|座位|ゲート|搭乗口|게이트|탑승구)\s*(?:no\.?\s*|#\s*)?(?:[a-z]{1,3}[\s-]*\d{1,5}[a-z]?|\d{1,5}[a-z]?|[a-z])(?![a-z0-9])"#)
    private static let periods = try? NSRegularExpression(pattern:
        #"\b(?:morning|afternoon|evening|tonight|noon|midnight)\b|上午|下午|中午|早上|晚上|凌晨|午前|午後|오전|오후|\d\s*[ap]\.?\s*m(?![a-z])"#)
    private static let signedAmounts = try? NSRegularExpression(pattern:
        #"(?:[+\-−]\s*(?:\p{Sc}\s*|[a-z]{3}\s*)?|\p{Sc}\s*[+\-−]\s*)\p{Nd}+|\b(?:plus|minus|negative|positive)\b"#)
    private static let currencies = try? NSRegularExpression(pattern:
        #"\b(?:hkd|cad|aud|nzd|twd|sgd|chf|thb|inr|aed|vnd|myr|idr|php)\b|港币|港幣|港元|澳元|澳币|澳幣|加元|加币|加幣|新加坡元|台币|台幣|泰铢|泰銖|韩元|韓元|ドル|ユーロ|ポンド|달러|유로|\d\s*원"#)
    private static let contacts = try? NSRegularExpression(pattern: #"(?:https?://|www\.)[a-z0-9._~:/?&%+=#@-]+|[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}"#)
    private static let quantities = try? NSRegularExpression(pattern:
        #"(?i)\b(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|[a-z]+teen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million|billion|half|usd|eur|rmb|cny|jpy|gbp|krw|dollars?|euros?|pounds?|yen)\b|[零〇一二两兩三四五六七八九十百千万萬亿億半元円圓]"#)
    private static let negatives = try? NSRegularExpression(pattern:
        #"(?i)\b(?:no|not|never|none|without|nonrefundable|non-refundable|cannot|neither|nor|kein\w*|nicht|nein|sans|pas|jamais|aucun|nunca|sin|ning[uú]n|não|nunca|senza|non|нет|не|никак|لا|ليس|لم)\b|n['’]t\b|[不没沒未無无禁非勿别別]|ません|ない|じゃない|できず|아니|않|없|못|금지|(?<!\p{L})안(?!\p{L})"#)
}
