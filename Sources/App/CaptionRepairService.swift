import Foundation
import FoundationModels
import Translation

@Generable
private struct OnDeviceCaptionRepair {
    @Guide(description: "The one reviewed source line in its original language. Preserve all factual details. Copy the input verbatim when uncertain.")
    let original: String
    @Guide(description: "A faithful translation of just that source line, without extra context, alternatives or explanations.")
    let translated: String
}

/// No recording, journal, speech queue or view-model access. The caller owns
/// confirmation and may discard any candidate after checking its source revision.
@MainActor
enum CaptionRepairService {
    static var localCorrectionAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    static func supportsLocalCorrection(source: AppLanguage, target: AppLanguage) -> Bool {
        let model = SystemLanguageModel.default
        return localCorrectionAvailable && model.supportsLocale(Locale(identifier: source.rawValue)) &&
            model.supportsLocale(Locale(identifier: target.rawValue))
    }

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
        if request.mode == .correct {
            guard supportsLocalCorrection(source: request.source, target: request.target) else {
                throw PipelineError.message("本机 Apple 智能暂不可用于这组语言。可选只重译、手动改字或其他模型。")
            }
            let model = LanguageModelSession(instructions: plan.instructions)
            let answer = try await model.respond(to: plan.encodedInput(), generating: OnDeviceCaptionRepair.self)
            try Task.checkCancellation()
            return try plan.candidate(original: answer.content.original, translated: answer.content.translated)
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
