import SwiftUI

enum AirLiveSymbol: String, CaseIterable {
    case listen = "waveform"
    case translate = "character.bubble"
    case tools = "square.grid.2x2"
    case records = "clock"
    case close = "xmark"
    case trash = "trash"
    static let save: Self = .confirm
    case replace = "arrow.2.squarepath"
    case skip = "forward.end.fill"
    case reset = "arrow.counterclockwise.circle"
    case key = "key"
    case newConversation = "plus.bubble"
    case cloud = "cloud"
    case viewfinder = "viewfinder"
    case options = "slider.horizontal.3"
    case testTranslation = "text.bubble"
    case fallback = "arrow.left.arrow.right"
    case minutes = "doc.text"
    case settings = "gearshape"
    case captions = "captions.bubble"
    case conversation = "person.2"
    case voiceprint = "waveform.path"
    case counter = "arrow.up.arrow.down"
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
    case replay = "arrow.uturn.backward"
    case start = "play.fill"
    case pause = "pause.fill"
    case stop = "stop.fill"
    case confirm = "checkmark"
    case previous = "chevron.backward"
    case next = "chevron.forward"
    case pin = "pin.fill"
    case follow = "arrow.down.circle.fill"
    case speakerChoice = "chevron.up.chevron.down"
    case exportFile = "square.and.arrow.up"
    case addService = "plus"
    case ready = "checkmark.circle.fill"
    case models = "square.3.layers.3d"
    case more = "ellipsis"
    static let sentenceDetails: Self = .more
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
    case edit = "pencil"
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
