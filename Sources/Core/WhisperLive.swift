import Foundation

/// Audio before a hard cut is only decoder context; it never changes the
/// ownership or timestamps of either of the two published windows.
struct WhisperContinuity: Sendable {
    static let frames = 7_680   // 480 ms of mono audio at 16 kHz.
    let samples: [Float]
    let language: AppLanguage
    let endFrame: Int64
    private let text: String

    init?(_ clip: TimedSpeechClip, hypothesis: TimedHypothesis?, windowLimit: Int) {
        guard windowLimit > 0, clip.samples.count >= windowLimit * 16_000,
              let hypothesis, let language = hypothesis.source,
              !hypothesis.text.isEmpty else { return nil }
        self.samples = Array(clip.samples.suffix(Self.frames))
        self.language = language
        self.endFrame = clip.endFrame
        self.text = String(hypothesis.text.suffix(96))
    }

    func isAdjacent(to clip: TimedSpeechClip) -> Bool {
        clip.endFrame - Int64(clip.samples.count) == endFrame
    }

    /// Never drop a word just because the old and new strings happen to match.
    /// The decoder must locate it in the borrowed audio AND it must be the
    /// exact end of the preceding text. A missing/ambiguous cut requests a
    /// fresh pass over the current audio alone.
    func removeBorrowedPrefix(from result: TimedHypothesis, words: [TimedWord]) -> TimedHypothesis? {
        guard result.source == language, !words.isEmpty, !result.boundaries.isEmpty else { return nil }
        let prefixTime = Double(samples.count) / 16_000
        let tokens = words.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard tokens.count == result.boundaries.count else { return nil }
        let before = result.boundaries.prefix { $0.audioEnd <= prefixTime + 0.0001 }
        guard let boundary = before.last, boundary.audioEnd > 0,
              before.count < tokens.count, let nextStart = tokens[before.count].start,
              nextStart.isFinite, nextStart >= prefixTime - 0.04,
              result.boundaries[before.count].audioEnd >= prefixTime + 0.04,
              boundary.characterOffset > 0, boundary.characterOffset < result.text.count else { return nil }
        let preceding = String(result.text.prefix(boundary.characterOffset))
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".。,，;；、"))
        let anchor = preceding.trimmingCharacters(in: trim).lowercased()
        let previous = text.trimmingCharacters(in: trim).lowercased()
        guard anchor.filter(\.isLetter).count >= 2, previous.hasSuffix(anchor),
              !WhisperLivePolicy.sensitive(anchor) else { return nil }
        if let neighbor = previous.dropLast(anchor.count).last, neighbor.isLetter,
           language != .chinese, language != .japanese {
            // "it" at the end of "deposit" is not a whole matching word.
            return nil
        }
        let suffix = result.text.dropFirst(boundary.characterOffset).drop(while: \.isWhitespace)
        guard suffix.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let offset = result.text.count - suffix.count
        let remaining = result.boundaries.dropFirst(before.count).compactMap { item -> TextAudioBoundary? in
            guard item.characterOffset > offset, item.audioEnd > prefixTime else { return nil }
            return TextAudioBoundary(characterOffset: item.characterOffset - offset, audioEnd: item.audioEnd - prefixTime)
        }
        return TimedHypothesis(text: String(suffix), source: language, boundaries: remaining,
                               nextLanguageHint: result.nextLanguageHint)
    }
}

enum WhisperLivePolicy {
    // WhisperKit skips a window if it is no longer than windowClipTime
    // (the library default is one second). A VAD or speaker split has
    // already qualified short answers in dialogue and file transcription.
    static let endpointPadding: Float = 0.08

    static func windowClipTime(sampleCount: Int, live: Bool) -> Float {
        // Preserve WhisperKit's guard against trailing silence on long
        // non-streaming clips. Never add samples or alter a file's timeline.
        live || sampleCount <= 16_000 ? endpointPadding : 1
    }

    static func mayRefine(text: String, average: Float, language: AppLanguage?,
                          duration: Double, elapsed: Double, captureLag: Double,
                          speed: InterpretationSpeed = .balanced, weakest: Float? = nil) -> Bool {
        let budget = speed.refinementBudget
        // One uncertain acoustic segment can be hidden by several easy ones.
        let weakSpan = speed == .accurate && (weakest ?? average) < -0.68
        guard let language, AppLanguage.eastAsianModelLanguages.contains(language),
              duration >= 0.60, duration <= Double(speed.window.limitSeconds) + 0.05,
              average.isFinite, (weakest ?? average).isFinite,
              weakSpan || average < (speed == .accurate ? -0.50 : -0.68),
              elapsed >= 0, elapsed < budget.elapsed, captureLag <= budget.lag,
              (3...200).contains(text.count) else { return false }
        return !sensitive(text)
    }

    /// Compare two readings of the *same* audio. Favor a modest correction
    /// with a clear improvement over a more confident but incomplete sentence.
    static func preferRetry(original: String, average: Float, retry: String, retryAverage: Float) -> Bool {
        guard average.isFinite, retryAverage.isFinite, retryAverage > average + 0.12,
              retryAverage <= 0, retry != original, !sensitive(original), !sensitive(retry),
              (3...200).contains(original.count), (3...200).contains(retry.count) else { return false }
        // A one-letter word ("I", "a") can be cheaper to drop than a
        // spelling correction. Check word boundaries before joining the text.
        let originalWords = original.lowercased().split { !$0.isLetter }
        let retryWords = retry.lowercased().split { !$0.isLetter }
        guard originalWords.count == retryWords.count else { return false }
        let left = originalWords.joined(separator: "")
        let right = retryWords.joined(separator: "")
        guard left.count >= 3, right.count >= left.count - 1,
              right.count <= left.count + max(2, left.count / 4) else { return false }
        let distance = right.difference(from: left).count
        guard distance <= max(2, left.count / 3) else { return false }
        // In unspaced text a single added or removed character may itself
        // be a word. Keep ordinary Latin spelling repairs within a word.
        if distance > 0, distance == abs(right.count - left.count) {
            return (left + right).range(of: #"^\p{Latin}+$"#, options: .regularExpression) != nil
        }
        return true
    }

    static func sensitive(_ text: String) -> Bool {
        if !KeyInformationHighlighter.highlights(in: text).isEmpty { return true }
        return text.range(of: #"(?i)\p{N}|\p{Sc}|\b(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|[a-z]+teen|[a-z]+ty|hundred|thousand|million|billion|half|without|except|unless|if|only|until|before|after|never|none|no|not|cannot)\b|n['’]t\b|[零〇一二三四五六七八九十两兩百千万萬億亿半未别別不没沒非禁无無否]|ない|ません|아니|않|없|금지|못|(?<!\p{L})안(?!\p{L})"#,
                          options: .regularExpression) != nil
    }
}

/// Only repair a known phonetic confusion when the topic independently
/// supports it. The original transcript, timing and audio remain unchanged.
enum ListeningContextRepair {
    private struct Rule {
        let scene: TranslationScene
        let cues: [String]
        let heard: String
        let intended: String
    }
    private static let rules: [Rule] = [
        Rule(scene: .hotel, cues: ["hotel", "lobby", "room key", "reception"], heard: "front disk", intended: "front desk"),
        Rule(scene: .hotel, cues: ["hotel", "lobby", "room service"], heard: "wake up coal", intended: "wake-up call"),
        Rule(scene: .airport, cues: ["airport", "passport", "flight", "gate"], heard: "boarding past", intended: "boarding pass"),
        Rule(scene: .airport, cues: ["airport", "luggage", "flight"], heard: "baggage clam", intended: "baggage claim"),
        Rule(scene: .rental, cues: ["rental", "vehicle", "car hire"], heard: "fuel police", intended: "fuel policy"),
        Rule(scene: .meeting, cues: ["meeting", "agenda", "minutes"], heard: "meeting minits", intended: "meeting minutes"),
        Rule(scene: .dining, cues: ["restaurant", "menu", "waiter"], heard: "main coarse", intended: "main course")
    ]

    static func repair(_ text: String, source: AppLanguage?, target: AppLanguage, recent: [String],
                       preferences: TranslationPreferences) -> (text: String, note: String)? {
        guard preferences.usesContext, source == .english, text.count <= 600,
              !WhisperLivePolicy.sensitive(text) else { return nil }
        let previous = recent.suffix(2).map { String($0.suffix(220)) }.joined(separator: "\n")
        let context = previous + "\n" + text
        // A custom term needs both a recent exact occurrence and a single
        // plausible sound substitution. Never guess between competing terms.
        let terms = preferences.terms.filter { $0.source == AppLanguage.english.rawValue && $0.target == target.rawValue }
        let lexicon = Set(terms.map(\.term).filter { term in
            (6...32).contains(term.count) && term.allSatisfy({ $0.isASCII && $0.isLetter }) &&
            previous.localizedCaseInsensitiveContains(term) && !WhisperLivePolicy.sensitive(term) &&
            TranslationPreferences.match(term)?.firstMatch(in: previous, range: NSRange(previous.startIndex..., in: previous)) != nil
        })
        if !lexicon.isEmpty {
            for word in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where (6...32).contains(word.count) {
                let heard = word.lowercased()
                guard !terms.contains(where: { $0.term.lowercased() == heard }) else { continue }
                let candidates = lexicon.filter { term in
                    guard term.count == heard.count else { return false }
                    let changes = zip(heard, term.lowercased()).filter { $0.0 != $0.1 }
                    guard changes.count == 1, let pair = changes.first else { return false }
                    return ["rl", "bv", "fv", "td", "sz", "pb", "kg"].contains {
                        $0.contains(pair.0) && $0.contains(pair.1)
                    }
                }
                if candidates.count == 1, let term = candidates.first {
                    return (text.replacingCharacters(in: word.startIndex..<word.endIndex, with: term),
                            "语境复核 · \(word) → \(term)")
                }
            }
        }
        for rule in rules {
            guard text.localizedCaseInsensitiveContains(rule.heard) else { continue }
            guard preferences.scene == rule.scene || (preferences.scene == .automatic &&
                rule.cues.contains(where: { cue in
                    TranslationPreferences.match(cue)?.firstMatch(in: context,
                        range: NSRange(context.startIndex..., in: context)) != nil
                })) else { continue }
            guard !WhisperLivePolicy.sensitive(rule.intended), !terms.contains(where: {
                !$0.term.isEmpty && text.localizedCaseInsensitiveContains($0.term)
            }), let pattern = TranslationPreferences.match(rule.heard),
            let hit = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(hit.range, in: text) else { continue }
            return (text.replacingCharacters(in: range, with: rule.intended),
                    "语境复核 · \(text[range]) → \(rule.intended)")
        }
        return nil
    }
}
