import Foundation

typealias TranslationPartialHandler = @MainActor @Sendable (String) -> Void
typealias TranslationIncompatibilityHandler = @MainActor @Sendable (TranslationStreamMode) -> Void
typealias TranslationLocalFallback = @MainActor @Sendable () async throws -> String?

enum TranslationStreamMode: Equatable, Sendable {
    case events, buffered, omitParameter
}

/// Network frames can arrive much faster than a reader can see changes.
/// Forward the first text immediately, then coalesce per request. The final
/// value is always returned independently and never waits for this interval.
struct TranslationStreamCadence {
    private var last: TimeInterval?

    mutating func admit(at uptime: TimeInterval) -> Bool {
        guard uptime.isFinite else { return false }
        if let last, uptime - last < 0.06 { return false }
        last = uptime
        return true
    }
}

struct TranslationStreamResult: Sendable {
    let text: String
    let usedEvents: Bool
}

/// One decoder per request. Parse UTF-8 only after the entire SSE line has
/// arrived, regardless of how URLSession splits a multibyte character.
struct TranslationStreamDecoder {
    let api: MeetingAPI
    private static let responseLimit = 2_000_000
    private static let eventLimit = 512_000
    private static let textLimit = 32_768
    private static let hiddenTags: Set<String> = ["think", "thinking", "analysis", "reasoning"]
    private static var incomplete: PipelineError { .message("翻译流未完整结束，本段仅保留原文。") }
    private static var refused: PipelineError { .message("服务未提供可用译文，本段仅保留原文。") }
    private static var oversized: PipelineError { .message("翻译响应超过安全长度，已停止接收本段。") }

    private var received = 0
    private var jsonBody = Data()
    private var isJSON: Bool?
    private var line = Data()
    private var lastCR = false
    private var firstLine = true
    private var eventName = ""
    private var eventID: String?
    private var seenIDs: [String: Data] = [:]
    private var data = Data()
    private var lastSequence: Int?
    private var count = 0
    private var sawModelEvent = false
    private var chatStopped = false
    private var text = ""
    private var currentPart: (output: Int, content: Int)?
    private var partStart = 0
    private var lastPreview = ""
    private var completedText: String?
    var isComplete: Bool { completedText != nil }

    init(api: MeetingAPI) { self.api = api }

    /// Returns the cumulative answer only on a new visible delta. Never feed
    /// this provisional value into the transcript, speech queue or context.
    mutating func append(_ byte: UInt8) throws -> String? {
        if isComplete { return nil }
        received += 1
        guard received <= Self.responseLimit else { throw Self.oversized }
        if isJSON == nil {
            if byte == 32 || byte == 9 || byte == 10 || byte == 13 { return nil }
            isJSON = byte == 123 // A compatible endpoint may ignore stream:true.
        }
        if isJSON == true {
            jsonBody.append(byte)
            return nil
        }
        let skipLF = lastCR && byte == 10
        lastCR = byte == 13
        if skipLF { return nil }
        if byte == 10 || byte == 13 { return try consumeLine() }
        guard line.count < Self.eventLimit else { throw Self.oversized }
        line.append(byte)
        return nil
    }

    mutating func finish() throws -> TranslationStreamResult {
        if isJSON == true {
            let json = try Self.object(jsonBody)
            let value: String
            switch api {
            case .responses:
                value = try Self.responseText(json) ?? ""
            case .chat:
                try Self.checkMessage(json)
                guard let first = (json["choices"] as? [[String: Any]])?.first,
                      first["finish_reason"] as? String == "stop",
                      let message = first["message"] as? [String: Any] else { throw Self.incomplete }
                try Self.checkMessage(first)
                try Self.checkMessage(message)
                value = message["content"] as? String ?? ""
            }
            return TranslationStreamResult(text: try Self.visible(value, final: true), usedEvents: false)
        }
        // A complete terminal marker can arrive directly before EOF.
        if !line.isEmpty { _ = try consumeLine() }
        if !data.isEmpty { _ = try consumeEvent() }
        guard let completedText else {
            if sawModelEvent || received == 0 { throw TranslationServiceIssue.interrupted }
            throw Self.incomplete
        }
        return TranslationStreamResult(text: completedText, usedEvents: true)
    }

    private mutating func consumeLine() throws -> String? {
        guard var field = String(data: line, encoding: .utf8) else { throw Self.incomplete }
        line.removeAll(keepingCapacity: true)
        if firstLine, field.first == "\u{FEFF}" { field.removeFirst() }
        firstLine = false
        if field.isEmpty { return try consumeEvent() }
        if field.hasPrefix(":") { return nil }
        guard let colon = field.firstIndex(of: ":") else { return nil }
        let name = field[..<colon]
        var value = field[field.index(after: colon)...]
        if value.first == " " { value = value.dropFirst() }
        switch name {
        case "event": eventName = String(value)
        case "id": eventID = value.isEmpty ? nil : String(value)
        case "data":
            guard data.count + value.utf8.count + 1 <= Self.eventLimit else { throw Self.oversized }
            if !data.isEmpty { data.append(10) }
            data.append(contentsOf: value.utf8)
        default: break
        }
        return nil
    }

    private mutating func consumeEvent() throws -> String? {
        defer {
            eventName = ""
            eventID = nil
            data = Data()
        }
        if eventName == "error" || eventName == "response.failed" || eventName == "response.incomplete" || eventName == "response.cancelled" {
            throw Self.incomplete
        }
        if eventName.hasPrefix("response.refusal.") { throw Self.refused }
        guard !data.isEmpty else { return nil }
        count += 1
        guard count <= 8192 else { throw Self.oversized }
        if String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
            guard api == .chat, chatStopped else { throw Self.incomplete }
            completedText = try Self.visible(text, final: true)
            return nil
        }
        let payload = try Self.object(data)
        // Only event identifiers identify replays. Chat's JSON "id" is
        // constant for an entire answer, and repeated words can be intentional.
        if let sequence = payload["sequence_number"] as? Int {
            if let lastSequence, sequence <= lastSequence { return nil }
            lastSequence = sequence
        } else if let eventID {
            // Some proxies reuse the completion ID on every event. A new
            // body under that same ID is not a replay.
            if seenIDs[eventID] == data { return nil }
            seenIDs[eventID] = data
        }
        switch api {
        case .responses:
            let kind = payload["type"] as? String ?? eventName
            if kind.hasPrefix("response.") { sawModelEvent = true }
            switch kind {
            case "response.refusal.delta", "response.refusal.done": throw Self.refused
            case "error", "response.failed", "response.incomplete", "response.cancelled": throw Self.incomplete
            case "response.content_part.added", "response.content_part.done":
                if let part = payload["part"] as? [String: Any], part["type"] as? String == "refusal" { throw Self.refused }
                return nil
            case "response.output_item.added", "response.output_item.done":
                if let item = payload["item"] as? [String: Any] {
                    try Self.checkMessage(item)
                    if let content = item["content"] as? [[String: Any]],
                       content.contains(where: { $0["type"] as? String == "refusal" }) { throw Self.refused }
                }
                return nil
            case "response.output_text.delta", "response.output_text.done":
                let output = payload["output_index"] as? Int ?? 0
                let content = payload["content_index"] as? Int ?? 0
                if let previous = currentPart, previous != (output, content) {
                    guard (output, content) > previous else { throw Self.incomplete }
                    partStart = text.utf8.count
                }
                currentPart = (output, content)
                if kind == "response.output_text.delta" {
                    guard let delta = payload["delta"] as? String else { throw Self.incomplete }
                    text += delta
                } else {
                    guard let full = payload["text"] as? String else { throw Self.incomplete }
                    text = String(decoding: text.utf8.prefix(partStart), as: UTF8.self) + full
                }
            case "response.completed":
                guard let final = payload["response"] as? [String: Any],
                      final["status"] as? String == "completed" else { throw Self.incomplete }
                completedText = try Self.visible(Self.responseText(final) ?? text, final: true)
                return nil
            default: return nil // Ignore metadata, reasoning summaries and tool deltas.
            }
        case .chat:
            guard let choices = payload["choices"] as? [[String: Any]] else { throw Self.incomplete }
            sawModelEvent = true
            guard let choice = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else { return nil }
            guard !chatStopped else { throw Self.incomplete }
            let delta = choice["delta"] as? [String: Any] ?? [:]
            try Self.checkMessage(delta)
            if let reason = choice["finish_reason"] as? String {
                guard reason == "stop" else { throw Self.incomplete }
                chatStopped = true
            }
            guard let value = delta["content"] as? String else { return nil }
            text += value
        }
        let preview = try Self.visible(text, final: false)
        guard !preview.isEmpty, preview != lastPreview else { return nil }
        lastPreview = preview
        return preview
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["error"] == nil || json["error"] is NSNull else { throw incomplete }
        return json
    }

    private static func checkMessage(_ message: [String: Any]) throws {
        for field in ["refusal", "tool_calls", "function_call"] {
            guard let value = message[field], !(value is NSNull) else { continue }
            if let empty = value as? String, empty.isEmpty { continue }
            if let empty = value as? [Any], empty.isEmpty { continue }
            throw refused
        }
    }

    private static func responseText(_ response: [String: Any]) throws -> String? {
        guard response["status"] as? String == "completed",
              response["incomplete_details"] == nil || response["incomplete_details"] is NSNull,
              response["error"] == nil || response["error"] is NSNull else { throw incomplete }
        try checkMessage(response)
        if response["output"] == nil { return response["output_text"] as? String }
        guard let output = response["output"] as? [[String: Any]] else { throw incomplete }
        var result = ""
        for message in output {
            if message["type"] as? String == "refusal" { throw refused }
            guard message["type"] as? String == "message" else { continue }
            try checkMessage(message)
            guard message["status"] == nil || message["status"] as? String == "completed",
                  let content = message["content"] as? [[String: Any]] else { throw incomplete }
            for part in content {
                if part["type"] as? String == "refusal" { throw refused }
                try checkMessage(part)
                if part["type"] as? String == "output_text" {
                    guard let piece = part["text"] as? String else { throw incomplete }
                    result += piece
                }
            }
        }
        return result
    }

    /// Some compatible providers embed private reasoning in content instead
    /// of a separate field. Hold partial tags and suppress entire hidden spans.
    static func visible(_ raw: String, final: Bool) throws -> String {
        guard raw.utf8.count <= textLimit else { throw oversized }
        var rest = raw[...], result = ""
        var hidden: [String] = []
        while let start = rest.firstIndex(of: "<") {
            if hidden.isEmpty { result += rest[..<start] }
            rest = rest[start...]
            guard let end = rest.firstIndex(of: ">") else {
                if !final { rest = ""; break }
                if hiddenTags.contains(where: { rest.lowercased().hasPrefix("<" + $0) }) { throw incomplete }
                break
            }
            let token = rest[...end]
            let name = token.dropFirst().dropLast().lowercased().split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            if hiddenTags.contains(name) {
                hidden.append(name)
            } else if name.hasPrefix("/"), hiddenTags.contains(String(name.dropFirst())) {
                guard hidden.popLast() == String(name.dropFirst()) else { throw incomplete }
            } else if hidden.isEmpty { result += token }
            rest = rest[rest.index(after: end)...]
        }
        if hidden.isEmpty { result += rest }
        else if final { throw incomplete }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if final && result.isEmpty { throw refused }
        return result
    }
}
