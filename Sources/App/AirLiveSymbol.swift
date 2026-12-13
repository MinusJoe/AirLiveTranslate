import SwiftUI

enum AirLiveSymbol: String, CaseIterable {
    case listen = "waveform"
    case translate = "character.bubble"
    case records = "clock"
    case close = "xmark"
    case cloud = "cloud"
    case viewfinder = "viewfinder"
    case options = "slider.horizontal.3"
    case testTranslation = "text.bubble"
    case fallback = "arrow.left.arrow.right"
    case minutes = "list.bullet.rectangle"
    case settings = "gearshape"
    case captions = "captions.bubble"
    case conversation = "person.2"
    case voiceprint = "waveform.circle"
    case counter = "arrow.up.and.down.circle"
    case participants = "person.3"
    case speaker = "speaker.wave.2"
    case headphones = "headphones.circle"
    case microphone = "mic"
    case phoneInput = "iphone"
    case earbudInput = "earbuds"
    case headphoneOutput = "headphones"
    case changingRoute = "arrow.triangle.2.circlepath"
    case appAudio = "play.rectangle.on.rectangle"
    case languageDirection = "arrow.forward"
    case notice = "exclamationmark.triangle.fill"
    case speaking = "waveform.circle.fill"
    case replay = "arrow.uturn.backward.circle"
    case start = "play.fill"
    case pause = "pause.fill"
    case stop = "stop.fill"
    case confirm = "checkmark"
    case previous = "arrow.backward.circle"
    case next = "arrow.forward.circle"
    case pin = "pin.fill"
    case follow = "arrow.down.circle.fill"
    case speakerChoice = "chevron.up.chevron.down"
    case exportFile = "square.and.arrow.up"
    case addService = "plus"
    case ready = "checkmark.circle.fill"
    case models = "square.3.layers.3d"
    case more = "ellipsis.circle"
    case sentenceDetails = "ellipsis"
    case collapseDetails = "chevron.up"
    case followUp = "questionmark.bubble"
    case repeatQuestion = "arrow.counterclockwise"
    case slowQuestion = "tortoise"
    case writeNumber = "number"
    case typeReply = "keyboard"
    case download = "arrow.down.circle"
    case cached = "internaldrive"
    case retry = "arrow.clockwise.circle"
    case unavailable = "minus.circle"
    case languages = "globe"
    case edit = "pencil.circle"
}

extension Image {
    init(airLive symbol: AirLiveSymbol) { self.init(systemName: symbol.rawValue) }
}

extension DialoguePlayback {
    var symbol: AirLiveSymbol {
        switch self {
        case .earpiece: return .headphones
        case .phoneSpeaker: return .speaker
        }
    }
}

extension DialogueQuestion {
    var symbol: AirLiveSymbol {
        switch self {
        case .repeatLast: return .repeatQuestion
        case .slower: return .slowQuestion
        case .writeNumber: return .writeNumber
        case .confirm: return .followUp
        }
    }
}
