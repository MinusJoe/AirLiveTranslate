import Foundation

enum DialogueSpeakerOverlap {
    /// Ordered by start time. A nested short interval by the same speaker must
    /// not hide the end of a longer one when the next speaker begins.
    static func detected<Speaker: Equatable>(_ intervals: [(speaker: Speaker, start: Double, end: Double)]) -> Bool {
        guard var active = intervals.first else { return false }
        for next in intervals.dropFirst() {
            if active.speaker != next.speaker, active.end - next.start > 0.12 { return true }
            if next.end > active.end { active = next }
        }
        return false
    }
}

/// A focus applies to synthesized speech only. Recognition, translation and
/// minutes still include everyone. Guest numbers belong to one voice gallery.
struct DialogueEarItem {
    let id: UUID
    let text: String
    let language: AppLanguage
    let manual: Bool

    func allowed(for row: DialogueEntry?, focusedGuest: Int?,
                 now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard matches(row: row, focusedGuest: focusedGuest) else { return false }
        if manual { return true }
        guard let heard = row?.heardAtUptime else { return false }
        return DialogueTranslationJob.fresh(since: heard, now: now)
    }

    /// An utterance already playing should not be interrupted for its age.
    func matches(row: DialogueEntry?, focusedGuest: Int?) -> Bool {
        guard let row, row.id == id, row.translated == text, !row.translationPending,
              !row.isProvisional, row.playback(in: .headphones) == .earpiece(language) else { return false }
        guard !manual else { return true }
        // Keep the original direction/enrollment policy when no guest is selected.
        guard !row.overlapping, row.speaker == .partner else { return false }
        guard let focusedGuest else { return true }
        return !row.manuallyAssigned && row.party == .guest(focusedGuest)
    }

    static func guests(in entries: [DialogueEntry], retaining selected: Int?) -> [Int] {
        var ids = Set<Int>()
        for row in entries where row.supersededBy == nil && !row.overlapping && !row.manuallyAssigned {
            if case let .guest(index)? = row.party { ids.insert(index) }
        }
        // The scrolling transcript is capped. Do not widen playback automatically
        // when the last visible row for a selected guest ages out.
        if let selected { ids.insert(selected) }
        return ids.sorted()
    }
}

/// The dialogue translator has a single serial worker. Keep its one preview
/// outside DialogueEntry so playback, export and reply suggestions see finals only.
struct DialogueTranslationPreview: Equatable {
    let id: UUID
    let text: String

    init?(_ partial: String, job: DialogueTranslationJob, current: DialogueEntry?,
          activeCapture: UUID?, reassigning: Bool) {
        guard activeCapture == job.capture, !reassigning,
              let current, current.id == job.id, current.original == job.original,
              current.translationPending, !current.manuallyAssigned, current.supersededBy == nil,
              current.sourceLanguage == job.pair.source, current.translatedLanguage == job.pair.target,
              current.translated.isEmpty else { return nil }
        let value = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        id = current.id
        text = value
    }

    func counterText(for row: DialogueEntry?, language: AppLanguage) -> String? {
        guard let row, row.id == id, row.translationPending, row.supersededBy == nil,
              row.sourceLanguage != language, row.translatedLanguage == language else { return nil }
        return text
    }
}
