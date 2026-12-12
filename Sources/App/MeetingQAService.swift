import Foundation
import FoundationModels

@Generable
private struct LocalMeetingQAItem {
    @Guide(description: "One short Chinese statement directly supported by the cited excerpt. Keep names, numbers and qualifiers.")
    let answer: String
    @Guide(description: "The supplied original source number, never its position in the array.")
    let number: Int
    @Guide(description: "The entire original quote copied exactly from that numbered source.")
    let quote: String
}

@Generable
private struct LocalMeetingQAResult {
    @Guide(description: "Up to three supported answers, each with a distinct source number. Return an empty array when evidence is insufficient.")
    let answers: [LocalMeetingQAItem]
}

enum MeetingQAService {
    static func search(_ question: String, snapshot: MeetingQASnapshot) async throws -> [MeetingQAReference] {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) { try snapshot.search(question) }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: { worker.cancel() }
    }

    static func apple(_ request: MeetingQARequest) async throws -> [MeetingQAAnswer] {
        try Task.checkCancellation()
        if let reason = MeetingSummary.unavailableReason { throw PipelineError.message(reason) }
        let input = try request.input()
        guard input.count <= 2200 else { throw PipelineError.message("所选原句过长，请减少引用后重试。") }
        let model = LanguageModelSession(instructions: MeetingQARequest.instructions)
        let result = try await model.respond(to: input, generating: LocalMeetingQAResult.self)
        try Task.checkCancellation()
        var answers: [MeetingQAAnswer] = []
        for row in result.content.answers.prefix(12) {
            guard let hit = request.verified(answer: row.answer, number: row.number, quote: row.quote),
                  !answers.contains(where: { $0.id == hit.id }) else { continue }
            answers.append(hit)
            if answers.count == 3 { break }
        }
        return answers
    }

    /// Called only after the user reviews the exact projection and endpoint.
    /// Never substitute a provider or reuse a live translation credential.
    @MainActor static func online(_ request: MeetingQARequest, confirmed: MeetingConnection,
                                  preferences: MeetingModelPreferences) async throws -> [MeetingQAAnswer] {
        try Task.checkCancellation()
        guard !preferences.travelLocalOnly, preferences.remote(for: .summary) == confirmed else {
            throw PipelineError.message("总结服务或离线设置已改变，请重新确认。")
        }
        let secret = try MeetingKeychain.read(confirmed.endpoint(), slot: confirmed.credentialSlot ?? .legacy(.summary))
        let session = CustomMeetingModel.makeSession(for: .summary, repair: true)
        defer { session.invalidateAndCancel() }
        let service = CustomMeetingModel(connection: confirmed, key: secret, session: session)
        let output = try await service.meetingAnswers(request)
        try Task.checkCancellation()
        guard !preferences.travelLocalOnly, preferences.remote(for: .summary) == confirmed else { throw CancellationError() }
        return output
    }
}

extension CustomMeetingModel {
    func meetingAnswers(_ request: MeetingQARequest) async throws -> [MeetingQAAnswer] {
        try Task.checkCancellation()
        let result = try await completion(instructions: MeetingQARequest.instructions, input: request.input())
        try Task.checkCancellation()
        return try request.decode(result)
    }
}
