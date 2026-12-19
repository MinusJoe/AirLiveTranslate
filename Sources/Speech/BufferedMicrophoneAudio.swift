import AVFAudio
import Foundation
import Speech
import FluidAudio

/// One per microphone generation. The converter has a single FIFO reader.
/// Inference runs separately with a bounded backlog and private model state.
final class LiveVoiceMonitor: @unchecked Sendable {
    private struct Block: Sendable {
        let index: Int
        let samples: [Float]
    }
    private let channel = AsyncStream<Block>.makeStream(bufferingPolicy: .bufferingNewest(4))
    private let converter: PCMConverter
    private let lock = NSLock()
    private var evidence = SileroEvidence()
    private var pending: [Float] = []
    private var index = 0
    private var worker: Task<Void, Never>?
    private var failed = false
    private let mode: ListeningNoise
    private let report: @MainActor @Sendable (String) -> Void

    init?(mode: ListeningNoise, report: @escaping @MainActor @Sendable (String) -> Void) {
        guard mode != .off, VadManager.sampleRate == 16000, VadManager.chunkSize == 4096,
              let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1) else { return nil }
        self.report = report
        self.mode = mode
        converter = PCMConverter(to: format)
    }

    @MainActor
    func start(library: ModelLibrary, offline: Bool) {
        let stream = channel.stream
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let manager = try await library.loadVoiceDetector(offline: offline)
                try Task.checkCancellation()
                var state = VadStreamState.initial()
                var expected = 0
                var ready = false
                for await block in stream {
                    try Task.checkCancellation()
                    if expected != block.index { state = .initial() }
                    let result = try await manager.processStreamingChunk(block.samples, state: state)
                    try Task.checkCancellation()
                    guard let self else { return }
                    state = result.state
                    expected = block.index + 1
                    self.lock.withLock { self.evidence.append(index: block.index, probability: result.probability) }
                    if !ready {
                        ready = true
                        await self.report("Silero VAD")
                    }
                }
            } catch {
                if !Task.isCancelled { self?.disable() }
            }
        }
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        guard !lock.withLock({ failed }) else { return }
        do {
            guard let mono = try converter.convert(buffer) else { return }
            guard let samples = mono.floatChannelData?[0] else { disable(); return }
            pending.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(mono.frameLength)))
            while pending.count >= VadManager.chunkSize {
                channel.continuation.yield(Block(index: index, samples: Array(pending.prefix(VadManager.chunkSize))))
                pending.removeFirst(VadManager.chunkSize)
                index += 1
            }
        } catch { disable() }
    }

    func rejects(_ update: RecognitionUpdate) -> Bool {
        lock.withLock { !failed && evidence.isNoise(start: update.start, end: update.end, mode: mode) }
    }

    private func disable() {
        lock.withLock { failed = true }
        channel.continuation.finish()
        Task { @MainActor [report] in report("基础检测 · Silero 暂不可用") }
    }

    deinit { channel.continuation.finish(); worker?.cancel() }
}

/// One tap and one consumer for the whole session. A single FIFO spans model warmup
/// and live input, so switching to recognition cannot duplicate or reorder the opening.
final class BufferedMicrophoneAudio: @unchecked Sendable {
    let format: AVAudioFormat
    private let maxFrames: Int
    private let lock = NSLock()
    private let wake = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var slots: [AVAudioPCMBuffer?]
    private var head = 0
    private var count = 0
    private var frames = 0
    private var acceptedFrames: Int64 = 0
    private var closed = false
    private var inputEnded = false
    private var failure: PipelineError?
    private var savedSpeech: LivePlaybackRecorder?
    private var monitor: LiveVoiceMonitor?

    func attachVoiceMonitor(_ value: LiveVoiceMonitor) { lock.withLock { monitor = value } }
    func detectedNoise(_ update: RecognitionUpdate) -> Bool {
        let current = lock.withLock { monitor }
        return current?.rejects(update) == true
    }
    private var enhanceHeadset = false
    private var noiseMode: ListeningNoise = .off
    private var appliedGain: Float = 1

    var headsetGain: Float {
        lock.lock()
        defer { lock.unlock() }
        return appliedGain
    }

    /// Call after the route is known and before assigning the sole reader.
    func enableHeadsetEnhancement() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, !inputEnded else { return }
        enhanceHeadset = true
    }

    func configureNoise(_ mode: ListeningNoise) {
        lock.withLock { noiseMode = mode }
    }

    private func reportGain(_ gain: Float) {
        lock.lock()
        appliedGain = gain
        lock.unlock()
    }

    var capturedSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(acceptedFrames) / format.sampleRate
    }

    var queuedSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(frames) / format.sampleRate
    }

    /// A failed tap can precede the main-actor failure callback. Check the
    /// producer before replacing a previous conversation or starting recognition.
    func validateOpening(allowFinishedInput: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        if let failure { throw failure }
        guard !closed, !inputEnded || allowFinishedInput else { throw CancellationError() }
    }

    init(format: AVAudioFormat, seconds: Double = 15, byteLimit: Int = 16 * 1024 * 1024, blockLimit: Int = 4096) {
        self.format = format
        let planes = format.isInterleaved ? 1 : Int(format.channelCount)
        let frameBytes = max(1, Int(format.streamDescription.pointee.mBytesPerFrame) * planes)
        maxFrames = min(Int(format.sampleRate * seconds), byteLimit / frameBytes)
        slots = Array(repeating: nil, count: max(1, blockLimit))
    }

    /// Returns a failure only to the first failing tap callback, so it can stop the
    /// session immediately even if analyzer preparation is still suspended.
    func append(_ borrowed: AVAudioPCMBuffer) -> PipelineError? {
        lock.lock()
        guard !closed, !inputEnded else { lock.unlock(); return nil }
        let length = Int(borrowed.frameLength)
        guard length > 0 else { lock.unlock(); return nil }
        let error: PipelineError
        if borrowed.format != format {
            error = .message("麦克风格式已改变，已停止听译。请重新开始。")
        } else if length > maxFrames - frames || count == slots.count {
            error = .message("语音识别未能及时接收音频，内存暂存已满。本次听译已停止，请重试。")
        } else if let owned = PCMUtilities.copy(borrowed) {
            slots[(head + count) % slots.count] = owned
            count += 1
            frames += length
            acceptedFrames += Int64(length)
            lock.unlock()
            wake.continuation.yield(())
            return nil
        } else {
            error = .message("无法暂存开头语音，已停止听译。")
        }
        failure = error
        clearLocked()
        lock.unlock()
        wake.continuation.finish()
        return error
    }

    private func clearLocked() {
        closed = true
        savedSpeech = nil
        slots.removeAll()
        frames = 0
        count = 0
    }

    func discard() {
        lock.lock()
        clearLocked()
        lock.unlock()
        wake.continuation.finish()
    }

    /// End the producer while allowing the analyzer to read the final queued frames.
    func finishInput() {
        lock.lock()
        inputEnded = true
        lock.unlock()
        wake.continuation.finish()
    }

    private func pop() throws -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }
        if let failure { throw failure }
        if closed { throw CancellationError() }
        guard count > 0, let next = slots[head] else { return nil }
        slots[head] = nil
        head = (head + 1) % slots.count
        count -= 1
        frames -= Int(next.frameLength)
        return next
    }

    struct Reader {
        fileprivate let queue: BufferedMicrophoneAudio
        fileprivate var signals: AsyncStream<Void>.Iterator
        fileprivate let savedSpeech: LivePlaybackRecorder?
        fileprivate let monitor: LiveVoiceMonitor?
        fileprivate var gain: HeadsetGain?
        fileprivate var filters: [HeadsetHighPass]
        fileprivate var envelope: ListeningNoiseEnvelope
        fileprivate var detector = AdaptiveSpeechDetector()

        mutating func next() async throws -> AVAudioPCMBuffer? {
            guard let buffer = try await read() else { return nil }
            savedSpeech?.consume(buffer)
            if !filters.isEmpty { improveSpeech(in: buffer) }
            monitor?.consume(buffer)
            return buffer
        }

        /// Read-owned PCM only. Leave the tap, meter and optional replay audio untouched.
        private mutating func improveSpeech(in buffer: AVAudioPCMBuffer) {
            guard let channels = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            let stride = buffer.format.isInterleaved ? channelCount : 1
            guard channelCount > 0, filters.count == channelCount, count > 0 else { return }
            var next = gain
            let rate = buffer.format.sampleRate
            for slice in HeadsetGain.ranges(frames: count, sampleRate: rate) {
                var strongest = HeadsetChannelLevel()
                var peak: Float = 0
                for c in 0..<channelCount {
                    let data = buffer.format.isInterleaved ? channels[0].advanced(by: c) : channels[c]
                    var filter = filters[c]
                    var level = HeadsetChannelLevel()
                    for i in slice {
                        let sample = filter.process(data[i * stride])
                        data[i * stride] = sample
                        level.add(sample)
                    }
                    filters[c] = filter
                    if level.energy > strongest.energy { strongest = level }
                    peak = max(peak, level.peak)
                }
                let seconds = Double(slice.count) / rate
                let noise = detector.noise(strongest, seconds: seconds, mode: envelope.mode)
                let attenuation = envelope.update(noise: noise, seconds: seconds)
                let ramp = next?.update(rms: strongest.rms, peak: strongest.peak, seconds: seconds,
                                       inSpeechBand: strongest.inSpeechBand(seconds: seconds) &&
                                           (envelope.mode == .off || !noise), allChannelPeak: peak) ?? (start: Float(1), end: Float(1))
                let start = ramp.start * attenuation.start
                let end = ramp.end * attenuation.end
                guard start != 1 || end != 1 else { continue }
                let step = (end - start) / Float(max(1, slice.count - 1))
                for c in 0..<channelCount {
                    let data = buffer.format.isInterleaved ? channels[0].advanced(by: c) : channels[c]
                    for i in slice {
                        data[i * stride] *= start + Float(i - slice.lowerBound) * step
                    }
                }
            }
            gain = next
            if let next { queue.reportGain(next.factor) }
        }

        private mutating func read() async throws -> AVAudioPCMBuffer? {
            while true {
                try Task.checkCancellation()
                if let buffer = try queue.pop() { return buffer }
                if await signals.next() == nil {
                    // Report a producer failure even if it occurred between pop and next.
                    return try queue.pop()
                }
            }
        }
    }

    func enableOriginalPlayback(_ recorder: LivePlaybackRecorder) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, !inputEnded else { return }
        savedSpeech = recorder
    }

    func makeReader() -> Reader {
        lock.lock()
        defer { lock.unlock() }
        let filters = enhanceHeadset || noiseMode != .off
            ? Array(repeating: HeadsetHighPass(sampleRate: format.sampleRate, cutoff: noiseMode == .strong ? 105 : 80),
                    count: Int(format.channelCount)) : []
        return Reader(queue: self, signals: wake.stream.makeAsyncIterator(), savedSpeech: savedSpeech, monitor: monitor,
                      gain: enhanceHeadset ? HeadsetGain() : nil, filters: filters,
                      envelope: ListeningNoiseEnvelope(mode: noiseMode))
    }
}

/// SpeechAnalyzer pulls from the FIFO at its consumption rate. In particular, a
/// multi-second opening is not burst-written into a second, smaller input stream.
struct CapturedSpeechInput: AsyncSequence, Sendable {
    typealias Element = AnalyzerInput
    let audio: BufferedMicrophoneAudio
    let format: AVAudioFormat

    struct AsyncIterator: AsyncIteratorProtocol {
        var reader: BufferedMicrophoneAudio.Reader
        let converter: PCMConverter
        private var tail = ArraySlice<AVAudioPCMBuffer>()
        private var reachedEnd = false
        init(reader: BufferedMicrophoneAudio.Reader, converter: PCMConverter) {
            self.reader = reader
            self.converter = converter
        }
        mutating func next() async throws -> AnalyzerInput? {
            while true {
                try Task.checkCancellation()
                if reachedEnd { return tail.popFirst().map { AnalyzerInput(buffer: $0) } }
                guard let buffer = try await reader.next() else {
                    reachedEnd = true
                    tail = ArraySlice(try converter.finish())
                    continue
                }
                if let converted = try converter.convert(buffer) { return AnalyzerInput(buffer: converted) }
            }
        }
    }

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(reader: audio.makeReader(), converter: PCMConverter(to: format))
    }
}
