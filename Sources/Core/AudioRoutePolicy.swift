import Foundation

struct RoutePortIdentity: Equatable {
    let uid: String
    let name: String
}

struct CaptureRouteIdentity: Equatable {
    let input: String
    let output: String
    let headphones: Bool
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

    mutating func shouldRequest(_ uid: String?, routed: Bool, now: TimeInterval) -> Bool {
        if uid != candidate || (routed && !routedToHeadphones) {
            candidate = uid
            delay = 1
            nextAttempt = now
        }
        routedToHeadphones = routed
        guard uid != nil, now >= nextAttempt else { return false }
        nextAttempt = now + delay
        delay = min(30, delay * 2)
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
