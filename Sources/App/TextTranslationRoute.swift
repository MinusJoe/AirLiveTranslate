import Foundation
import Translation

struct MissingTranslationPack: LocalizedError {
    let pair: LiveLanguagePair
    let supported: Bool
    var errorDescription: String? {
        supported ? "请在模型中心下载 " + pair.label : "系统不支持 " + pair.label
    }
}

/// One remote client/credential snapshot per session. Local routes are created only
/// for actual utterances; adding a language does not open a session for every pair.
@MainActor
final class TextTranslationPool {
    private var local: [LiveLanguagePair: TranslationSession] = [:]
    private let remote: CustomMeetingModel?
    private var closed = false

    init(connection: MeetingConnection?, use: ModelUse, simultaneous: Bool = false) throws {
        if let connection {
            let key = try MeetingKeychain.read(connection.endpoint(), slot: connection.credentialSlot ?? .legacy(use))
            remote = CustomMeetingModel(connection: connection, key: key,
                                        session: CustomMeetingModel.makeSession(for: use, simultaneous: simultaneous))
        } else { remote = nil }
    }

    func translate(_ text: String, from: AppLanguage, to: AppLanguage) async throws -> String {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if from == to { return text }
        if let remote { return try await remote.translate(text, from: from, to: to) }
        let pair = LiveLanguagePair(source: from, target: to)
        if local[pair] == nil {
            let source = Locale.Language(identifier: from.rawValue), target = Locale.Language(identifier: to.rawValue)
            let availability = await LanguageAvailability().status(from: source, to: target)
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            guard availability == .installed else { throw MissingTranslationPack(pair: pair, supported: availability == .supported) }
            local[pair] = TranslationSession(installedSource: source, target: target)
        }
        guard let session = local[pair] else { throw CancellationError() }
        do { return try await session.translate(text).targetText }
        catch {
            local.removeValue(forKey: pair)
            throw error
        }
    }

    func cancel() {
        closed = true
        local.values.forEach { $0.cancel() }
        local.removeAll()
        remote?.session.invalidateAndCancel()
    }
}

@MainActor
final class TextTranslationRoute {
    private let from: AppLanguage
    private let to: AppLanguage
    private let pool: TextTranslationPool

    init(from: AppLanguage, to: AppLanguage, connection: MeetingConnection?, use: ModelUse) throws {
        self.from = from
        self.to = to
        pool = try TextTranslationPool(connection: connection, use: use)
    }
    func translate(_ text: String) async throws -> String { try await pool.translate(text, from: from, to: to) }
    func cancel() { pool.cancel() }
}
