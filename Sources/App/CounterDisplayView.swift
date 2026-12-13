import SwiftUI

struct CounterDisplayView: View {
    @ObservedObject var coordinator: DialogueCoordinator
    let returnToList: () -> Void
    let toggleCapture: () -> Void
    @State private var pinnedID: UUID?
    @State private var supplement: Supplement?
    @State private var approvedSupplement: SupplementKey?
    @State private var confirmSupplement = false
    @State private var requestedSupplement: SupplementKey?

    private struct SupplementKey: Equatable {
        let text: CounterText?
        let profile: TranslationProfile
    }
    private struct SupplementRequest: Equatable {
        let key: SupplementKey
        let allowed: Bool
    }

    private struct Supplement {
        let key: SupplementKey
        var chinese: String?
        var foreign: String?
        var finished = false
    }

    var body: some View {
        let rows = coordinator.entries.filter { $0.supersededBy == nil }
        let index = pinnedID.flatMap { id in rows.firstIndex { $0.id == id } } ?? rows.indices.last
        let row = index.map { rows[$0] }
        let key = row.map { CounterText($0, fallbackPartner: coordinator.language) }
        let selection = SupplementKey(text: key, profile: coordinator.textProfile)
        let extra = supplement?.key == selection ? supplement : nil
        let allowed = selection.profile.connection == nil || coordinator.phase == .capturing || approvedSupplement == selection
        let partner = key?.partner ?? coordinator.language
        let controls = VStack(spacing: 4) {
            AdaptiveRow {
                Button(action: returnToList) { Text("退出展示").frame(minHeight: 44) }
                if let row { DialogueSpeakerLabel(entry: row, coordinator: coordinator) }
                Button(action: toggleCapture) {
                    Text(coordinator.phase == .idle ? "开始对话" : (coordinator.phase == .capturing ? "结束对话" : "取消"))
                        .frame(minHeight: 44)
                }
            }.font(.subheadline.weight(.medium))
            HStack {
                Button { if let index, index > 0 { pinnedID = rows[index - 1].id } } label: {
                    Image(airLive: .previous).frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                }.disabled((index ?? 0) == 0).accessibilityLabel("上一句")
                Spacer()
                Button {
                    pinnedID = pinnedID == nil ? row?.id : nil
                } label: {
                    Label(pinnedID == nil ? "锁定这句" : "跟随最新", systemImage: pinnedID == nil ? AirLiveSymbol.pin.rawValue : AirLiveSymbol.follow.rawValue)
                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.disabled(row == nil)
                Spacer()
                if let row, let route = row.playback(in: coordinator.playbackDevice) {
                    Button { coordinator.play(row) } label: {
                        Image(airLive: route.symbol).frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                    }
                    .disabled(!coordinator.canAct || coordinator.pendingSpeakers[row.id] != nil)
                    .accessibilityLabel(playLabel(route))
                }
                Button {
                    if let index, index + 1 < rows.count { pinnedID = rows[index + 1].id }
                } label: {
                    Image(airLive: .next).frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                }.disabled((index ?? 0) + 1 >= rows.count).accessibilityLabel("下一句")
            }.font(.footnote)
            if coordinator.phase == .capturing, coordinator.device == .headphones, let guest = coordinator.focusedGuest {
                Label("仅自动播报" + VoiceParty.guest(guest).label, systemImage: AirLiveSymbol.headphoneOutput.rawValue)
                    .font(.caption).foregroundStyle(AudioTheme.accent)
            }
            if !coordinator.message.isEmpty {
                Text(coordinator.message).font(.caption).foregroundStyle(AudioTheme.secondary)
            }
            if coordinator.phase == .preparing {
                ModelPreparationStatus(library: coordinator.listener.modelLibrary, resources: coordinator.preparationResources)
            }
            if !allowed, let key, key.needsSupplement,
               extra?.finished != true, selection.profile.connection != nil {
                Button("用提供商补译此句") {
                    requestedSupplement = selection
                    confirmSupplement = true
                }.font(.caption)
            }
        }.padding(.horizontal, 12).padding(.vertical, 6)
        GeometryReader { bounds in
            VStack(spacing: 0) {
                panel(language: partner, value: key?.foreign ?? extra?.foreign, key: key,
                      draft: coordinator.preview?.counterText(for: row, language: partner),
                      finished: !allowed || extra?.finished == true)
                    .rotationEffect(.degrees(180))
                ViewThatFits(in: .vertical) {
                    controls.fixedSize(horizontal: false, vertical: true)
                    ScrollView { controls }
                }
                .frame(maxHeight: bounds.size.height * 0.44)
                .glassSurface(in: AudioTheme.cardShape, role: .panel)
                .padding(.horizontal, AudioTheme.pageInset)
                .layoutPriority(1)
                panel(language: .chinese, value: key?.chinese ?? extra?.chinese, key: key,
                      draft: coordinator.preview?.counterText(for: row, language: .chinese),
                      finished: !allowed || extra?.finished == true)
            }
        }
        .confirmationDialog("用提供商补译这句？", isPresented: $confirmSupplement,
                            titleVisibility: .visible, presenting: requestedSupplement) { request in
            Button("发送并补译") {
                guard selection == request, coordinator.textProfile == request.profile else { return }
                approvedSupplement = request
            }
            Button("取消", role: .cancel) {}
        } message: { request in
            if let service = request.profile.connection, let text = request.text {
                Text("将「\(text.original)」、匹配术语和翻译风格指令发给 \(service.baseURL)，使用 \(service.model)。")
            }
        }
        .onChange(of: rows.last?.id) { _, _ in
            if let pinnedID, !rows.contains(where: { $0.id == pinnedID }) { self.pinnedID = nil }
        }
        .task(id: SupplementRequest(key: selection, allowed: allowed)) {
            guard allowed, let key, key.needsSupplement, let source = key.source else { return }
            var result = Supplement(key: selection)
            for dest in [AppLanguage.chinese, key.partner] {
                let existing = dest == .chinese ? key.chinese : key.foreign
                if existing != nil { continue }
                // A same-language reply can lack the other reader's language.
                // This supplemental translation is for display only.
                guard !Task.isCancelled, coordinator.textProfile == selection.profile else { return }
                let text = try? await DialogueTextTranslation.translate(key.original, from: source, to: dest, profile: selection.profile)
                guard !Task.isCancelled else { return }
                if dest == .chinese { result.chinese = text } else { result.foreign = text }
            }
            result.finished = true
            supplement = result
        }
    }

    private func panel(language: AppLanguage, value: String?, key: CounterText?, draft: String?, finished: Bool) -> some View {
        let originalOnly = key != nil && value == nil && key?.translationPending != true
            && (key?.needsSupplement == false || finished)
        return ScrollView {
            VStack(spacing: 12) {
                Text(originalOnly ? originalLabel(language) : language.name)
                    .font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                if let draft, value == nil {
                    Label("暂译", systemImage: "ellipsis").font(AudioTheme.meta).foregroundStyle(AudioTheme.accent)
                    Text(draft).captionLine(scale: 1.6).textSelection(.enabled)
                } else if let text = value ?? (originalOnly ? key?.original : nil) {
                    Text(text).captionLine(scale: 1.6).textSelection(.enabled)
                } else if key != nil {
                    ProgressView()
                } else {
                    Text(waitingLabel(language))
                        .font(.title2).foregroundStyle(AudioTheme.secondary)
                }
            }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(18)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id(language.rawValue + (key?.id.uuidString ?? ""))
    }

    private func waitingLabel(_ lang: AppLanguage) -> String {
        switch lang {
        case .chinese: return "等待发言"
        case .english: return "Waiting for speech"
        case .japanese: return "発言を待っています"
        case .korean: return "발언 대기 중"
        default: return "…"
        }
    }

    private func originalLabel(_ lang: AppLanguage) -> String {
        switch lang {
        case .chinese: return "原文 · 暂无译文"
        case .english: return "Original · Translation unavailable"
        case .japanese: return "原文 · 翻訳なし"
        case .korean: return "원문 · 번역 없음"
        default: return lang.nativeName
        }
    }

    private func playLabel(_ route: DialoguePlayback) -> String {
        switch route {
        case .earpiece(let language): return "用耳机播放\(language.name)"
        case .phoneSpeaker(let language): return "用手机播放\(language.name)"
        }
    }
}
