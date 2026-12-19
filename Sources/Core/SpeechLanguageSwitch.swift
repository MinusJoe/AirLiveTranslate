import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// A conservative two-part reading of one local transcript. No audio, glossary
/// or translation is sent to a language identification service.
struct SpeechLanguageSwitch: Equatable, Sendable {
    struct Evidence: Sendable {
        let language: AppLanguage
        let probability: Double
        let runnerUp: Double
    }
    struct Part: Equatable, Sendable {
        let text: String
        let source: AppLanguage
    }
    struct Final: Sendable {
        let update: RecognitionUpdate
        let source: AppLanguage
    }

    let first: Part
    let second: Part
    private let original: String
    private let offset: Int
    private let lastLeftLetter: Int

    /// Do not spend a second acoustic pass on a normal turn. Existing word
    /// times and speaker partitions never need one. A cold or lagging model
    /// returns the original full transcript without waiting for a retry.
    static func mayAlign(duration: Double, elapsed: Double, lag: Double, alreadyRetried: Bool) -> Bool {
        !alreadyRetried && (1.2...7.05).contains(duration) && (0...0.34).contains(elapsed) &&
            (0...0.30).contains(lag)
    }

    static func detect(_ text: String, acoustic: AppLanguage?) -> Self? {
        #if canImport(NaturalLanguage)
        return detect(text, acoustic: acoustic) { fragment in
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(fragment)
            let votes = recognizer.languageHypotheses(withMaximum: 2).sorted { $0.value > $1.value }
            guard let best = votes.first else { return nil }
            let token = best.key.rawValue
            guard let language = AppLanguage(rawValue: token)
                    ?? AppLanguage(rawValue: String(token.prefix(while: { $0 != "-" }))) else { return nil }
            return Evidence(language: language, probability: best.value, runnerUp: votes.dropFirst().first?.value ?? 0)
        }
        #else
        return nil
        #endif
    }

    static func detect(_ text: String, acoustic: AppLanguage?, identify: (String) -> Evidence?) -> Self? {
        guard let acoustic, text.utf16.count <= 512, !text.contains("://"), !text.contains("@") else { return nil }
        let letters = Array(text)
        var previous: (position: Int, script: Script)?
        var choices: [(start: Int, end: Int, distinct: Bool)] = []
        for i in letters.indices where letters[i].isLetter {
            guard let script = Script(letters[i]) else { return nil }
            defer { previous = (i, script) }
            guard let prior = previous else { continue }
            let gap = letters[(prior.position + 1)..<i]
            let changed = prior.script != script
            let marked = gap.contains { ".!?。！？;；".contains($0) ||
                (script == .cjk && "，、,".contains($0)) }
            guard changed || marked else { continue }
            // An amount, identifier, e-mail or range on the boundary must
            // stay intact. Do not move either half to a different direction.
            guard gap.allSatisfy({ $0.isWhitespace || ",，、.!?。！？;；".contains($0) }) else { continue }
            choices.append((prior.position + 1, i, changed))
        }
        let transitions = choices.filter { $0.distinct }
        guard transitions.count <= 1 else { return nil } // embedded name or multiple switches
        if !transitions.isEmpty { choices = transitions }
        guard choices.count == 1, let choice = choices.first else { return nil }
        let left = String(letters[..<choice.end]).trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(letters[choice.end...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard viable(left, differentScripts: choice.distinct), viable(right, differentScripts: choice.distinct),
              let a = identify(left), let b = identify(right), a.language != b.language,
              a.language == acoustic || b.language == acoustic,
              compatible(left, with: a.language), compatible(right, with: b.language) else { return nil }
        let threshold = choice.distinct ? 0.80 : 0.92
        for vote in [a, b] {
            guard (threshold...1).contains(vote.probability), (0...1).contains(vote.runnerUp),
                  vote.probability - vote.runnerUp >= 0.45 else { return nil }
        }
        return Self(first: Part(text: left, source: a.language), second: Part(text: right, source: b.language),
                    original: text, offset: choice.end, lastLeftLetter: choice.start)
    }

    private static func compatible(_ text: String, with language: AppLanguage) -> Bool {
        guard let letter = text.first(where: { $0.isLetter }), let script = Script(letter) else { return false }
        switch script {
        case .cjk:
            let kana = text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
            return language == .japanese || (language == .chinese && !kana)
        case .hangul: return language == .korean
        case .thai: return language.rawValue == "th"
        default: return ![AppLanguage.chinese, .japanese, .korean].contains(language)
        }
    }

    private enum Script {
        case latin, cjk, hangul, cyrillic, arabic, devanagari, thai

        init?(_ character: Character) {
            guard let scalar = character.unicodeScalars.first else { return nil }
            switch scalar.value {
            case 0x41...0x024F, 0x1E00...0x1EFF: self = .latin
            case 0x3040...0x30FF, 0x3400...0x9FFF, 0xF900...0xFAFF: self = .cjk
            case 0xAC00...0xD7A3, 0x1100...0x11FF: self = .hangul
            case 0x0400...0x052F: self = .cyrillic
            case 0x0600...0x06FF: self = .arabic
            case 0x0900...0x097F: self = .devanagari
            case 0x0E00...0x0E7F: self = .thai
            default: return nil
            }
        }
    }

    private static func viable(_ text: String, differentScripts: Bool) -> Bool {
        let alphabetic = text.filter(\.isLetter)
        guard let initial = alphabetic.first, let script = Script(initial),
              alphabetic.allSatisfy({ Script($0) == script }) else { return false }
        if script == .cjk || script == .hangul || script == .thai {
            return alphabetic.count >= (differentScripts ? 4 : 5)
        }
        let words = text.split { !$0.isLetter }
        guard words.count >= (differentScripts ? 2 : 3),
              alphabetic.count >= (differentScripts ? 7 : 12) else { return false }
        // Prefer a complete phrase to a brand or a named place like “New York”.
        if script == .latin && words.allSatisfy({ $0.first?.isUppercase == true }) { return false }
        return true
    }

    /// A replayable clip must have a real alignment at the switch. No
    /// interpolation by character count and no overlapping capture ranges.
    func cutTime(boundaries: [TextAudioBoundary], duration: Double) -> Double? {
        var cut: Double?
        let limit = original.count
        var previous = TextAudioBoundary(characterOffset: 0, audioEnd: 0)
        for boundary in boundaries {
            guard boundary.characterOffset > previous.characterOffset, boundary.characterOffset <= limit,
                  boundary.audioEnd.isFinite,
                  boundary.audioEnd >= previous.audioEnd, boundary.audioEnd <= duration + 0.001 else { return nil }
            if (lastLeftLetter...offset).contains(boundary.characterOffset) { cut = boundary.audioEnd }
            previous = boundary
        }
        guard let cut, cut >= 0.40, duration - cut >= 0.48, previous.characterOffset > offset,
              previous.audioEnd > cut else { return nil }
        return cut
    }

    func finals(for result: TimedHypothesis, clip: TimedSpeechClip, captured: Double) -> [Final]? {
        guard result.text == original, result.source == first.source || result.source == second.source,
              let cut = cutTime(boundaries: result.boundaries, duration: clip.end - clip.start) else { return nil }
        let seam = clip.start + cut
        return [
            Final(update: RecognitionUpdate(text: first.text, isFinal: true, start: clip.start, end: seam,
                                            capturedSeconds: captured), source: first.source),
            Final(update: RecognitionUpdate(text: second.text, isFinal: true, start: seam, end: clip.end,
                                            capturedSeconds: captured), source: second.source)
        ]
    }

    /// Speaker segmentation has already established ownership. Both language
    /// runs use that same embedding and no artificial word times are created.
    func dialogueParts(of utterance: GroupUtterance) -> [GroupUtterance] {
        guard !utterance.mixed, utterance.source == first.source || utterance.source == second.source,
              utterance.text == original else { return [utterance] }
        return [first, second].map {
            GroupUtterance(text: $0.text, source: $0.source, embedding: utterance.embedding, mixed: false)
        }
    }
}
