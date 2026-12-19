import Foundation
import Translation

/// No recording, journal, speech queue or view-model access. The caller owns
/// confirmation and may discard any candidate after checking its source revision.
@MainActor
enum CaptionRepairService {
    static func propose(_ request: CaptionRepairRequest, profile: TranslationProfile,
                        use: ModelUse = .live) async throws -> CaptionRepairCandidate {
        try Task.checkCancellation()
        let plan = try CaptionRepairPlan(request, preferences: TranslationPreferences.load(),
                                         instructions: profile.connection == nil ? "" : profile.instructions)
        if let connection = profile.connection {
            let key = try MeetingKeychain.read(connection.endpoint(), slot: connection.credentialSlot ?? .legacy(use))
            let session = CustomMeetingModel.makeSession(for: use, repair: true)
            defer { session.invalidateAndCancel() }
            let client = CustomMeetingModel(connection: connection, key: key, session: session)
            let proposal = try await client.proposeCaptionRepair(plan)
            try Task.checkCancellation()
            return proposal
        }
        guard request.mode != .correct else {
            throw PipelineError.message("AI 纠错需要指定模型，也可用本机翻译包重译。")
        }
        return try await translateLocally(plan)
    }

    private static func translateLocally(_ plan: CaptionRepairPlan) async throws -> CaptionRepairCandidate {
        let request = plan.request
        let source = Locale.Language(identifier: request.source.rawValue)
        let target = Locale.Language(identifier: request.target.rawValue)
        let status = await LanguageAvailability().status(from: source, to: target)
        try Task.checkCancellation()
        guard status == .installed else {
            throw MissingTranslationPack(pair: .init(source: request.source, target: request.target), supported: status == .supported)
        }
        let session = TranslationSession(installedSource: source, target: target)
        defer { session.cancel() }
        let input = CaptionRepairLocalInput(plan: plan)
        let reply = try await session.translate(input.text)
        try Task.checkCancellation()
        if let value = input.unpack(reply.targetText) {
            return try plan.candidate(original: request.text, translated: value)
        }
        // A corrupted segment delimiter must never put adjacent lines into
        // the result. Translate the source alone, still entirely on-device.
        let plain = try await session.translate(request.text)
        try Task.checkCancellation()
        return try plan.candidate(original: request.text, translated: plain.targetText)
    }
}
