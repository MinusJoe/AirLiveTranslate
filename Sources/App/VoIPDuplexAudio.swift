import AVFAudio
import Foundation

/// Captures the local microphone and plays translated audio on the same
/// play-and-record session used by CallKit. The transport owns the remote
/// signaling and translation service.
@MainActor
final class VoIPDuplexAudio {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var outputFormat: AVAudioFormat?
    private var transport: VoIPMediaTransport?

    func start(transport: VoIPMediaTransport) throws {
        self.transport = transport
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat,
                                options: [.allowBluetoothHFP, .defaultToSpeaker])
        try session.setActive(true)
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        let output = engine.outputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, output.sampleRate > 0 else {
            throw PipelineError.message("VoIP 音频格式不可用。")
        }
        outputFormat = output
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: output)
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let data = Self.encodePCM16(buffer)
            guard !data.isEmpty else { return }
            let rate = Int(buffer.format.sampleRate.rounded())
            Task {
                try? await self.transport?.sendAudio(data, sampleRate: rate, channels: 1)
            }
        }
        engine.prepare()
        try engine.start()
    }

    func play(_ data: Data, sampleRate: Int, channels: Int) {
        guard let outputFormat, sampleRate > 0, channels == 1 else { return }
        guard let sourceFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                               sampleRate: Double(sampleRate), channels: 1,
                                               interleaved: false),
              let source = AVAudioPCMBuffer(pcmFormat: sourceFormat,
                                            frameCapacity: AVAudioFrameCount(data.count / 2)) else { return }
        source.frameLength = source.frameCapacity
        data.withUnsafeBytes { raw in
            guard let sourceData = source.int16ChannelData?[0], let base = raw.baseAddress else { return }
            memcpy(sourceData, base, min(data.count, Int(source.frameLength) * 2))
        }
        guard let converter = AVAudioConverter(from: sourceFormat, to: outputFormat) else { return }
        let ratio = outputFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(source.frameLength) * ratio) + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        _ = converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .endOfStream; return nil }
            supplied = true
            status.pointee = .haveData
            return source
        }
        guard error == nil, output.frameLength > 0 else { return }
        player.scheduleBuffer(output)
        if !player.isPlaying { player.play() }
    }

    func stop() {
        if engine.inputNode.numberOfInputs > 0 { engine.inputNode.removeTap(onBus: 0) }
        player.stop()
        engine.stop()
        transport = nil
        outputFormat = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static func encodePCM16(_ buffer: AVAudioPCMBuffer) -> Data {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return Data() }
        let count = Int(buffer.frameLength)
        var values = [Int16](repeating: 0, count: count)
        for index in 0..<count {
            let value = max(-1, min(1, channel[index]))
            values[index] = Int16((value * Float(Int16.max)).rounded())
        }
        return values.withUnsafeBytes { Data($0) }
    }
}

