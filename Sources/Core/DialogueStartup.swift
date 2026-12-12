import Foundation

/// The capture owner has already obtained any required translation approval
/// and prepared the selected translation pairs before it chooses a start order.
enum DialogueStartup: Equatable, Sendable {
    case prepareThenCapture
    case captureThenPrepare
    case resume

    init(enrollment: Bool, restoring: Bool, required: Int, onDevice: Int) {
        if enrollment { self = .prepareThenCapture }
        else if restoring { self = .resume }
        else if required > 0 && required == onDevice { self = .captureThenPrepare }
        else { self = .prepareThenCapture }
    }

    /// A completed microphone session may still own pending text. The
    /// original authorization never follows a changed provider or wording.
    static func permitsText(_ approved: TranslationProfile, current: TranslationProfile, localOnly: Bool) -> Bool {
        approved.connection == nil || (!localOnly && approved == current)
    }
}
