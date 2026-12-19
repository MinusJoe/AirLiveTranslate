import AVFAudio
import Foundation

/// A single FIFO consumer owns conversion. Never do archival work on the
/// hardware tap and never make recognition depend on an optional recording.
final class LivePlaybackRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private let archive: OriginalSpeechArchive
    private let generation: UUID
    private let converter: PCMConverter
    private var failed = false

    init?(archive: OriginalSpeechArchive, generation: UUID) {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(OriginalSpeechArchive.sampleRate),
                                         channels: 1) else { return nil }
        self.archive = archive
        self.generation = generation
        self.converter = PCMConverter(to: format)
        archive.begin(generation: generation)
    }

    func consume(_ input: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !failed, archive.accepts(generation) else { return }
        do {
            guard let pcm = try converter.convert(input), let samples = pcm.floatChannelData?[0] else { return }
            archive.append(UnsafeBufferPointer(start: samples, count: Int(pcm.frameLength)), generation: generation)
        } catch {
            // The rest of this generation can no longer be aligned reliably.
            failed = true
            archive.close(generation: generation)
        }
    }
}
