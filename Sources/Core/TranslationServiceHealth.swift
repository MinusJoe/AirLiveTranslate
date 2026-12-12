import Foundation

/// Keep a denied or misconfigured endpoint out of the microphone loop until
/// a new session has been explicitly started. No request payload is retained.
struct TranslationEndpointFailure: LocalizedError, Equatable, Sendable {
    let code: Int
    let hint: String
    var blocksSession: Bool {
        // A 400/422 can be caused by the content or length of just one
        // phrase. Do not disable subsequent utterances on that evidence.
        (300..<400).contains(code) || [401, 403, 404, 405].contains(code)
    }
    var errorDescription: String? { "模型服务返回 HTTP \(code)。\(hint)" }
}

/// Only an interrupted transport or temporary service outage qualifies for a
/// local failover. Protocol errors, refusals and credential failures stay visible.
enum TranslationServiceIssue: LocalizedError, Equatable, Sendable {
    case slow, interrupted, offline, unavailable(Int)

    static func temporaryHTTP(_ status: Int) -> Self? {
        switch status {
        case 408, 429, 500...599: return .unavailable(status)
        default: return nil
        }
    }

    static func classify(_ error: Error) -> Self? {
        if let issue = error as? Self { return issue }
        guard let url = error as? URLError else { return nil }
        switch url.code {
        case .timedOut: return .slow
        case .networkConnectionLost: return .interrupted
        case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost,
             .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff: return .offline
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .slow: return "模型响应慢"
        case .interrupted: return "模型连接中断"
        case .offline: return "网络不可用"
        case .unavailable(429): return "模型限流或额度不足"
        case .unavailable(let status): return "服务暂不可用（HTTP \(status)）"
        }
    }

    var errorDescription: String? {
        switch self {
        case .unavailable(429): return "模型服务返回 HTTP 429。服务限流或额度不足。"
        case .interrupted: return "翻译流未完整结束，请检查网络后重试。"
        default: return label + "，请稍后再试。"
        }
    }
}

/// This state belongs to one pool and its authorized service. Recovery uses the
/// next real utterance, never a background ping or a replay of previous speech.
struct TranslationServiceHealth {
    enum Route: Equatable { case model, local, probe }
    static let cooldown: TimeInterval = 20
    private var retryAfter: TimeInterval?

    func route(at uptime: TimeInterval) -> Route {
        guard let retryAfter else { return .model }
        return uptime < retryAfter ? .local : .probe
    }

    mutating func switchedToLocal(at uptime: TimeInterval) {
        retryAfter = uptime + Self.cooldown
    }

}

/// A workspace can replace its pool for every translation without losing the
/// service cooldown. Connection descriptors have keychain references only.
@MainActor
final class TranslationHealthStore {
    private var entries: [(connection: MeetingConnection, health: TranslationServiceHealth)] = []

    func route(for connection: MeetingConnection, at uptime: TimeInterval) -> TranslationServiceHealth.Route {
        entries.first { $0.connection == connection }?.health.route(at: uptime) ?? .model
    }

    func switchedToLocal(for connection: MeetingConnection, at uptime: TimeInterval) {
        reset(connection)
        var health = TranslationServiceHealth()
        health.switchedToLocal(at: uptime)
        if entries.count == 8 { entries.removeFirst() }
        entries.append((connection, health))
    }

    func reset(_ connection: MeetingConnection) {
        entries.removeAll { $0.connection == connection }
    }
}

struct TranslationLatencyBudget: Sendable {
    let first: TimeInterval
    let stall: TimeInterval
    let total: TimeInterval

    static func streaming(simultaneous: Bool, dialogue: Bool, characters: Int, listening: Bool = false) -> Self {
        if simultaneous { return Self(first: 4.5, stall: 5, total: 12) }
        if dialogue { return Self(first: 6, stall: 6, total: 15) }
        if listening { return Self(first: 6, stall: 6, total: 12) }
        if characters > 256 { return Self(first: 12, stall: 12, total: 120) }
        return Self(first: 6, stall: 6, total: 30)
    }

    func deadline(start: TimeInterval, lastText: TimeInterval?, automatic: Bool) -> TimeInterval {
        guard automatic else { return start + total }
        return min(start + total, lastText.map { $0 + stall } ?? (start + first))
    }
}

/// A single timer watches each active request. Only visible answer text can
/// postpone an idle timeout, so heartbeats and private reasoning never do.
@MainActor
final class TranslationServiceProgress {
    private let start = ProcessInfo.processInfo.systemUptime
    private var lastText: TimeInterval?
    private(set) var firstResponseSeconds: TimeInterval?

    func receivedText() {
        let now = ProcessInfo.processInfo.systemUptime
        if firstResponseSeconds == nil { firstResponseSeconds = now - start }
        lastText = now
    }

    func run(budget: TranslationLatencyBudget, automatic: Bool, awaitingLocalResult: Bool = false,
             canUseLocal: @escaping @MainActor @Sendable () async -> Bool,
             fetch: @escaping @MainActor @Sendable () async throws -> TranslationStreamResult) async throws -> TranslationStreamResult {
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of: TranslationStreamResult.self) { group in
            group.addTask { try await fetch() }
            group.addTask {
                try await self.watch(budget: budget, automatic: automatic, awaitingLocalResult: awaitingLocalResult,
                                     canUseLocal: canUseLocal)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return result
        }
    }

    private func watch(budget: TranslationLatencyBudget, automatic: Bool, awaitingLocalResult: Bool,
                       canUseLocal: @MainActor @Sendable () async -> Bool) async throws -> TranslationStreamResult {
        var allowSwitch = automatic
        while true {
            try Task.checkCancellation()
            let deadline = budget.deadline(start: start, lastText: lastText, automatic: allowSwitch)
            let now = ProcessInfo.processInfo.systemUptime
            if deadline > now {
                try await Task.sleep(for: .seconds(deadline - now))
                continue
            }
            guard now < start + budget.total else { throw URLError(.timedOut) }
            // An unavailable language pair must not interrupt a working service.
            // A delta might arrive while iOS checks its installed resources.
            let ready = await canUseLocal()
            try Task.checkCancellation()
            if ready, deadline == budget.deadline(start: start, lastText: lastText, automatic: true) {
                throw TranslationServiceIssue.slow
            }
            if !ready && awaitingLocalResult {
                // Unlike a missing language pack, the concurrent local draft
                // can finish shortly after the initial soft deadline.
                let left = start + budget.total - ProcessInfo.processInfo.systemUptime
                if left > 0 { try await Task.sleep(for: .seconds(min(left, 0.15))) }
            } else { allowSwitch = ready }
        }
    }
}
