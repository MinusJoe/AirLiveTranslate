import AVFoundation
import AudioToolbox
import CoreMedia
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// File-provider URLs stay scoped only while the reader or preview owns them.
/// A Photos transfer is ephemeral, so retain our own private copy until then.
final class MediaTranslationFile: Sendable {
    let url: URL
    private let scope: Bool
    private let temporary: Bool

    init(file: URL) throws {
        guard file.isFileURL else { throw PipelineError.message("请选择本机或文件提供方的音视频文件。") }
        url = file
        temporary = false
        scope = file.startAccessingSecurityScopedResource()
    }

    init(copyingMovie file: URL) throws {
        let ext = file.pathExtension.isEmpty ? "mov" : file.pathExtension
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("AirLive-\(UUID().uuidString)").appendingPathExtension(ext)
        do {
            try Task.checkCancellation()
            try FileManager.default.copyItem(at: file, to: destination)
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        url = destination
        temporary = true
        scope = false
    }

    var name: String { temporary ? "相册视频" : url.deletingPathExtension().lastPathComponent }
    deinit {
        if scope { url.stopAccessingSecurityScopedResource() }
        if temporary { try? FileManager.default.removeItem(at: url) }
    }
}

struct MediaTranslationMovie: Transferable {
    let file: MediaTranslationFile
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            Self(file: try MediaTranslationFile(copyingMovie: received.file))
        }
    }
}

struct MediaTranslationAsset: Sendable {
    let file: MediaTranslationFile
    let duration: Double
    let isVideo: Bool

    static func inspect(_ file: MediaTranslationFile) async throws -> Self {
        let asset = AVURLAsset(url: file.url)
        let protected = try await asset.load(.hasProtectedContent)
        guard !protected else { throw PipelineError.message("此文件受保护，无法读取音轨。") }
        let duration = try await asset.load(.duration)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        try Task.checkCancellation()
        guard !audioTracks.isEmpty else { throw PipelineError.message("文件中没有可识别的音轨。") }
        guard duration.seconds.isFinite, duration.seconds > 0, duration.seconds < Double(Int64.max) / 1_000 else {
            throw PipelineError.message("无法取得音视频时长，请选择可播放的完整文件。")
        }
        return Self(file: file, duration: duration.seconds, isVideo: !videoTracks.isEmpty)
    }
}

/// Keep AVAssetReader and all sample buffers off the main actor. Read only
/// the first audio track. No video frames or entire-file PCM are materialized.
actor MediaTranslationReader {
    struct Batch: Sendable {
        let clips: [TimedSpeechClip]
        let through: Double
        let complete: Bool
    }

    private let file: MediaTranslationFile
    private var reader: AVAssetReader?
    private var provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>?
    private var windower = MediaTranslationWindower()

    init(file: MediaTranslationFile) { self.file = file }

    func prepare() async throws {
        let asset = AVURLAsset(url: file.url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        try Task.checkCancellation()
        guard let first = tracks.first else { throw PipelineError.message("音轨不可用。") }
        try start(asset, track: first)
    }

    private func start(_ asset: AVAsset, track: AVAssetTrack) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw PipelineError.message("此音轨不能转为本机识别格式。") }
        let provider = reader.outputProvider(for: output)
        try reader.start()
        self.reader = reader
        self.provider = provider
    }

    func next() async throws -> Batch {
        guard let provider else { throw CancellationError() }
        let reportAt = windower.processedSeconds + 2
        while true {
            try Task.checkCancellation()
            guard let buffer = try await provider.next() else {
                try Task.checkCancellation()
                let last = windower.finish().map { [$0] } ?? []
                return Batch(clips: last, through: windower.processedSeconds, complete: true)
            }
            let (samples, time) = try buffer.withUnsafeSampleBuffer { sample in
                (try Self.floats(sample), CMSampleBufferGetPresentationTimeStamp(sample).seconds)
            }
            let clips = windower.append(samples, at: time)
            if !clips.isEmpty || windower.processedSeconds >= reportAt {
                return Batch(clips: clips, through: windower.processedSeconds, complete: false)
            }
        }
    }

    func cancel() {
        if let reader, reader.status == .reading { reader.cancelReading() }
        provider = nil
        reader = nil
    }

    private static func floats(_ sample: CMSampleBuffer) throws -> [Float] {
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0 else { return [] }
        guard let description = CMSampleBufferGetFormatDescription(sample),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate == 16_000,
              format.mChannelsPerFrame == 1, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              let block = CMSampleBufferGetDataBuffer(sample),
              count <= CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.stride else {
            throw PipelineError.message("音轨采样格式异常，无法安全读取。")
        }
        var result = [Float](repeating: 0, count: count)
        let status = result.withUnsafeMutableBytes { buffer in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: buffer.count, destination: buffer.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { throw PipelineError.message("音轨数据不完整。") }
        return result
    }
}
