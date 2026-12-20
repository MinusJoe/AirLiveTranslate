import AVFAudio
import AudioToolbox
import CoreMedia
#if canImport(ScreenCaptureKit)
@preconcurrency import ScreenCaptureKit
#elseif !targetEnvironment(simulator)
#error("The iPhone build needs an SDK with iOS ScreenCaptureKit.")
#endif

enum LiveAudioInput: String {
    case microphone, appPlayback
    case handsFreeCall

    var usesMicrophone: Bool { self != .appPlayback }
    var title: String {
        switch self {
        case .microphone: return "周围讲话"
        case .appPlayback: return "其他 App 播放声音"
        case .handsFreeCall: return "通话免提收音"
        }
    }

    static var supportsAppPlayback: Bool {
        #if canImport(ScreenCaptureKit)
        if #available(iOS 27, *) { return true }
        #endif
        return false
    }
}

@MainActor
protocol PlaybackSharingSession: AnyObject {
    func stop() -> Task<Void, Never>?
}

enum PlaybackSelectionError: Error {
    case cancelled
}

#if canImport(ScreenCaptureKit)
/// One instance per user-authorized share. The picker lives on the main actor,
/// while the system delivers audio buffers in order on a dedicated queue.
@available(iOS 27, *)
@MainActor
final class AppPlaybackCapture: NSObject, PlaybackSharingSession, SCContentSharingPickerObserver, SCStreamDelegate {
    private let picker = SCContentSharingPicker.shared
    private let output: PlaybackAudioOutput
    private let onStop: @MainActor (String, Bool) -> Void
    private var selection: CheckedContinuation<SCContentFilter, Error>?
    private var stream: SCStream?
    private var starting: Task<Void, Error>?
    private var closed = false
    private var observingPicker = false

    init(onLevel: @escaping @MainActor (Float) -> Void,
         onStop: @escaping @MainActor (String, Bool) -> Void) throws {
        self.onStop = onStop
        self.output = try PlaybackAudioOutput(onLevel: onLevel, onFailure: { onStop($0, true) })
        super.init()
    }

    static func configuration() -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = PlaybackAudioOutput.sampleRate
        config.channelCount = 1
        return config
    }

    func start(presentPicker: @MainActor (SCContentSharingPicker) -> Void = { $0.present() }) async throws -> BufferedMicrophoneAudio {
        try Task.checkCancellation()
        let filter: SCContentFilter = try await withCheckedThrowingContinuation { continuation in
            guard !closed, !Task.isCancelled else {
                continuation.resume(throwing: CancellationError())
                return
            }
            selection = continuation
            var config = SCContentSharingPickerConfiguration()
            config.showsMicrophoneControl = false
            picker.defaultConfiguration = config
            picker.add(self)
            observingPicker = true
            picker.isActive = true
            presentPicker(picker)
        }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let candidate = SCStream(filter: filter, configuration: Self.configuration(), delegate: self)
        stream = candidate
        try candidate.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
        let start = Task { try await candidate.startCapture() }
        starting = start
        try await start.value
        starting = nil
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return output.audio
    }

    func stop() -> Task<Void, Never>? {
        guard !closed else { return nil }
        closed = true
        if observingPicker {
            picker.remove(self)
            picker.isActive = false
            observingPicker = false
        }
        resolve(.failure(CancellationError()))
        output.audio.discard()
        guard let stream else { return nil }
        self.stream = nil
        let start = starting
        starting = nil
        return Task {
            // A cancelled session can still receive a successful start acknowledgement.
            // Stop that exact stream before a new share can begin.
            _ = try? await start?.value
            try? await stream.stopCapture()
        }
    }

    private func resolve(_ result: Result<SCContentFilter, Error>) {
        let pending = selection
        selection = nil
        pending?.resume(with: result)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            guard !closed else { return }
            if stream == nil, selection != nil {
                resolve(.success(filter))
            } else if let stream, stream === self.stream {
                onStop("共享范围已更改，请重新开始听译并选择共享来源。", false)
            }
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            guard !closed, stream == nil, selection != nil else { return }
            resolve(.failure(PlaybackSelectionError.cancelled))
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in
            guard !closed, selection != nil else { return }
            resolve(.failure(PipelineError.message("系统无法开始共享：\(error.localizedDescription)")))
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard !closed, self.stream === stream else { return }
            let details = error as NSError
            let userStopped = details.domain == SCStreamErrorDomain && details.code == SCStreamError.Code.userStopped.rawValue
            onStop(userStopped ? "已结束系统共享，听译已暂停。" : "系统音频共享已停止：\(error.localizedDescription)", !userStopped)
        }
    }
}

@available(iOS 27, *)
final class PlaybackAudioOutput: NSObject, SCStreamOutput {
    static let sampleRate = 16_000
    let audio: BufferedMicrophoneAudio
    let queue = DispatchQueue(label: "AirLive.playback-input", qos: .userInitiated)
    private let converter: PCMConverter
    private let meter = InputLevelMeter()
    private let onLevel: @MainActor (Float) -> Void
    private let onFailure: @MainActor (String) -> Void
    private var failed = false

    init(onLevel: @escaping @MainActor (Float) -> Void, onFailure: @escaping @MainActor (String) -> Void) throws {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: Double(Self.sampleRate), channels: 1) else {
            throw PipelineError.message("无法建立播放音频缓冲区。")
        }
        self.audio = BufferedMicrophoneAudio(format: mono)
        self.converter = PCMConverter(to: mono)
        self.onLevel = onLevel
        self.onFailure = onFailure
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        receive(sample, of: type)
    }

    func receive(_ sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, !failed, sample.isValid, CMSampleBufferDataIsReady(sample),
              CMSampleBufferGetNumSamples(sample) > 0 else { return }
        do {
            let pcm = try PlaybackPCM.copy(sample)
            let normalized: AVAudioPCMBuffer
            if pcm.format == audio.format { normalized = pcm }
            else if let converted = try converter.convert(pcm) { normalized = converted }
            else { return }
            if let error = audio.append(normalized) { throw error }
            if let level = meter.measure(normalized) {
                Task { @MainActor [onLevel] in onLevel(level) }
            }
        } catch {
            failed = true
            Task { @MainActor [onFailure] in onFailure(error.localizedDescription) }
        }
    }
}

#endif

enum PlaybackPCM {
    static func copy(_ sample: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        let frames = CMSampleBufferGetNumSamples(sample)
        guard let description = CMSampleBufferGetFormatDescription(sample),
              let layout = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              layout.pointee.mFormatID == kAudioFormatLinearPCM,
              (1...2).contains(layout.pointee.mChannelsPerFrame),
              layout.pointee.mSampleRate > 0, frames > 0, frames <= Int(Int32.max),
              let format = AVAudioFormat(streamDescription: layout),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            throw PipelineError.message("系统提供了无法识别的播放音频格式。")
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                          into: buffer.mutableAudioBufferList) == noErr else {
            throw PipelineError.message("读取系统播放音频失败，请重新开始听译。")
        }
        return buffer
    }
}

