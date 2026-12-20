import Foundation

/// Only called from an explicitly selected action. The connection is a snapshot,
/// and each caller discards replies when its model or input changes.
@MainActor
enum ConfiguredAssistant {
    static func complete(connection: MeetingConnection, use: ModelUse = .summary,
                         instructions: String, input: String) async throws -> String {
        try Task.checkCancellation()
        guard !input.isEmpty, input.utf8.count <= 64_000 else {
            throw PipelineError.message("所选内容过长，请缩小范围。")
        }
        let key = try MeetingKeychain.read(connection.endpoint(), slot: connection.credentialSlot ?? .legacy(use))
        let session = CustomMeetingModel.makeSession(for: use, repair: true)
        defer { session.invalidateAndCancel() }
        let client = CustomMeetingModel(connection: connection, key: key, session: session)
        let text = try await client.completion(instructions: instructions, input: input)
        try Task.checkCancellation()
        return text
    }

    nonisolated static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        let invalid = PipelineError.message("模型未返回有效结果。")
        guard text.utf8.count <= 32_000 else { throw invalid }
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fence = String(repeating: "`", count: 3)
        if value.hasPrefix(fence), value.hasSuffix(fence) {
            value = value.components(separatedBy: .newlines).dropFirst().dropLast().joined(separator: "\n")
        }
        guard let decoded = try? JSONDecoder().decode(type, from: Data(value.utf8)) else { throw invalid }
        return decoded
    }
}
