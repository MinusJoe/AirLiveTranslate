import Foundation

enum MediaSubtitleMode: String, CaseIterable, Identifiable {
    case bilingual = "双语"
    case translated = "译文"
    case original = "原文"
    var id: Self { self }
}

enum MediaSubtitleFormat: String, CaseIterable, Identifiable {
    case srt, vtt
    var id: Self { self }
    var title: String { self == .srt ? "SRT" : "WebVTT" }
}

struct MediaCue: Identifiable, Equatable, Sendable {
    let startMS: Int64
    let endMS: Int64
    let original: String
    let source: AppLanguage?
    var translated: String = ""
    var id: Int64 { startMS }

    func lines(_ mode: MediaSubtitleMode) -> [String] {
        switch mode {
        case .original: return [original]
        case .translated: return translated.isEmpty ? [] : [translated]
        case .bilingual: return translated.isEmpty || translated == original ? [original] : [translated, original]
        }
    }
}

/// All timing stays on the original file timeline, including leading silence,
/// edits and gaps. Never infer cue times from text lengths or inference speed.
struct MediaSubtitleTimeline: Sendable {
    private(set) var cues: [MediaCue] = []
    private(set) var translatedCount = 0

    @discardableResult
    mutating func append(text: String, source: AppLanguage?, start: Double, end: Double) -> Bool {
        let text = Self.oneLine(text)
        guard !text.isEmpty, start.isFinite, end.isFinite, end > start,
              start >= 0, end * 1_000 < Double(Int64.max) else { return false }
        let first = max(cues.last?.endMS ?? 0, Int64((start * 1_000).rounded()))
        let last = Int64((end * 1_000).rounded())
        guard first < last else { return false }
        cues.append(MediaCue(startMS: first, endMS: last, original: text, source: source))
        return true
    }

    mutating func setTranslation(_ value: String, at index: Int) {
        guard cues.indices.contains(index) else { return }
        let line = Self.oneLine(value)
        if cues[index].translated.isEmpty != line.isEmpty { translatedCount += line.isEmpty ? -1 : 1 }
        cues[index].translated = line
    }

    mutating func clearTranslations() {
        for i in cues.indices { cues[i].translated = "" }
        translatedCount = 0
    }

    /// A replacement pass must be complete before it can supersede the user's
    /// current subtitle language. Never mix languages after cancellation.
    func replacingTranslations(with values: [String]) -> Self? {
        guard !cues.isEmpty, values.count == cues.count else { return nil }
        var replacement = self
        for index in values.indices {
            replacement.setTranslation(values[index], at: index)
            guard !replacement.cues[index].translated.isEmpty else { return nil }
        }
        return replacement
    }

    func activeIndex(at seconds: Double) -> Int? {
        guard seconds.isFinite, seconds >= 0, seconds * 1_000 < Double(Int64.max) else { return nil }
        let t = Int64((seconds * 1_000).rounded(.down))
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if cues[mid].endMS <= t { lo = mid + 1 } else { hi = mid }
        }
        guard lo < cues.count, t >= cues[lo].startMS else { return nil }
        return lo
    }

    static func clock(_ milliseconds: Int64, full: Bool = false) -> String {
        let s = max(0, milliseconds) / 1_000
        let minutes = String(format: "%02lld:%02lld", s / 60 % 60, s % 60)
        return full || s >= 3_600 ? String(format: "%02lld:", s / 3_600) + minutes : minutes
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isNewline || $0 == "\0" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    func export(_ format: MediaSubtitleFormat, mode: MediaSubtitleMode) -> String? {
        func stamp(_ ms: Int64) -> String {
            Self.clock(ms, full: true) + (format == .vtt ? "." : ",") + String(format: "%03lld", ms % 1_000)
        }
        var body = format == .vtt ? "WEBVTT\n\n" : ""
        var ordinal = 0
        for cue in cues {
            let lines = cue.lines(mode)
            guard !lines.isEmpty else { continue }
            ordinal += 1
            body += "\(ordinal)\n\(stamp(cue.startMS)) --> \(stamp(cue.endMS))\n"
            for line in lines {
                // Spoken or translated text must not be parsed as subtitle markup.
                let escaped = line.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                body += escaped + "\n"
            }
            body += "\n"
        }
        return ordinal == 0 ? nil : body
    }

    func history(_ mode: MediaSubtitleMode) -> String {
        cues.compactMap { cue in
            let lines = cue.lines(mode)
            guard !lines.isEmpty else { return nil }
            return "[\(Self.clock(cue.startMS))] " + lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }
}

/// AVAssetReader can return buffers with a nonzero first PTS, discontinuities,
/// or a small overlap. Keep a sample clock and split on actual edit boundaries.
struct MediaTranslationWindower {
    private var segment = UtteranceWindower()
    private var origin: Int64 = 0
    private var cursor: Int64?
    var processedSeconds: Double { Double(cursor ?? 0) / 16_000 }

    mutating func append(_ samples: [Float], at seconds: Double?) -> [TimedSpeechClip] {
        guard !samples.isEmpty else { return [] }
        let pts = seconds.flatMap { time -> Int64? in
            guard time.isFinite, abs(time) < 1_000_000_000 else { return nil }
            return Int64((time * 16_000).rounded())
        } ?? cursor ?? 0
        let previous = cursor ?? max(0, pts)
        let overlap = previous - pts
        let dropped = Int(min(Int64(samples.count), max(0, overlap)))
        guard dropped < samples.count else { return [] }
        var clips: [TimedSpeechClip] = []
        if cursor == nil || pts - previous > 320 {
            if let old = finish() { clips.append(old) }
            segment = UtteranceWindower()
            origin = max(0, pts)
            cursor = origin
        }
        cursor = (cursor ?? origin) + Int64(samples.count - dropped)
        let data = dropped == 0 ? samples : Array(samples.dropFirst(dropped))
        for clip in segment.appendTimed(data) {
            clips.append(TimedSpeechClip(samples: clip.samples, endFrame: origin + clip.endFrame))
        }
        return clips
    }

    mutating func finish() -> TimedSpeechClip? {
        guard let last = segment.finishTimed() else { return nil }
        return TimedSpeechClip(samples: last.samples, endFrame: origin + last.endFrame)
    }
}
