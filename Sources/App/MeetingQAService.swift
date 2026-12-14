import Foundation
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
