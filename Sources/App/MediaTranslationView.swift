import AVFoundation
import AVKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct MediaTranslationView: View {
    @ObservedObject var workspace: TranslationWorkspace
    @ObservedObject private var listener: TranslationViewModel
    @EnvironmentObject private var services: MeetingModelPreferences
    @StateObject private var job = MediaTranslationJob()
    @State private var photo: PhotosPickerItem?
    @State private var choosingFile = false
    @State private var choosingVideo = false
    @State private var subtitle: MediaSubtitleFile?
    @State private var activeID: Int64?
    @State private var follow = true
    @Environment(\.scenePhase) private var scenePhase

    init(workspace: TranslationWorkspace) {
        self.workspace = workspace
        self.listener = workspace.listener
    }

    var body: some View {
        VStack(spacing: 0) {
            if job.player == nil {
                workspace.languageBar.disabled(job.busy).padding(.horizontal, AudioTheme.pageInset)
            }
            if let player = job.player, let asset = job.asset, listener.canConfigure {
                MediaPreview(player: player, asset: asset, activeID: $activeID, job: job, listener: listener)
            }
            ScrollViewReader { proxy in
                List {
                    Section {
                        TranslationToolMenu(workspace: workspace, tool: .media).disabled(job.busy)
                        if job.timeline.translatedCount > 0, let previous = job.translatedWith,
                           services.catalog.profile(for: .media, localOnly: workspace.preferLocal) != previous {
                            Text("当前字幕来自先前的翻译设置。重新翻译后生效，可复用已有转写。")
                                .font(.footnote).foregroundStyle(AudioTheme.secondary)
                        }
                        if let asset = job.asset { fileRow(asset) }
                        if job.asset == nil { pickers }
                    }.surfaceRow()
                    if job.asset == nil || !job.canReuseTranscript(source: workspace.source) || job.missingPair != nil {
                        resources
                    }
                    if job.asset != nil || job.busy || !job.warning.isEmpty || !job.status.isEmpty {
                        actions
                    }
                    if !job.timeline.cues.isEmpty { captions }
                }
                .audioList()
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting && job.player != nil { follow = false }
                }
                .onChange(of: activeID) { _, next in
                    if let next, follow { proxy.scrollTo(next, anchor: .center) }
                }
                .onChange(of: follow) { _, enabled in
                    if enabled, let activeID { proxy.scrollTo(activeID, anchor: .center) }
                }
            }
        }
        .background(AudioTheme.canvas)
        .navigationTitle("音视频翻译").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if job.player != nil && !job.timeline.cues.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { follow.toggle() } label: {
                        Image(systemName: follow ? "location.fill" : "location")
                    }.accessibilityLabel(follow ? "暂停字幕跟随" : "跟随当前字幕")
                }
            }
            if job.asset != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if !job.timeline.cues.isEmpty {
                            Section("导出\(job.mode.rawValue)字幕") {
                                ForEach(MediaSubtitleFormat.allCases) { format in
                                    Button(format.title) { export(format) }
                                        .disabled(job.mode == .translated && job.timeline.translatedCount == 0)
                                }
                            }
                            if workspace.saveHistory {
                                Button {
                                    job.save(workspace: workspace)
                                    if job.saved { workspace.saveFeedback.show("已保存到历史") }
                                } label: {
                                    Label(job.saved ? "已保存到历史" : "保存到历史", systemImage: job.saved ? "checkmark" : "tray.and.arrow.down")
                                }.disabled(!canSave)
                            }
                        }
                        Section("更换文件") { pickers }
                    } label: { Image(airLive: .more) }
                    .disabled(job.busy)
                    .accessibilityLabel("导出字幕、保存或更换文件")
                }
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.movie, .audio]) { result in
            switch result {
            case .success(let url): job.selectFile(url)
            case .failure(let error): job.showError(error)
            }
        }
        .photosPicker(isPresented: $choosingVideo, selection: $photo, matching: .videos)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            job.selectMovie(item)
        }
        .sheet(item: $subtitle) { file in
            MediaSubtitlePicker(file: file) { subtitle = nil }
        }
        .onChange(of: listener.canConfigure) { _, free in
            if !free { job.yieldToListener() }
        }
        .onChange(of: job.player == nil) { _, closed in
            if closed { activeID = nil; follow = true }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { job.player?.pause() }
        }
        .onDisappear { job.stop(); job.releasePlayer() }
    }

    private var canSave: Bool {
        !job.busy && !job.saved && job.translationLanguage == workspace.target &&
            job.originalLanguage == workspace.source && job.timeline.translatedCount > 0
    }

    @ViewBuilder private var pickers: some View {
        Button { choosingFile = true } label: {
            Label("从文件选择录音或视频", systemImage: "folder")
        }.disabled(job.busy)
        Button { choosingVideo = true } label: {
            Label("从相册选择视频", systemImage: "photo.on.rectangle")
        }.disabled(job.busy)
    }

    private func fileRow(_ asset: MediaTranslationAsset) -> some View {
        HStack(spacing: 12) {
            Image(systemName: asset.isVideo ? "film" : "waveform").foregroundStyle(AudioTheme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(asset.file.name).lineLimit(1).truncationMode(.middle)
                Text(MediaSubtitleTimeline.clock(Int64(asset.duration * 1_000)))
                    .monospacedDigit().font(.caption).foregroundStyle(AudioTheme.secondary)
            }
            Spacer()
            if job.player == nil {
                Button { job.preview(listener: listener) } label: {
                    Image(airLive: .start).font(.title2).frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                }.buttonStyle(.borderless).disabled(!listener.canConfigure || job.phase == .importing)
                    .accessibilityLabel("预览原声")
            }
        }
    }

    private var resources: some View {
        Section {
            if !job.canReuseTranscript(source: workspace.source) {
                ModelAssetRow(library: listener.modelLibrary, kind: .worldSpeech, name: ModelResource.worldSpeech.title)
            }
            if let pair = job.missingPair, pair.target == workspace.target {
                ModelAssetRow(library: listener.modelLibrary, kind: .translation(pair.source, pair.target), name: pair.label)
            }
        } footer: {
            if job.asset == nil { Text("在本机分段识别第一条音轨。翻译服务只接收待译文字。") }
        }.surfaceRow()
    }

    private var runLabel: String {
        guard job.canReuseTranscript(source: workspace.source) else {
            return job.timeline.cues.isEmpty ? "开始翻译" : "重新识别并翻译"
        }
        if job.canResumeTranslation(in: workspace) {
            return "补译剩余字幕"
        }
        return "重新翻译字幕"
    }

    private var actions: some View {
        Section {
            if job.busy {
                HStack {
                    if let value = job.progress {
                        Text(job.status).font(.subheadline)
                        Spacer()
                        Text(value.formatted(.percent.precision(.fractionLength(0))))
                            .font(.caption.monospacedDigit())
                    } else {
                        ProgressView().controlSize(.small)
                        Text(job.status).font(.subheadline)
                        Spacer()
                    }
                    Button("取消", role: .cancel) { job.stop() }.buttonStyle(.borderless)
                }
                if let value = job.progress { ProgressView(value: value) }
            } else if job.asset != nil {
                Button { job.run(workspace: workspace) } label: {
                    Label(runLabel, systemImage: "captions.bubble")
                }.disabled(!listener.canConfigure && !job.canReuseTranscript(source: workspace.source))
                if !job.status.isEmpty { Text(job.status).font(.footnote).foregroundStyle(AudioTheme.secondary) }
            } else if !job.status.isEmpty {
                Text(job.status).font(.footnote).foregroundStyle(AudioTheme.secondary)
            }
            if !job.warning.isEmpty {
                Text(job.warning).font(.footnote).foregroundStyle(AudioTheme.secondary)
            }
            if !listener.canConfigure {
                Text("原声播放和文件识别将在听译或对话结束后可用。").font(.footnote)
            }
        }.surfaceRow()
    }

    private var captions: some View {
        Section {
            Picker("字幕显示", selection: $job.mode) {
                ForEach(MediaSubtitleMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }.pickerStyle(.segmented)
            ForEach(job.timeline.cues) { cue in
                Button {
                    follow = true
                    job.preview(listener: listener, at: cue.startMS)
                } label: {
                    MediaCueRow(cue: cue, mode: job.mode, active: activeID == cue.id)
                }
                .buttonStyle(.plain)
                .disabled(!listener.canConfigure || job.phase == .importing)
                .accessibilityHint("从本段开始播放原声")
                .id(cue.id)
                ConversionReferenceRow(text: cue.original)
            }
        } header: {
            HStack {
                AudioSectionTitle("字幕 · \(job.timeline.cues.count)")
                Spacer()
                if let target = job.translationLanguage { Text(target.name).font(.caption) }
            }
        } footer: {
            if !job.busy, job.timeline.translatedCount < job.timeline.cues.count {
                Text("仅导出译文时会跳过未译片段。双语导出保留这些片段的原文。")
            }
        }.surfaceRow()
    }

    private func export(_ format: MediaSubtitleFormat) {
        guard let text = job.timeline.export(format, mode: job.mode) else { return }
        do { subtitle = try MediaSubtitleFile(text: text, format: format) }
        catch { job.showError(error) }
    }
}

private struct MediaCueRow: View {
    let cue: MediaCue
    let mode: MediaSubtitleMode
    let active: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: active ? "waveform" : "play.fill")
                Text(MediaSubtitleTimeline.clock(cue.startMS)).monospacedDigit()
                if let language = cue.source { Text(language.name) }
            }.font(.caption).foregroundStyle(active ? AudioTheme.accent : AudioTheme.secondary)
            let lines = cue.lines(mode)
            if lines.isEmpty { Text("待翻译").font(.footnote).foregroundStyle(AudioTheme.secondary) }
            ForEach(lines.indices, id: \.self) { index in
                Text(lines[index]).captionLine().foregroundStyle(index == 0 ? AudioTheme.text : AudioTheme.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4).contentShape(Rectangle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct MediaPreview: View {
    let player: AVPlayer
    let asset: MediaTranslationAsset
    @Binding var activeID: Int64?
    @ObservedObject var job: MediaTranslationJob
    @ObservedObject var listener: TranslationViewModel
    @State private var seeking: Double?
    @State private var selectedIndex: Int?
    @Environment(\.verticalSizeClass) private var size

    var body: some View {
        VStack(spacing: 4) {
            if asset.isVideo {
                VideoPlayer(player: player)
                    .frame(height: size == .compact ? 100 : 182)
                    .overlay(alignment: .bottom) {
                        if let selectedIndex, job.timeline.cues.indices.contains(selectedIndex) {
                            let lines = job.timeline.cues[selectedIndex].lines(job.mode)
                            if !lines.isEmpty {
                                Text(lines.joined(separator: "\n"))
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(size == .compact ? 2 : 4).minimumScaleFactor(0.75)
                                    .multilineTextAlignment(.center).foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
                                    .padding(8).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                    }
                    .clipShape(AudioTheme.cardShape)
            }
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let raw = player.currentTime().seconds
                let time = seeking ?? (raw.isFinite ? min(max(0, raw), asset.duration) : 0)
                let playing = player.timeControlStatus != .paused
                let index = job.timeline.activeIndex(at: time)
                let current = index.map { job.timeline.cues[$0].id }
                HStack {
                    Button {
                        if playing { player.pause() } else { job.preview(listener: listener) }
                    } label: {
                        Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                    }.accessibilityLabel(playing ? "暂停原声" : "播放原声")
                    Slider(value: Binding(get: { time }, set: { seeking = $0 }), in: 0...asset.duration, onEditingChanged: { editing in
                        if !editing, let target = seeking {
                            player.seek(to: CMTime(seconds: target, preferredTimescale: 1_000))
                            seeking = nil
                        }
                    }).accessibilityLabel("原声进度")
                    Text(MediaSubtitleTimeline.clock(Int64(time * 1_000))).monospacedDigit().font(.caption)
                    Button { job.releasePlayer() } label: {
                        Image(airLive: .close).frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                    }.accessibilityLabel("收起播放")
                }
                .onChange(of: current, initial: true) { _, id in
                    selectedIndex = index
                    activeID = id
                }
            }
        }.padding(.horizontal, AudioTheme.pageInset).background(AudioTheme.canvas)
    }
}

/// Export an actual .srt or .vtt path, independent of whether a third-party
/// subtitle editor has registered the corresponding type on this phone.
private final class MediaSubtitleFile: Identifiable {
    let id = UUID()
    let url: URL
    init(text: String, format: MediaSubtitleFormat) throws {
        let filename = "VoxTranslate-\(UUID().uuidString.prefix(8)).\(format.rawValue)"
        url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

private struct MediaSubtitlePicker: UIViewControllerRepresentable {
    let file: MediaSubtitleFile
    let dismiss: () -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let dismiss: () -> Void
        init(_ dismiss: @escaping () -> Void) { self.dismiss = dismiss }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { dismiss() }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { dismiss() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(dismiss) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}
