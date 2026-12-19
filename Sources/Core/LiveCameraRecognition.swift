import Foundation

/// One highlighted VisionKit item, one translation in flight, no queue of
/// previous views. This value is recreated on each camera session.
struct LiveCameraRecognition {
    enum Display: Equatable {
        case searching, oversized
        case reading(String)
        case result(original: String, translated: String?)
    }
    struct Request: Equatable, Sendable {
        let id = UUID()
        let text: String
    }

    static let characterLimit = 1_200
    private(set) var display: Display = .searching
    private var candidate = ""
    private var changedAt = 0.0
    private var lastRequest = -Double.infinity
    private(set) var pending: Request?
    private var recent: [(original: String, translated: String)] = []

    /// Only whitespace is normalized. Changing a price, punctuation, case or
    /// negation must invalidate the old reading, even on the same tracked item.
    mutating func observe(_ raw: String?, at time: TimeInterval) {
        guard time.isFinite else { return }
        let raw = raw ?? ""
        guard raw.utf8.count <= Self.characterLimit * 4, raw.count <= Self.characterLimit else {
            if !candidate.isEmpty { changedAt = time }
            candidate = ""
            display = .oversized
            return
        }
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if text.isEmpty {
            if !candidate.isEmpty { changedAt = time }
            candidate = ""
            display = .searching
            return
        }
        guard text != candidate else { return }
        candidate = text
        changedAt = time
        display = .searching
    }

    /// VisionKit may emit just one event for stationary text. Measure dwell
    /// against the current tracked item, without requiring another camera event.
    mutating func request(at time: TimeInterval) -> Request? {
        guard time.isFinite, time - changedAt >= 0.4 else { return nil }
        // Only a stable change retires the old request. A transient loss of
        // focus must not resend the same sign. Neither a cache hit nor an
        // empty view needs to wait for an obsolete provider response.
        if pending?.text != candidate { pending = nil }
        guard !candidate.isEmpty else { return nil }
        if case .result = display { return nil }
        if let hit = recent.first(where: { $0.original == candidate }) {
            display = .result(original: candidate, translated: hit.translated)
            return nil
        }
        display = .reading(candidate)
        guard pending == nil, time - lastRequest >= 1 else { return nil }
        let request = Request(text: candidate)
        lastRequest = time
        pending = request
        return request
    }

    func isCurrent(_ request: Request) -> Bool {
        guard pending == request, candidate == request.text, case .reading = display else { return false }
        return true
    }

    /// Only the current owner can release the slot or publish a result.
    @discardableResult
    mutating func complete(_ request: Request, translated: String?) -> Bool {
        guard pending == request else { return false }
        let current = isCurrent(request)
        pending = nil
        guard current else { return false }
        display = .result(original: request.text, translated: translated)
        if let translated {
            recent.append((request.text, translated))
            if recent.count > 16 { recent.removeFirst() }
        }
        return true
    }
}
