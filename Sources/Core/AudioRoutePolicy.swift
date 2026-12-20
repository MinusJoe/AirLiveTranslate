import Foundation

struct RoutePortIdentity: Equatable {
    let uid: String
    let name: String

    /// Bluetooth input/output UIDs sometimes differ across HFP and A2DP.
    /// Accept a name match only if it identifies one headset microphone.
    func matchesHeadphones(_ output: Self?, microphones: [Self]) -> Bool {
        guard let output else { return false }
        if !uid.isEmpty && uid == output.uid { return true }
        guard !name.isEmpty, name == output.name else { return false }
        // A route change may have installed the new active UID before the
        // advertised inventory has replaced the old HFP/LE UID.
        return microphones.filter { $0.name == name }.count <= 1
    }
}

/// A manual read-aloud can start on the phone. It may never fall through to
/// the phone if headphones were selected when the button was tapped.
struct PronunciationRoute: Equatable {
    let outputID: String
    let headphones: Bool

    init?(requestedHeadphones: Bool, outputID: String, headphones: Bool, phoneSpeaker: Bool) {
        guard !outputID.isEmpty, headphones || (phoneSpeaker && !requestedHeadphones) else { return nil }
        self.outputID = outputID
        self.headphones = headphones
    }

    func accepts(outputID: String, headphones: Bool, phoneSpeaker: Bool) -> Bool {
        self.outputID == outputID && self.headphones == headphones && (headphones || phoneSpeaker)
    }
}

struct CaptureRouteIdentity: Equatable {
    let input: String
    let output: String
    let headphones: Bool
}

/// The user's strict setting is a capture constraint. Enrollment deliberately
/// opts out because the speaker is the person wearing the microphone.
enum ListeningFieldPolicy {
    case off, preferred, required

    init(source: CaptureSource, farField: Bool) {
        guard farField else { self = .off; return }
        switch source {
        case .automatic: self = .preferred
        case .phone: self = .off
        case .headset: self = .required
        }
    }

    func accepts(supported: Bool, enabled: Bool) -> Bool {
        self != .required || (supported && enabled)
    }
}

/// Automatic mode gets one bounded far-field negotiation, then one ordinary
/// headset negotiation. The budget is per phase, not per HFP/LE port ID.
struct AutomaticMicNegotiation {
    enum Step: Equatable {
        case waitForInventory, headset, retryOrdinary, phone
    }

    private(set) var requestingFarField: Bool
    private(set) var ordinaryReason: String?
    private(set) var phoneReason: String?
    private var waitingSince: TimeInterval?
    private var activatedAt: TimeInterval?
    private var phoneFallback = false
    private var waitingForLateCandidate = false
    private var retriedLateCandidate = false

    init(requestingFarField: Bool) {
        self.requestingFarField = requestingFarField
    }

    mutating func useOrdinary(reason: String) {
        requestingFarField = false
        ordinaryReason = reason
        waitingSince = nil
        activatedAt = nil
    }

    mutating func next(candidateUID: String?, activeUID: String?, headphones: Bool,
                       bluetooth: Bool, supported: Bool, enabled: Bool, now: TimeInterval) -> Step {
        if let candidateUID, candidateUID == activeUID, headphones {
            phoneFallback = false
            phoneReason = nil
            waitingSince = nil
            if activatedAt == nil { activatedAt = now }
            // The mic can be active before iOS confirms the far-field flag.
            if requestingFarField, bluetooth, supported, !enabled,
               now - (activatedAt ?? now) < 0.45 { return .waitForInventory }
            return .headset
        }
        activatedAt = nil
        if candidateUID == nil && !headphones && !bluetooth {
            waitingSince = nil
            phoneFallback = false
            phoneReason = nil
            return .phone
        }
        if phoneFallback {
            // A2DP can appear well before the microphone. If it turns up
            // during the phone-route stability check, try it immediately
            // once, without restarting the entire far-field negotiation.
            guard waitingForLateCandidate, !retriedLateCandidate, candidateUID != nil, headphones else { return .phone }
            retriedLateCandidate = true
            phoneFallback = false
            phoneReason = nil
            waitingSince = now
        }
        if waitingSince == nil { waitingSince = now }
        let elapsed = now - (waitingSince ?? now)
        let budget: TimeInterval = candidateUID == nil ? 0.45 : 1.45
        if elapsed < budget { return candidateUID == nil ? .waitForInventory : .headset }
        if requestingFarField && bluetooth {
            useOrdinary(reason: "远场输入未能接通，已使用耳机普通收音。")
            return .retryOrdinary
        }
        phoneFallback = true
        waitingForLateCandidate = candidateUID == nil
        phoneReason = candidateUID == nil
            ? "未找到匹配的耳机麦克风，已使用 iPhone 麦克风。"
            : "耳机麦克风未能接通，已切换到 iPhone 麦克风。"
        return .phone
    }

    func reason(for source: CaptureSource, policy: ListeningFieldPolicy, supported: Bool, enabled: Bool) -> String? {
        if source == .phone { return phoneReason }
        guard source == .headset, policy == .preferred, !enabled else { return nil }
        if let ordinaryReason { return ordinaryReason }
        return supported ? "系统未启用远场，已使用耳机普通收音。" : "当前输入未提供远场，已使用耳机普通收音。"
    }
}

/// Meter all channels over every full reporting interval, including the
/// beginning of a word that disappears before the last callback.
struct InputMeterWindow {
    private(set) var lastDecibels: Float?
    private var accumulated: Double = 0
    private var frames = 0
    private var samples = 0

    mutating func append(squareSum: Double, frameCount: Int, channelCount: Int, sampleRate: Double) -> Float? {
        guard squareSum.isFinite, squareSum >= 0, frameCount > 0, channelCount > 0,
              sampleRate.isFinite, sampleRate > 0 else { return nil }
        accumulated += squareSum
        frames += frameCount
        samples += frameCount * channelCount
        guard Double(frames) >= sampleRate / 10 else { return nil }
        let rms = sqrt(accumulated / Double(samples))
        self = InputMeterWindow()
        guard rms > 0 else { return 0 }
        let decibels = 20 * log10(rms)
        lastDecibels = Float(decibels)
        return Float(min(1, max(0, (decibels + 60) / 60)))
    }
}

enum LiveSpeechDelivery {
    case captions, waitForRoute, play

    init(starting: Bool, switching: Bool, headphones: Bool) {
        if switching { self = .waitForRoute }
        else if starting || !headphones { self = .captions }
        else { self = .play }
    }
}

/// Prefer the microphone belonging to the routed headset. With several
/// unselected headsets, leave the choice to the system and use the phone.
func preferredListeningMic(headsets: [RoutePortIdentity], output: RoutePortIdentity?,
                           active: RoutePortIdentity?) -> RoutePortIdentity? {
    if let output {
        // currentRoute may already contain both ports before availableInputs
        // advertises the active microphone. Keep that verified pair.
        if let active, active.uid == output.uid { return active }
        if let exact = headsets.first(where: { $0.uid == output.uid }) { return exact }
        let named = headsets.filter { $0.name == output.name }
        if let active, active.name == output.name, named.isEmpty || named.contains(active) { return active }
        if named.count == 1 { return named[0] }
        return nil
    }
    if let active, headsets.contains(active) { return active }
    return headsets.count == 1 ? headsets[0] : nil
}

/// Request a newly available input on the running session. Bluetooth may advertise
/// HFP before it can activate it. Retry without repeatedly stopping phone capture.
struct HeadsetInputRetry {
    private var candidate: String?
    private var routedToHeadphones = false
    private var nextAttempt: TimeInterval = 0
    private var delay: TimeInterval = 1

    mutating func deferUnreachable(_ uid: String, routed: Bool, now: TimeInterval) {
        if candidate != uid || (routed && !routedToHeadphones) {
            nextAttempt = now
            delay = 1
        }
        candidate = uid
        routedToHeadphones = routed
        nextAttempt = max(nextAttempt, now + delay)
        delay = min(routed ? 4 : 30, delay * 2)
    }

    mutating func shouldRequest(_ uid: String?, routed: Bool, now: TimeInterval) -> Bool {
        if uid != candidate || (routed && !routedToHeadphones) {
            candidate = uid
            delay = 1
            nextAttempt = now
        }
        routedToHeadphones = routed
        guard uid != nil, now >= nextAttempt else { return false }
        nextAttempt = now + delay
        // A headset the user has selected as output deserves a prompt
        // retry. Unrouted devices still receive a long backoff.
        delay = min(routed ? 4 : 30, delay * 2)
        return true
    }
}

/// The caller supplies only inputs of the requested kind. Once selected, never
/// jump to another device simply because its microphone has become available.
struct CaptureRouteNegotiation {
    let selectedHeadphones: RoutePortIdentity?
    private(set) var target: RoutePortIdentity?
    private var lastRequestUID: String?
    private var attempts = 0
    private var requestedAt: TimeInterval = 0
    private var stableInput: String?
    private var stableOutput: String?
    private var stableSince: TimeInterval = 0

    init(selectedHeadphones: RoutePortIdentity?) {
        self.selectedHeadphones = selectedHeadphones
    }

    mutating func choose(available: [RoutePortIdentity], active: RoutePortIdentity?,
                         output: RoutePortIdentity?) -> RoutePortIdentity? {
        if let pinned = target {
            if active?.uid == pinned.uid { return active }
            if let active, active.name == pinned.name, output?.name == pinned.name,
               available.filter({ $0.name == pinned.name }).count <= 1 {
                target = active
                return active
            }
            if let exact = available.first(where: { $0.uid == pinned.uid }) { return exact }
            // HFP/LE renegotiation can replace a port object. Use a replacement
            // only if its name is unique and the selected headset is still the output.
            if let output, output.name == pinned.name {
                let same = available.filter { $0.name == pinned.name }
                if same.count == 1 { target = same[0]; return target }
            }
            return nil
        }
        if let selectedHeadphones {
            if let active, active.uid == selectedHeadphones.uid { target = active }
            else if let same = available.first(where: { $0.uid == selectedHeadphones.uid }) { target = same }
            else {
                let named = available.filter { $0.name == selectedHeadphones.name }
                if named.count == 1 { target = named[0] }
                else if named.isEmpty, let active, output?.uid == selectedHeadphones.uid,
                        active.name == selectedHeadphones.name { target = active }
            }
        } else if let active { target = active }
        else if let output {
            let named = available.filter { $0.name == output.name }
            if named.count == 1 { target = named[0] }
        }
        if target == nil, selectedHeadphones == nil, available.count == 1 { target = available[0] }
        return target
    }

    mutating func shouldRequest(_ uid: String, activeUID: String?, now: TimeInterval) -> Bool {
        guard uid != activeUID else { return false }
        if uid != lastRequestUID { attempts = 0 }
        guard attempts == 0 || (attempts < 2 && now - requestedAt >= 1) else { return false }
        lastRequestUID = uid
        requestedAt = now
        attempts += 1
        return true
    }

    mutating func ready(input: String?, output: String?, capabilitiesOK: Bool, now: TimeInterval) -> Bool {
        guard let target, let input, target.uid == input, let output, capabilitiesOK else {
            stableInput = nil; stableOutput = nil
            return false
        }
        if stableInput != input || stableOutput != output {
            stableInput = input; stableOutput = output; stableSince = now
        }
        return now - stableSince >= 0.20
    }
}

enum AudioSessionSignal {
    case routeChanged, engineChanged, monoChanged, interruptionBegan, interruptionEnded, servicesLost

    var immediateStop: String? {
        switch self {
        case .interruptionBegan: return "音频会话被来电或其他系统音频中断。"
        case .servicesLost: return "系统音频服务已中断或重置。"
        default: return nil
        }
    }

    func pauseReason(routeFailure: String?, engineRunning: Bool, formatMatches: Bool) -> String? {
        if let immediateStop { return immediateStop }
        if let routeFailure { return routeFailure }
        if !engineRunning { return "系统已停止音频引擎。" }
        if !formatMatches { return "系统已改变当前音频采样率或声道，需要重建音频连接。" }
        return nil
    }
}
