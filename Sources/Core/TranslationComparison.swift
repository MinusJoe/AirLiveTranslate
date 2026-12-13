import Foundation

/// Only the explicitly listed destinations receive a comparison request.
/// The same model served under different credentials is a different choice.
struct ComparisonTarget: Hashable, Identifiable, Sendable {
    let name: String
    let connection: MeetingConnection?
    var id: MeetingConnection? { connection }
    static let local = ComparisonTarget(name: "Apple 本机翻译", connection: nil)

    static func candidates(in catalog: ModelCatalog) -> [Self] {
        var seen = Set<MeetingConnection>()
        var result = [Self.local]
        for service in catalog.services {
            for model in [service.config.model] + service.options {
                var connection = service.config
                connection.model = model
                if seen.insert(connection).inserted {
                    result.append(Self(name: service.title + " · " + model, connection: connection))
                }
            }
        }
        return result
    }
}

struct TranslationComparison: Equatable {
    static let maximum = 3
    private(set) var targets: [ComparisonTarget] = [.local]

    /// Inline dual translation targets exactly the selected text service and Apple.
    /// A saved provider elsewhere in the catalog does not opt text into sending.
    static func textPair(in catalog: ModelCatalog, localOnly: Bool) -> Self? {
        guard let remote = catalog.profile(for: .text, localOnly: localOnly).connection,
              let provider = ComparisonTarget.candidates(in: catalog).first(where: { $0.connection == remote }) else {
            return nil
        }
        var selection = Self()
        selection.toggle(provider)
        return selection
    }

    mutating func toggle(_ option: ComparisonTarget) {
        if let index = targets.firstIndex(where: { $0.connection == option.connection }) {
            targets.remove(at: index)
        } else if targets.count < Self.maximum {
            targets.append(option)
        }
    }

    func validate(catalog: ModelCatalog, localOnly: Bool) -> Bool {
        guard !localOnly, catalog.travelLocalOnly != true,
              (2...Self.maximum).contains(targets.count) else { return false }
        let candidates = Set(ComparisonTarget.candidates(in: catalog))
        return targets.allSatisfy { candidates.contains($0) }
    }
}

enum ComparedText: Equatable {
    case waiting
    case draft(String)
    case complete(String)
    case failure(String)

    var exportable: String? {
        guard case .complete(let text) = self, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
