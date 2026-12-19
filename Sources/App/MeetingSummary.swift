import Foundation

enum MeetingSummary {
    static func generate(_ minutes: MeetingMinutes, remote: MeetingConnection,
                         progress: @MainActor (Int, Int) throws -> Void) async throws -> String {
        try Task.checkCancellation()
        let key = try MeetingKeychain.read(remote.endpoint(), slot: remote.credentialSlot ?? .legacy(.summary))
        let client = CustomMeetingModel(connection: remote, key: key, session: CustomMeetingModel.makeSession())
        defer { client.session.invalidateAndCancel() }
        let chunks = minutes.summaryChunks()
        var result = MeetingFindings()
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            try await progress(index + 1, chunks.count)
            try Task.checkCancellation()
            let facts = try await client.findings(for: chunk)
            for fact in facts { result.add(fact, from: minutes, allowedSources: chunk.sources) }
        }
        return result.formatted
    }
}
