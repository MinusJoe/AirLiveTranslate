import Foundation

enum LockScreenCaptions: String, CaseIterable, Identifiable, Sendable {
    case off, status, translated, bilingual
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "关闭"
        case .status: "仅状态"
        case .translated: "仅译文"
        case .bilingual: "双语字幕"
        }
    }

    static func restored(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: "live.lockCaptions").flatMap(Self.init(rawValue:)) ?? .status
    }

    // Never serialize hidden text into an activity, even when the user has
    // disabled widget redaction. The compact island carries no transcript.
    var sharesText: Bool { self == .translated || self == .bilingual }

    func preview(in captions: [Caption], expiresByID: [UUID: Date], now: Date = Date()) -> LockCaptionPreview? {
        guard self == .translated || self == .bilingual,
              let row = captions.last(where: {
                  expiresByID[$0.id] != nil && !$0.isProvisional && !$0.translated.isEmpty &&
                      ![CaptionStatus.superseded, .unconfirmed, .waiting, .translating, .originalOnly].contains($0.status)
              }), let expires = expiresByID[row.id], expires > now else { return nil }
        let translated = Self.clip(row.translated)
        guard !translated.isEmpty else { return nil }
        return LockCaptionPreview(id: row.id, source: row.detectedLanguage ?? row.sourceLanguage, target: row.targetLanguage,
                                  original: self == .bilingual ? Self.clip(row.original) : nil,
                                  translated: translated, expires: expires)
    }

    static func clip(_ text: String, bytes: Int = 360) -> String {
        let compact = text.components(separatedBy: .controlCharacters)
            .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard compact.utf8.count > bytes else { return compact }
        guard bytes >= 3 else { return "" }
        var budget = bytes - 3
        var result = ""
        for character in compact {
            let length = String(character).utf8.count
            guard length <= budget else { break }
            result.append(character)
            budget -= length
        }
        return result + "…"
    }
}

struct LockCaptionPreview: Equatable, Sendable {
    let id: UUID
    let source: AppLanguage?
    let target: AppLanguage
    let original: String?
    let translated: String
    let expires: Date
}
