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
    private var blockedEndpoint: TranslationEndpointFailure?
    private var memory = TranslationMemory()
    private var contextRevision = UUID()
    private let contextual: Bool
    private let simultaneous: Bool
    private let dialogue: Bool
    private let instructions: String
    private let automaticFallback: Bool
    private let comparing: Bool
    private let personalLibrary: PersonalTranslationLibrary?
    private(set) var memoryMatch: PersonalTranslationMatch?
    private let defaults: UserDefaults
    private var streamMode: TranslationStreamMode = .events
    private let healthStore: TranslationHealthStore
    private(set) var streamStatus: String
    private(set) var firstResponseSeconds: Double?
    private(set) var usedLocalFallback = false
    private(set) var missingFallbackPack: LiveLanguagePair?
    var onStatusChange: (@MainActor (String, Double?) -> Void)?

    convenience init(connection: MeetingConnection?, use: ModelUse, simultaneous: Bool = false, contextual: Bool = true,
                     instructions: String = "", automaticFallback: Bool = false, healthStore: TranslationHealthStore? = nil,
                     comparing: Bool = false, usePersonalMemory: Bool = true) throws {
        let client: CustomMeetingModel?
        if let connection {
            let key = try MeetingKeychain.read(connection.endpoint(), slot: connection.credentialSlot ?? .legacy(use))
            client = CustomMeetingModel(connection: connection, key: key,
                                        session: CustomMeetingModel.makeSession(for: use, simultaneous: simultaneous))
        } else { client = nil }
        let eligible = usePersonalMemory && contextual && !comparing && use != .summary
        self.init(client: client, defaults: .standard, use: use, simultaneous: simultaneous, contextual: contextual,
                  instructions: instructions, automaticFallback: automaticFallback, healthStore: healthStore, comparing: comparing,
                  personalLibrary: eligible ? .shared : nil)
    }

    // A mock client and isolated preferences exercise routing without touching
    // a real endpoint, Keychain item, user glossary or local language pack.
    init(client: CustomMeetingModel?, defaults: UserDefaults, use: ModelUse, simultaneous: Bool = false,
         contextual: Bool = true, instructions: String = "", automaticFallback: Bool = false,
         healthStore: TranslationHealthStore? = nil, comparing: Bool = false,
         personalLibrary: PersonalTranslationLibrary? = nil) {
        self.remote = client
        self.defaults = defaults
        self.comparing = comparing
        self.personalLibrary = comparing || !contextual || use == .summary ? nil : personalLibrary
        self.contextual = contextual && !comparing
        self.simultaneous = simultaneous && use == .live
        self.dialogue = use == .dialogue
        self.instructions = instructions
        self.automaticFallback = automaticFallback && client != nil && !comparing
        self.healthStore = healthStore ?? TranslationHealthStore()
        streamStatus = client == nil ? "本机翻译" : "等待首个响应"
    }

    func translate(_ text: String, from: AppLanguage, to: AppLanguage, cachedLocal: String? = nil,
                   localFallback: TranslationLocalFallback? = nil,
                   localReady: (@MainActor @Sendable () -> Bool)? = nil,
                   listening: ListeningSchedule? = nil,
                   onPartial: TranslationPartialHandler? = nil) async throws -> String {
        memoryMatch = nil
        try checkActive()
        usedLocalFallback = false
        missingFallbackPack = nil
        firstResponseSeconds = nil
        if from == to { resetContext(); status("同语种 · 保留原文"); return text }
        let pair = LiveLanguagePair(source: from, target: to)
        let prefs = TranslationPreferences.load(defaults)
        if !prefs.usesContext { resetContext() }
        let revision = contextRevision
        let hints = memory.hints(for: text, pair: pair, preferences: prefs)
        let personal = hints.terms.isEmpty
            ? personalLibrary?.match(text, source: from, target: to, preferences: prefs) : nil
        if let personal, personal.isExact {
            // No request, context insertion or draft publication. A later
            // remote request must never inherit this saved correction.
            resetContext()
            status(personal.label)
            try checkActive()
            memoryMatch = personal
            return personal.entry.translated
        }
        let translated: String
        if let shortcut = localShortcut(for: text, pair: pair, hints: hints) {
            status(shortcut.status)
            translated = shortcut.text
        } else {
            let cached = cachedLocal.flatMap { value -> String? in
                guard !comparing, !value.isEmpty, hints.terms.isEmpty, LocalTranslationInput(original: text, hints: hints).text == text else { return nil }
                return value
            }
            if let remote {
                if let blockedEndpoint { throw blockedEndpoint }
                translated = try await translateWithModel(remote, text: text, pair: pair, hints: hints,
                                                          cached: cached, localFallback: comparing ? nil : localFallback,
                                                          localReady: localReady, listening: listening, onPartial: onPartial)
            } else {
                status("本机翻译")
                if let cached { translated = cached }
                else { translated = try await translateLocal(text, pair: pair, hints: hints) }
            }
        }
        try checkActive()
        if contextual && !usedLocalFallback && prefs.usesContext && revision == contextRevision && !translated.isEmpty {
            memory.add(text, pair: pair)
        }
        if let personal, !translated.isEmpty,
           personalLibrary?.isCurrent(personal, original: text, source: from, target: to) == true {
            memoryMatch = personal
        }
        return translated
    }

    func localShortcut(for text: String, pair: LiveLanguagePair, hints: TranslationHints) -> (text: String, status: String)? {
        guard !comparing else { return nil }
        if let exact = hints.terms.first(where: { $0.term.caseInsensitiveCompare(text) == .orderedSame }) {
            return (exact.equivalent, "本机术语")
        }
        guard hints.terms.isEmpty, remote == nil || (contextual && instructions.isEmpty),
              let phrase = hints.scene.expression(text, from: pair.source, to: pair.target) else { return nil }
        return (phrase, "本机场景短语")
    }

    private func checkActive() throws {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
    }

    private func status(_ message: String, response: Double? = nil) {
        guard !closed, !Task.isCancelled else { return }
        let previous = firstResponseSeconds
        if let response { firstResponseSeconds = response }
        guard message != streamStatus || firstResponseSeconds != previous else { return }
        streamStatus = message
        onStatusChange?(message, firstResponseSeconds)
    }

    private func installed(_ pair: LiveLanguagePair, cached: String?) async -> Bool {
        guard !closed, !Task.isCancelled else { return false }
        if cached != nil || local[pair] != nil { return true }
        let source = Locale.Language(identifier: pair.source.rawValue)
        let target = Locale.Language(identifier: pair.target.rawValue)
        let availability = await LanguageAvailability().status(from: source, to: target)
        if availability == .supported && !Task.isCancelled && !closed { missingFallbackPack = pair }
        return availability == .installed
    }

    private func translateWithModel(_ model: CustomMeetingModel, text: String, pair: LiveLanguagePair,
                                    hints: TranslationHints, cached: String?, localFallback: TranslationLocalFallback?,
                                    localReady: (@MainActor @Sendable () -> Bool)?,
                                    listening: ListeningSchedule?,
                                    onPartial: TranslationPartialHandler?) async throws -> String {
        let route = automaticFallback ? healthStore.route(for: model.connection, at: ProcessInfo.processInfo.systemUptime) : .model
        let canSwitch: @MainActor @Sendable () async -> Bool = {
            guard !Task.isCancelled, !self.closed else { return false }
            // In hybrid mode the caller owns the parallel Apple task. An
            // installed language pair alone does not mean that task succeeded.
            if localFallback != nil { return localReady?() == true }
            return await self.installed(pair, cached: cached)
        }
        var triedLocal = false
        // The local task for a fresh hybrid segment has only just been
        // scheduled. Give it the same bounded grace as a failed request
        // before probing a service that is still cooling down.
        let waitForLocal = listening != nil && localFallback != nil
        if route == .local, await canSwitch() || waitForLocal {
            try checkActive()
            triedLocal = true
            do {
                if let local = try await fallback(text, pair: pair, hints: hints, cached: cached,
                                                  localFallback: localFallback, issue: nil) { return local }
                // A pending hybrid translation can miss the initial grace
                // period but become ready while the provider is responding.
                if waitForLocal { triedLocal = false }
            } catch {
                try checkActive()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                // No request has been sent for this phrase yet. A local engine
                // failure should let it probe the authorized service early.
            }
        }
        try checkActive()
        status(route == .model ? "等待首个响应" : "正在尝试恢复模型")
        let progress = TranslationServiceProgress()
        do {
            let reply: TranslationStreamResult
            if let onPartial {
                let standard = TranslationLatencyBudget.streaming(simultaneous: simultaneous, dialogue: dialogue,
                                                                  characters: text.count, listening: listening != nil)
                let budget = listening?.adjust(standard) ?? standard
                reply = try await progress.run(budget: budget, automatic: automaticFallback && !triedLocal,
                                               awaitingLocalResult: waitForLocal,
                                               canUseLocal: canSwitch, fetch: {
                    try self.checkActive()
                    return try await model.translateStreaming(text, from: pair.source, to: pair.target, hints: hints,
                                                              instructions: self.instructions, semanticBreaks: self.simultaneous && listening != nil,
                                                              mode: self.streamMode, totalBudget: budget.total,
                                                              onIncompatible: { mode in
                        guard !self.closed, !Task.isCancelled else { return }
                        self.streamMode = mode
                        self.status("兼容模式 · 等待整段")
                    }, onPartial: { partial in
                        guard !self.closed, !Task.isCancelled else { return }
                        progress.receivedText()
                        self.status("流式接收", response: progress.firstResponseSeconds)
                        onPartial(partial)
                    })
                })
                try checkActive()
                if streamMode == .events && !reply.usedEvents { streamMode = .buffered }
            } else {
                // Documents and media jobs have their own batching and deadlines.
                let result = try await model.translate(text, from: pair.source, to: pair.target,
                                                       hints: hints, instructions: instructions)
                reply = TranslationStreamResult(text: result, usedEvents: false)
            }
            try checkActive()
            progress.receivedText()
            healthStore.reset(model.connection)
            let label = onPartial == nil ? "整段返回" : (reply.usedEvents ? "流式完成" : "兼容模式 · 整段返回")
            status(route == .model ? label : "模型已恢复 · " + label, response: progress.firstResponseSeconds)
            return reply.text
        } catch {
            try checkActive()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            guard let issue = TranslationServiceIssue.classify(error) else {
                healthStore.reset(model.connection)
                if let failure = error as? TranslationEndpointFailure, failure.blocksSession {
                    blockedEndpoint = failure
                    resetContext()
                    status("服务已停用 · HTTP \(failure.code)")
                    throw failure
                }
                status("模型请求失败")
                throw error
            }
            // Hybrid mode can already have a complete translation from its
            // parallel local preview even when proactive switching is disabled.
            if !triedLocal && (automaticFallback || localFallback != nil) {
                let available: Bool
                if localFallback != nil { available = true }
                else { available = await installed(pair, cached: cached) }
                try checkActive()
                if available {
                    do {
                        if let result = try await fallback(text, pair: pair, hints: hints, cached: cached,
                                                           localFallback: localFallback, issue: issue) { return result }
                    } catch {
                        try checkActive()
                        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                        // Keep the recoverable transport cause for a listening
                        // session even if the installed Apple translator failed.
                        guard listening != nil else { throw error }
                    }
                }
                if waitForLocal && automaticFallback && missingFallbackPack == nil {
                    _ = await installed(pair, cached: cached)
                    try checkActive()
                }
                status(issue.label + " · 无可用本机译文")
            } else { status(issue.label) }
            throw error
        }
    }

    private func fallback(_ text: String, pair: LiveLanguagePair, hints: TranslationHints, cached: String?,
                          localFallback: TranslationLocalFallback?, issue: TranslationServiceIssue?) async throws -> String? {
        try checkActive()
        let result: String?
        do {
            if let localFallback { result = try await localFallback() }
            else if let cached { result = cached }
            else { result = try await translateLocal(text, pair: pair, hints: hints) }
        } catch {
            try checkActive()
            status("本机翻译未完成")
            throw error
        }
        try checkActive()
        guard let text = result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        usedLocalFallback = true
        resetContext()
        if automaticFallback, issue != nil, let remote {
            healthStore.switchedToLocal(for: remote.connection, at: ProcessInfo.processInfo.systemUptime)
        }
        status((issue?.label ?? "模型冷却中") + " · 使用本机")
        return text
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
        memoryMatch = nil
        onStatusChange = nil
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

    var firstResponseSeconds: Double? { pool.firstResponseSeconds }
    var streamStatus: String { pool.streamStatus }
    var usedLocalFallback: Bool { pool.usedLocalFallback }
    var onStatusChange: (@MainActor (String, Double?) -> Void)? {
        get { pool.onStatusChange }
        set { pool.onStatusChange = newValue }
    }

    init(from: AppLanguage, to: AppLanguage, connection: MeetingConnection?, use: ModelUse,
         instructions: String = "", automaticFallback: Bool = false, healthStore: TranslationHealthStore? = nil) throws {
        self.from = from
        self.to = to
        pool = try TextTranslationPool(connection: connection, use: use, instructions: instructions,
                                       automaticFallback: automaticFallback, healthStore: healthStore,
                                       usePersonalMemory: false)
    }
    func translate(_ text: String, onPartial: TranslationPartialHandler? = nil) async throws -> String {
        try await pool.translate(text, from: from, to: to, onPartial: onPartial)
    }
    func cancel() { pool.cancel() }
}
