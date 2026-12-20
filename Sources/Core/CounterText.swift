import Foundation

/// Both people read the same utterance. Place text by language, not by speaker or bubble position.
struct CounterText: Equatable {
    let id: UUID
    let partner: AppLanguage
    let source: AppLanguage?
    let original: String
    let home: AppLanguage
    let homeText: String?
    let foreign: String?
    let translationPending: Bool
    let translationUnavailable: Bool
    var needsSupplement: Bool {
        !translationPending && !translationUnavailable && source != nil && (homeText == nil || foreign == nil)
    }

    init(_ row: DialogueEntry, fallbackPartner: AppLanguage) {
        id = row.id
        home = row.homeLanguage
        translationPending = row.translationPending
        // A successful personal-memory translation can also carry a source label.
        translationUnavailable = row.translated.isEmpty && (row.translationNotice != nil || row.missingPack != nil)
        let other = row.counterPartner ?? fallbackPartner
        partner = other
        original = row.original
        let from = row.sourceLanguage ?? (row.party == nil && row.speaker == .me ? row.homeLanguage : nil)
        let to = row.translatedLanguage ?? row.correctionLanguage
        source = from
        func side(_ language: AppLanguage) -> String? {
            if row.kind == .typed || language == from { return row.original }
            if language == to && !row.translated.isEmpty { return row.translated }
            return nil
        }
        homeText = side(row.homeLanguage)
        foreign = side(other)
    }
}
