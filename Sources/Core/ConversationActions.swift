import Foundation

enum DialogueFocus {
    static func allows(_ party: VoiceParty, mixed: Bool, locked: Int?) -> Bool {
        guard let locked else { return true }
        return !mixed && (party == .wearer || party == .guest(locked))
    }
}

/// Only non-overlapping, single-language utterances qualify. No file representation.
struct DialogueAudioCache {
    private struct Clip {
        let id: UUID
        let samples: [Float]
        let expires: TimeInterval
    }
    private var clips: [Clip] = []
    private var count = 0
    private let limit: Int
    private let lifetime: TimeInterval
    init(seconds: Int = 180) {
        let bounded = min(180, max(1, seconds))
        limit = bounded * 16_000
        lifetime = Double(bounded)
    }

    mutating func insert(_ samples: [Float], id: UUID, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !samples.isEmpty, samples.count <= limit else { return }
        discard(id)
        purge(now: now)
        while count + samples.count > limit || clips.count >= 200 {
            count -= clips.removeFirst().samples.count
        }
        clips.append(Clip(id: id, samples: samples, expires: now + lifetime))
        count += samples.count
    }

    func clip(_ id: UUID, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [Float]? {
        clips.first { $0.id == id && now < $0.expires }?.samples
    }

    var nextExpiry: TimeInterval? { clips.first?.expires }
    mutating func purge(now: TimeInterval) {
        while let first = clips.first, first.expires <= now { count -= clips.removeFirst().samples.count }
    }
    mutating func discard(_ id: UUID) {
        if let i = clips.firstIndex(where: { $0.id == id }) { count -= clips.remove(at: i).samples.count }
    }
    mutating func clear() { clips.removeAll(); count = 0 }
}

extension LockScreenCaptions {
    func dialoguePreview(_ row: DialogueEntry?, expires: Date?, now: Date = Date()) -> LockCaptionPreview? {
        guard sharesText, let expires, expires > now, let row,
              !row.isProvisional, row.supersededBy == nil, !row.translationPending,
              !row.overlapping, row.party != .unidentified, row.savedSpeaker == nil,
              let target = row.translatedLanguage, row.sourceLanguage != target,
              !row.translated.isEmpty, row.kind != .typed else { return nil }
        let text = Self.clip(row.translated)
        guard !text.isEmpty else { return nil }
        return LockCaptionPreview(id: row.id, source: row.sourceLanguage, target: target,
                                  original: self == .bilingual ? Self.clip(row.original) : nil,
                                  translated: text, expires: expires)
    }
}
