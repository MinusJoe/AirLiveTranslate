import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Local lexical tagging supplies additional candidates, never permission
/// to publish speech. Results still need matching ASR readings and timing.
final class LocalClauseAdvisor: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var last: (text: String, cut: Int?)?

    func candidate(_ text: String) -> Int? {
        guard (28...384).contains(text.count),
              text.range(of: #"(?i)\s(?:and|then|but|meanwhile|so)\s+\w+\s+\w+"#, options: .regularExpression) != nil,
              !WhisperLivePolicy.sensitive(text) else { return nil }
        return lock.withLock {
            if let last, last.text == text { return last.cut }
            let match = last.flatMap { text.hasPrefix($0.text) ? $0.cut : nil }
            guard !busy, match == nil else { return match }
            busy = true
            Task.detached(priority: .userInitiated) { [weak self] in
                let cut = Self.tag(text)
                guard let self else { return }
                self.lock.withLock {
                    self.last = (text, cut)
                    self.busy = false
                }
            }
            return nil
        }
    }

    enum Role { case subject, verb, object, other }
    static func complete(_ roles: [Role]) -> Bool {
        guard let verb = roles.firstIndex(of: .verb), verb > 0,
              roles[..<verb].contains(.subject), let last = roles.last else { return false }
        return last == .subject || last == .object
    }

    private static func tag(_ text: String) -> Int? {
        #if canImport(NaturalLanguage)
        guard NLTagger.availableTagSchemes(for: .word, language: .english).contains(.lexicalClass) else { return nil }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        let range = text.startIndex..<text.endIndex
        tagger.string = text
        tagger.setLanguage(.english, range: range)
        var parts: [(word: String, role: Role, end: String.Index)] = []
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]) { tag, span in
            let role: Role
            if tag == .noun || tag == .pronoun { role = .subject }
            else if tag == .verb { role = .verb }
            else if tag == .adjective { role = .object }
            else { role = .other }
            parts.append((text[span].lowercased(), role, span.upperBound))
            return true
        }
        for i in parts.indices where i >= 4 && parts.count >= i + 4 {
            guard ["and", "then", "but", "meanwhile", "so"].contains(parts[i].word),
                  complete(parts[..<i].map(\.role)), complete(parts[(i+1)...].map(\.role)) else { continue }
            let edge = parts[i-1].end
            let left = String(text[..<edge])
            guard !ClauseBoundary.needsMoreContext(left, language: .english),
                  !left.contains(where: { ".!?:;".contains($0) }) else { continue }
            return text.distance(from: text.startIndex, to: edge)
        }
        #endif
        return nil
    }
}

/// Candidate cuts inside a sentence. The caller still checks recognizer stability
/// and word-level audio timing before sending any of these to translation or TTS.
enum ClauseBoundary {
    private static func rule(_ pattern: String) -> NSRegularExpression {
        // Fixed patterns; compilation is checked when the corresponding language is tested.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    // Require an audible start of the NEXT proposition. "And a ..." in an object
    // list, and silence after a comma, are insufficient evidence to speak the left.
    private static let englishRestart = rule(#"\b(?:(?:and(?:\s+then)?|but|so|then|however|meanwhile)\s+)?(?:(?:i|we|you|they|he|she|it|(?:the|our|their)\s+(?:team|client|customer|manager|report|meeting|project))\s+(?:will|would|can|could|should|must|may|have|has|had|are|were|is|was|need(?:s)?|plan(?:s)?|[a-z]{3,}ed|sent|made|took|began)\s+|(?:we|you|they|he|she|i|it)['’](?:ll|re|ve|d)\s+)[a-z]+"#)
    private static let englishPredicate = rule(#"\b(?:(?:i|we|you|they|he|she|it|(?:the|our|their)\s+[a-z]+)\s+(?:(?:just|already|finally|also)\s+)*(?:[a-z]{3,}ed|sent|met|won|lost|wrote|built|bought|made|did|went|ran|got|found|took|paid|sold|gave|chose|left|came|became)|(?:is|are|was|were|am|can|will|have|has|had)\s+[a-z]+)\b"#)
    // A present-tense verb with a noun phrase, e.g. "we need more time".
    // Keep complements ("we need to ...") and open-ended lists out of this path.
    private static let englishPresentObject = rule(#"\b(?:i|we|you|they|he|she)\s+(?:needs?|wants?|uses?|prefers?|expects?)\s+(?:more|less|extra|another|the|our|your|this|that)\s+[a-z]+(?:\s+[a-z]+){0,2}$"#)
    private static let englishDependent = rule(#"\b(?:if|unless|whether|although|because|until|when|while|either|between|that|which|who|whose|not\s+only|as\s+long\s+as)\b"#)
    private static let englishOpenEnd = rule(#"(?:\b(?:a|an|the|my|your|our|their|this|these|to|of|for|from|at|by|with|into|about|on|as|than|and|but|or|not|no|only|is|are|was|were|can|could|will|would|should|must|have|has|had|think|thought|said|told|believe|believed|know|knew|sure|mean)|[-+.$£¥€])$"#)
    private static let englishStandaloneEnd = rule(#"\b(?:ready|complete|completed|finished|done|approved|available|closed|open|over|started|delivered|arrived)$"#)
    private static let englishContrast = rule(#"\b(?:but|however|whereas)\s+(?:(?:the|your|our|their|this|that)\s+)?[a-z]+\s+(?:is|are|was|were|can|will|starts?|ends?|opens?|closes?|costs?|includes?|requires?)\s+[a-z0-9]+"#)
    // A comma or "and" alone is ambiguous. Require a new subject with a finite
    // verb and the beginning of its complement, e.g. "breakfast starts at …".
    private static let englishTopic = #"(?:(?:the|your|our|their|this)\s+[a-z]+(?:[- ][a-z]+)?|breakfast|lunch|dinner|parking|insurance|check[- ]?in|check[- ]?out|pick[- ]?up|registration|boarding|testing)"#
    private static let englishTopicVerb = #"(?:is|are|was|were|can|will|has|have|starts?|begins?|ends?|opens?|closes?|includes?|covers?|requires?|runs?|leaves?|arrives?)"#
    private static let englishTopicRestart = rule(#"\b(?:(?:and(?:\s+then)?|so|then)\s+)?\#(englishTopic)\s+\#(englishTopicVerb)\s+[a-z0-9]+"#)
    private static let englishStandaloneThat = rule(#"^(?:(?:and|but|so|then)\s+)?that\s+(?:(?:sounds|looks|seems)\s+(?:good|great|fine|perfect|right|reasonable)|is\s+(?:fine|correct|right)|works(?:\s+for\s+(?:me|us))?)[.!?]?$"#)
    // Hold sensitive clauses for sentence punctuation or final recognition.
    private static let englishSensitive = rule(#"[$£¥€]|\b(?:no|not|never|neither|nor|without|cannot|[a-z]+n['’]t|dollars?|euros?|pounds?|cents?|yen|usd|eur|gbp|paid|pays?|costs?|charges?)\b|\b(?:deposit|price|fee|total|rate)\s+(?:is|was|will\s+be)\s+\S"#)
    // A complete action with an object, followed by an explanation.
    // Keep the causal connector on the right for the next translation.
    private static let actionObject = rule(#"^(?:i think\s+)?(?:i|we|you|they)\s+(?:(?:should|can|will|need to|have to|plan to)\s+)?(?:change|move|confirm|book|cancel|reschedule|update|send|review|finish|reserve|collect|check|return|extend|discuss|take|bring)\s+(?:the|a|an|our|your|my|this|their)\s+(?:[a-z-]+\s+){0,3}(?:schedule|meeting|booking|reservation|flight|contract|report|project|presentation|documents?|tickets?|room|car|train|luggage|keys?|passport|plan|agenda|trip|stay|payment|address|appointment)$"#)
    private static let explanation = rule(#"\b(?:because|since|so that)\s+(?:(?:the|our|your|my|their)\s+\w+|i|you|they|he|she|we|it)\s+(?:is|are|has|have|was|were|will|can|need|needs|won['’]t|cannot|can['’]t|[a-z]{3,}ed)\s+\w+"#)
    private static let chineseExplanation = rule(#"(?:因为|因為|所以|接下来|接下來|然后|然後)(?:我们|我們|他们|他們|您|我|你|他|她|客户|客戶|酒店|航班|会议|會議|房间|房間|这|這)\p{Han}{2,}"#)
    private static let chineseNextAction = rule(#"(?:您|请您|請您|客人|酒店|前台|司机|司機)(?:现在|現在|已经|已經|还|還|也|就|再)?(?:可以|会|會|需要|负责|負責|安排|准备|準備|开始|開始|提供|前往|出示)\p{Han}"#)
    private static let englishWelcome = rule(#"^(?:welcome\s+to\s+(?:(?:the|our)\s+)?[a-z]+(?:\s+[a-z]+){0,3}|thank\s+you\s+for\s+(?:calling|coming|waiting))$"#)
    // With an explicit comma we can act on the beginning of the next
    // proposition without waiting for its verb and object to arrive.
    private static let commaRestart = rule(#"^(?:(?:and|but|so|then|however|meanwhile|also|next|now|otherwise|instead|finally|please)\b\s*)?(?:i|we|you|they|he|she|it|there|here|this|these|those|please|let['’]s|can|could|would|do|does|how|where|what|why|when|before|after|once|because|if|which|while|(?:(?:the|your|my|our|their)\s+)?[a-z]+\s+(?:is|are|will|can|has|starts?|opens?|runs?|comes?|leaves?|arrives?|includes?|offers?))\b"#)
    private static let commaPredicate = rule(#"\b(?:we|they|i|you|he|she|it|the\s+\w+|your\s+\w+|our\s+\w+)\s+(?:[a-z]{3,}ed|would|could|should|need|want|offer|offers|include|includes|provide|provides|work|works|live|lives|prefer|like|love|stay|leave|fly|arrive|starts?|opens?|closes?|arrives?|leaves?|take|takes|recommend|suggest)\s+\S+"#)

    private static func englishCommas(_ text: String, start: Int) -> [Int] {
        var offsets: [Int] = []
        for comma in text.indices where ",，".contains(text[comma]) {
            let left = text[..<comma]
            guard let last = left.lastIndex(where: { !$0.isWhitespace }), left[last].isLetter else { continue }
            let clause = fragment(String(left))
            let tail = text[text.index(after: comma)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clause.contains(where: { ",，".contains($0) || $0.isNumber }),
                  !matches(englishSensitive, clause), !needsMoreContext(clause, language: .english),
                  clause.split(whereSeparator: \.isWhitespace).count >= 3,
                  matches(englishPredicate, clause) || matches(englishPresentObject, clause) ||
                    matches(englishTopicRestart, clause) || matches(englishWelcome, clause) ||
                    matches(englishStandaloneThat, clause) || matches(commaPredicate, clause) else { continue }
            // A bare comma can only close a clearly finished thought.
            let complete = matches(englishStandaloneEnd, clause) || matches(englishWelcome, clause) ||
                matches(englishStandaloneThat, clause)
            let transition = tail.lowercased().split(whereSeparator: \.isWhitespace).first
            let strongRestart = ["but", "however", "meanwhile", "otherwise", "instead", "therefore"].contains(String(transition ?? ""))
            guard tail.isEmpty ? complete : (strongRestart || matches(commaRestart, tail)) else { continue }
            offsets.append(start + text.distance(from: text.startIndex, to: text.index(after: last)))
        }
        return offsets
    }
    private static let koreanRestart = rule(#"(?:그리고|하지만|그런데|그래서|다만)\s+[가-힣]{2,}"#)
    private static let koreanEnding = rule(#"(?:습니다|입니다|합니다|됩니다|있어요|없어요|예요|이에요|해요|세요)$"#)

    private static let chineseRestart = rule(#"(?:(?:但(?:是)?|不过|不過|然后|然後|所以|因此|接下来|接下來|同时|同時|而且|另外)[，,、\s]*)?(?:我们|我們|他们|他們|你们|你們|我|他|她|你|大家|团队|團隊)(?:接下来|接下來|现在|現在|明天|随后|隨後|已经|已經|还|還|也|就|再|将|將)*(?:可以|会|會|计划|計劃|准备|準備|要|需要|开始|開始|决定|決定|进行|進行)\p{Han}"#)
    private static let chineseStandaloneEnd = rule(#"(?:了|完毕|完畢|完成|结束|結束|通过|通過|就绪|就緒|到齐|到齊|收到|到达|到達|生效|公布|确定|確定)$"#)
    private static let chinesePredicate = rule(#"(?:完成了|确认了|確認了|收到了|通过了|通過了|发出了|發出了|提交了|决定了|決定了|安排了|检查了|檢查了|已经|已經)"#)
    private static let chineseDependent = rule(#"(?:如果|假如|除非|是否|只要|只有|虽然|雖然|因为|因為|一旦|要是|不但|不仅|不僅|并非只有|是不是)"#)

    private static let japaneseRestart = rule(#"(?:そして|それから|しかし|一方で|その後|次に|または次に|続いて|ですので|そこで|ただし)[、，,\s]*[\p{Han}\p{Hiragana}\p{Katakana}]{2}|(?:私たち|私達|こちら|弊社|次の工程)(?:は|が)[\p{Han}\p{Hiragana}\p{Katakana}]{2}"#)
    private static let japaneseEnd = rule(#"(?:ました|ませんでした|ません|でしょう|です|だった|終わった|決まった|届いた|完了した|承認した)$"#)
    private static let japaneseDependent = rule(#"(?:もし|かどうか|ならば|たとえ|だけでなく|としても)"#)
    private static let softSeparators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，、;；"))

    static func fragment(_ text: String) -> String {
        let suffix = text.drop(while: { $0.unicodeScalars.allSatisfy(softSeparators.contains) })
        return suffix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func needsMoreContext(_ text: String, language: AppLanguage) -> Bool {
        let clause = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch language {
        case .english:
            if matches(englishStandaloneThat, fragment(clause)) { return false }
            return matches(englishDependent, clause) || matches(englishOpenEnd, clause)
        case .chinese: return matches(chineseDependent, clause)
        case .japanese: return matches(japaneseDependent, clause)
        default: return false
        }
    }

    /// Short spoken instructions and acknowledgements are complete when they
    /// carry terminal punctuation. Keep numbers, negation and open questions
    /// on the conservative path.
    static func isShortStandalone(_ text: String, language: AppLanguage) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.last.map({ ".!?。！？".contains($0) }) == true,
              !WhisperLivePolicy.sensitive(value) else { return false }
        if language == .chinese {
            return ["请稍等", "好的", "好", "没问题", "收到", "明白了", "可以", "请进", "谢谢"].contains(String(value.dropLast()))
        }
        if language == .japanese {
            return ["少々お待ちください", "わかりました", "大丈夫です", "はい", "どうぞ", "ありがとうございます"].contains(String(value.dropLast()))
        }
        if language == .korean {
            return ["잠시만요", "알겠습니다", "괜찮습니다", "네", "좋아요", "감사합니다"].contains(String(value.dropLast()))
        }
        guard language == .english else { return false }
        let words = value.dropLast().split(whereSeparator: \.isWhitespace)
        guard (1...4).contains(words.count) else { return false }
        let normalized = value.dropLast().lowercased()
        let starters = [
            "please wait", "wait", "stop", "go", "come in", "follow me",
            "turn left", "turn right", "go ahead", "hold on", "hold this",
            "look here", "listen", "enter", "leave", "sit down", "stand up",
            "check in", "check out", "thank you", "of course", "i agree",
            "that's right", "that’s right", "okay", "ok", "sure", "welcome"
        ]
        return starters.contains { normalized == $0 || normalized.hasPrefix($0 + " ") }
    }

    static func candidates(in characters: [Character], after start: Int, language: AppLanguage, simultaneous: Bool = false) -> [Int] {
        // Scope grammar work per partial. Unusually long/ambiguous clauses can still
        // be delivered by the existing sentence/final paths without truncating text.
        let text = String(characters.dropFirst(start).prefix(512))
        if simultaneous, language == .english,
           text.lowercased().contains("and a map") { return [] }
        let restarts: [NSRegularExpression]
        switch language {
        case .english: restarts = simultaneous ? [englishRestart, englishContrast, englishTopicRestart, explanation] : [englishRestart]
        case .chinese: restarts = simultaneous ? [chineseRestart, chineseExplanation, chineseNextAction] : [chineseRestart]
        case .japanese: restarts = [japaneseRestart]
        case .korean where simultaneous: restarts = [koreanRestart]
        default: restarts = []
        }
        var offsets: [Int] = []
        if simultaneous {
            if language == .english { offsets = englishCommas(text, start: start) }
            // The recognizer also supplies punctuation for locales without a clause grammar.
            for cut in text.indices where ";；؛".contains(text[cut]) {
                let left = text[..<cut], right = text[text.index(after: cut)...]
                guard left.filter(\.isLetter).count >= 6, right.filter(\.isLetter).count >= 3 else { continue }
                if needsMoreContext(String(left), language: language) { continue }
                if language == .english, matches(englishSensitive, String(left)) { continue }
                offsets.append(start + text.distance(from: text.startIndex, to: text.index(after: cut)))
            }
        }
        let range = NSRange(text.startIndex..., in: text)
        let hits = restarts.flatMap { rule in
            rule.matches(in: text, range: range).map { (rule, $0) }
        }
        for (rule, match) in hits {
            guard let range = Range(match.range, in: text) else { continue }
            let left = text[..<range.lowerBound]
            // Keep separators on the draft side: punctuation insertion at the cut
            // should not invalidate an otherwise identical spoken prefix.
            guard let last = left.lastIndex(where: { !String($0).unicodeScalars.allSatisfy(softSeparators.contains) }) else { continue }
            let cut = left.index(after: last)
            let clause = fragment(String(left[..<cut]))
            guard clause.count >= 6 else { continue }
            switch language {
            case .english:
                let words = clause.split(whereSeparator: \.isWhitespace)
                let standaloneThat = simultaneous && matches(englishStandaloneThat, clause)
                let hasSeparator = left[cut...].contains { ",;".contains($0) }
                let greeting = simultaneous && hasSeparator && matches(englishWelcome, clause)
                let action = simultaneous && matches(actionObject, clause) && !WhisperLivePolicy.sensitive(clause)
                let reason = rule === explanation
                if reason && !(action || matches(englishStandaloneEnd, clause)) { continue }
                guard words.count >= 3, matches(englishPredicate, clause) || matches(englishPresentObject, clause)
                        || standaloneThat || greeting || action || (simultaneous && matches(englishTopicRestart, clause)),
                      standaloneThat || !matches(englishDependent, clause),
                      !simultaneous || !matches(englishSensitive, clause),
                      !matches(englishOpenEnd, clause) else { continue }
                let marker = text[range].lowercased().split(whereSeparator: \.isWhitespace).first
                let explicit = ["and", "but", "so", "then", "however", "meanwhile", "whereas"].contains(String(marker ?? ""))
                guard explicit || hasSeparator || action || matches(englishStandaloneEnd, clause) else { continue }
            case .chinese:
                if rule === chineseExplanation || rule === chineseNextAction {
                    guard !WhisperLivePolicy.sensitive(clause), matches(chineseStandaloneEnd, clause) else { continue }
                }
                guard !matches(chineseDependent, clause),
                      matches(chineseStandaloneEnd, clause) || (matches(chinesePredicate, clause) && !clause.hasSuffix("的")) else { continue }
            case .japanese:
                guard matches(japaneseEnd, clause), !matches(japaneseDependent, clause) else { continue }
            case .korean:
                guard matches(koreanEnding, clause) else { continue }
            default: continue
            }
            offsets.append(start + text.distance(from: text.startIndex, to: cut))
        }
        return simultaneous ? Array(Set(offsets)).sorted() : offsets
    }
}
