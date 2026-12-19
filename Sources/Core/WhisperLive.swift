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
                          speed: InterpretationSpeed = .balanced) -> Bool {
        let budget = speed.refinementBudget
        guard let language, AppLanguage.eastAsianModelLanguages.contains(language),
              duration >= 0.60, duration <= Double(speed.window.limitSeconds) + 0.05,
              average.isFinite, average < -0.68,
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

    fileprivate static func sensitive(_ text: String) -> Bool {
        if !KeyInformationHighlighter.highlights(in: text).isEmpty { return true }
        return text.range(of: #"(?i)\p{N}|\p{Sc}|\b(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|[a-z]+teen|[a-z]+ty|hundred|thousand|million|billion|half|without|except|unless|if|only|until|before|after|never|none|no|not|cannot)\b|n['’]t\b|[零〇一二三四五六七八九十两兩百千万萬億亿半未别別不没沒非禁无無否]|ない|ません|아니|않|없|금지|못|(?<!\p{L})안(?!\p{L})"#,
                          options: .regularExpression) != nil
    }
}
