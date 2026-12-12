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
    private var memory = TranslationMemory()
    private var contextRevision = UUID()
    private let contextual: Bool

    init(connection: MeetingConnection?, use: ModelUse, simultaneous: Bool = false, contextual: Bool = true) throws {
        self.contextual = contextual
        if let connection {
            let key = try MeetingKeychain.read(connection.endpoint(), slot: connection.credentialSlot ?? .legacy(use))
            remote = CustomMeetingModel(connection: connection, key: key,
                                        session: CustomMeetingModel.makeSession(for: use, simultaneous: simultaneous))
        } else { remote = nil }
    }

    func translate(_ text: String, from: AppLanguage, to: AppLanguage, cachedLocal: String? = nil) async throws -> String {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if from == to { resetContext(); return text }
        let pair = LiveLanguagePair(source: from, target: to)
        let prefs = TranslationPreferences.load()
        if !prefs.usesContext { resetContext() }
        let revision = contextRevision
        let hints = memory.hints(for: text, pair: pair, preferences: prefs)
        let translated: String
        if let exact = hints.terms.first(where: { $0.term.caseInsensitiveCompare(text) == .orderedSame }) {
            translated = exact.equivalent
        } else if hints.terms.isEmpty, let local = prefs.scene.expression(text, from: from, to: to) {
            translated = local
        } else if let remote {
            translated = try await remote.translate(text, from: from, to: to, hints: hints)
        } else if let cachedLocal, !cachedLocal.isEmpty, hints.terms.isEmpty,
                  LocalTranslationInput(original: text, hints: hints).text == text {
            translated = cachedLocal
        } else {
            translated = try await translateLocal(text, pair: pair, hints: hints)
        }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if contextual && prefs.usesContext && revision == contextRevision && !translated.isEmpty {
            memory.add(text, pair: pair)
        }
        return translated
    }

    func resetContext() {
        contextRevision = UUID()
        memory = TranslationMemory()
    }

    private func translateLocal(_ text: String, pair: LiveLanguagePair, hints: TranslationHints) async throws -> String {
        let from = pair.source, to = pair.target
        if local[pair] == nil {
            let source = Locale.Language(identifier: from.rawValue), target = Locale.Language(identifier: to.rawValue)
            let availability = await LanguageAvailability().status(from: source, to: target)
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            guard availability == .installed else { throw MissingTranslationPack(pair: pair, supported: availability == .supported) }
            local[pair] = TranslationSession(installedSource: source, target: target)
        }
        guard let session = local[pair] else { throw CancellationError() }
        do {
            let request = LocalTranslationInput(original: text, hints: hints)
            if request.text != text {
                let result = try await session.translate(request.text)
                try Task.checkCancellation()
                if let output = request.unpack(result.targetText) { return output }
            }
            return try await session.translate(text).targetText
        }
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
