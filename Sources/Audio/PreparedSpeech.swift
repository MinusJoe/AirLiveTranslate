import AVFAudio
import Foundation

/// One short, confirmed utterance. No player, audio session, or file access.
/// A prepared stream is promoted only after all its converted PCM, including
/// the resampler tail, has been accepted. A miss never delays normal synthesis.
@MainActor
final class PreparedSpeech {
    struct Key: Equatable {
        let id: UUID
        let text: String
        let language: AppLanguage
        let voiceID: String
        let rate: Float
        let route: UUID
        let output: String
        let side: OutputSide
        let format: AVAudioFormat
    }

    // Finished is called on a synthesizer queue. Do not require a main actor
    // round-trip to make a completed stream visible to the next speaker.
    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private var success = false
        func finish() {
            lock.lock()
            success = true
            lock.unlock()
        }
        var ready: Bool {
            lock.lock()
            defer { lock.unlock() }
            return success
        }
    }

    let key: Key
    let producer: SpeechPCMProducer
    private let completion: Completion
    private let continuation: SpeechPCMProducer.Stream.Continuation
    private var stream: SpeechPCMProducer.Stream?
    private var synthesizer: AVSpeechSynthesizer?
    private var deadline: Task<Void, Never>?

    init?(key: Key) {
        guard !key.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              key.text.count <= 96, key.text.utf8.count <= 384,
              SpeechPacing.estimatedDuration(text: key.text, language: key.language) <= 5,
              key.rate.isFinite, (0.35...0.65).contains(key.rate),
              (8_000...96_000).contains(key.format.sampleRate),
              (1...2).contains(Int(key.format.channelCount)),
              key.format.commonFormat == .pcmFormatFloat32, !key.format.isInterleaved else { return nil }
        self.key = key
        // 75 packets x 80ms = 6 seconds. SpeechPCMProducer throws if a packet
        // would be dropped. Never play a truncated prefix in that case.
        let pipe = SpeechPCMProducer.Stream.makeStream(bufferingPolicy: .bufferingOldest(75))
        let marker = Completion()
        completion = marker
        stream = pipe.stream
        continuation = pipe.continuation
        producer = SpeechPCMProducer(format: key.format, side: key.side, live: true,
                                     continuation: pipe.continuation)
        pipe.continuation.onTermination = { termination in
            if case .finished(nil) = termination { marker.finish() }
        }
    }

    func start(voice: AVSpeechSynthesisVoice) {
        guard stream != nil, synthesizer == nil, voice.identifier == key.voiceID else { return }
        let synth = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: key.text)
        utterance.voice = voice
        utterance.rate = key.rate
        synthesizer = synth
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.cancel()
        }
        synth.write(utterance, toBufferCallback: producer.receive)
    }

    func take(matching requested: Key) -> SpeechPCMProducer.Stream? {
        guard requested == key, completion.ready, let result = stream else {
            cancel()
            return nil
        }
        deadline?.cancel()
        deadline = nil
        stream = nil
        synthesizer = nil
        return result
    }

    func cancel() {
        deadline?.cancel()
        deadline = nil
        stream = nil
        continuation.finish(throwing: CancellationError())
        if !completion.ready { synthesizer?.stopSpeaking(at: .immediate) }
        synthesizer = nil
    }
}
