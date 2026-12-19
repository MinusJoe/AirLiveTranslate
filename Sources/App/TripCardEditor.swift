import SwiftUI
import Translation

struct TripCardEditor: View {
    let kind: TripCardKind
    @AppStorage("travel.destination") private var destination = "JP"
    @AppStorage("travel.language") private var preferred = ""
    @EnvironmentObject private var workspace: TranslationWorkspace
    @EnvironmentObject private var feedback: SaveFeedback
    @Environment(\.scenePhase) private var phase
    @State private var draft: TripCardDraft
    @State private var saved: TripCardDraft?
    @State private var itinerary: TravelCard?
    @State private var readable = false
    @State private var loadedLocation: URL?
    @State private var notice = ""
    @State private var suggestion = ""
    @State private var working = false
    @State private var translation: Task<Void, Never>?
    @State private var confirmDelete = false
    @State private var confirmReplace = false
    @State private var showing = false

    init(kind: TripCardKind) {
        self.kind = kind
        _draft = State(initialValue: TripCardDraft(kind: kind, language: .english))
    }

    private var place: TravelDestination {
        TravelDestination.places.first { $0.id == destination } ?? TravelDestination.places[0]
    }
    private var location: URL {
        let file = kind == .taxi ? "taxi-" + place.id : "emergency"
        return PrivateTravelFiles.directory.appendingPathComponent(file + ".json")
    }
    private var language: AppLanguage { AppLanguage(rawValue: draft.language) ?? .english }
    private var defaultLanguage: AppLanguage { AppLanguage(rawValue: preferred) ?? place.language }
    private var detail: Binding<String> {
        Binding(get: { draft.detail }, set: { value in
            cancelTranslation()
            draft.changeDetail(value)
            notice = ""
        })
    }

    var body: some View {
        List {
            Section {
                Button {
                    cancelTranslation()
                    showing = true
                } label: {
                    Label(kind == .taxi ? "展示给司机" : "展示求助卡", systemImage: "rectangle.on.rectangle")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                }.disabled(!draft.ready)
                Picker("展示语言", selection: Binding(get: { draft.language }, set: { code in
                    cancelTranslation()
                    draft.choose(code)
                    notice = ""
                })) {
                    ForEach(TripCardWords.languages) { item in Text(item.localizedName).tag(item.rawValue) }
                }
            }.surfaceRow()
            if kind == .taxi { addressFields } else { helpFields }
            if !draft.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                translationFields
            }
            Section {
                Button("保存到本机", systemImage: AirLiveSymbol.save.rawValue) { save() }
                    .disabled(!draft.ready || !readable || saved == draft || working)
                if saved != nil && readable {
                    Button("删除卡片", systemImage: AirLiveSymbol.trash.rawValue, role: .destructive) { confirmDelete = true }
                }
                if !readable { Button("重新读取") { load() } }
                if !draft.valid { Text("请缩短内容后再试。").font(.footnote) }
                if !notice.isEmpty { Text(notice).font(.footnote) }
            } footer: {
                Text(kind == .taxi ? "只展示目的地名称和地址。" : "仅保存在本机。请核对过敏信息和联系方式。")
            }.surfaceRow()
        }
        .audioList().navigationTitle(kind.title).navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .privacySensitive()
        .overlay { if phase != .active { AudioTheme.canvas.ignoresSafeArea() } }
        .task(id: location) { if loadedLocation != location { load() } }
        .onDisappear { cancelTranslation() }
        .onChange(of: phase) { _, state in if state == .background { cancelTranslation(); showing = false } }
        .navigationDestination(isPresented: $showing) {
            if let view = draft.display {
                TripDisplayView(content: view, language: language, urgent: kind == .help)
            }
        }
        .actionPrompt("删除卡片？", isPresented: $confirmDelete,
                      message: kind == .taxi ? "原行程卡会保留。" : "本机保存的求助信息将清空。",
                      action: "删除", icon: .trash, destructive: true) {
            do {
                cancelTranslation()
                guard try PrivateTravelFiles.read(TripCardDraft.self, at: location) == saved else {
                    readable = false
                    notice = "卡片已更改，请重新读取。"
                    return
                }
                try FileManager.default.removeItem(at: location)
                saved = nil
                draft = TripCardDraft(kind: kind, language: defaultLanguage)
                notice = ""
                feedback.show("卡片已删除")
            } catch { notice = "删除失败，请稍后重试。" }
        }
        .actionPrompt("换成行程卡地址？", isPresented: $confirmReplace, action: "替换", icon: .replace) {
            cancelTranslation()
            draft = TripCardDraft(kind: .taxi, language: language, itinerary: itinerary)
            notice = ""
        }
    }

    private var addressFields: some View {
        Section {
            TextField("酒店或目的地", text: $draft.name, axis: .vertical)
            TextField("详细地址", text: detail, axis: .vertical)
            if let itinerary, itinerary.lodging != draft.name || itinerary.address != draft.detail {
                Button("使用行程卡地址", systemImage: "suitcase") { confirmReplace = true }
            }
        } header: { Text(place.title) }.surfaceRow()
    }

    @ViewBuilder private var helpFields: some View {
        Section {
            TextField("联系人姓名", text: $draft.name).textContentType(.name)
            TextField("电话（含区号）", text: $draft.phone)
                .keyboardType(.phonePad).textContentType(.telephoneNumber)
        } header: { Text("紧急联系人") }.surfaceRow()
        Section {
            TextField("过敏信息（选填）", text: detail, axis: .vertical)
        }.surfaceRow()
    }

    private var translationFields: some View {
        Section {
            TextField(language.localizedName + (kind == .taxi ? "地址（选填）" : "过敏信息（选填）"),
                      text: $draft.localDetail, axis: .vertical)
            if working {
                ProgressView("本机翻译中")
            } else if !suggestion.isEmpty {
                Text(verbatim: suggestion).textSelection(.enabled)
                Button("核对后采用", systemImage: AirLiveSymbol.confirm.rawValue) {
                    draft.localDetail = suggestion
                    suggestion = ""
                }
            } else {
                Button("本机翻译", systemImage: AirLiveSymbol.translate.rawValue) { translate() }
                    .disabled(!draft.valid)
            }
        } footer: { Text("译文和原文一起展示。") }.surfaceRow()
    }

    private func load() {
        loadedLocation = location
        cancelTranslation()
        saved = nil
        itinerary = nil
        notice = ""
        readable = false
        if kind == .taxi {
            let card = try? PrivateTravelFiles.read(TravelCard.self, at: PrivateTravelFiles.itinerary(place.id))
            if let card, card.valid, !card.lodging.isEmpty || !card.address.isEmpty { itinerary = card }
        }
        draft = TripCardDraft(kind: kind, language: defaultLanguage, itinerary: itinerary)
        do {
            if let item = try PrivateTravelFiles.read(TripCardDraft.self, at: location) {
                guard item.kind == kind, item.ready else { throw CocoaError(.fileReadCorruptFile) }
                saved = item
                draft = item
            }
            readable = true
        } catch { notice = "无法读取本机卡片，请解锁后重试。" }
    }

    private func save() {
        guard draft.ready, readable else { return }
        do {
            guard try PrivateTravelFiles.read(TripCardDraft.self, at: location) == saved else {
                readable = false
                notice = "卡片已更改，请重新读取。"
                return
            }
            try PrivateTravelFiles.write(draft, at: location)
            saved = draft
            notice = ""
            feedback.show("卡片已保存")
        } catch { notice = "保存失败，已保留原文件。" }
    }

    private func cancelTranslation() {
        translation?.cancel()
        translation = nil
        working = false
        suggestion = ""
    }

    private func translate() {
        cancelTranslation()
        notice = ""
        let text = draft.detail
        let source = workspace.detectLanguage(text) ?? workspace.listener.homeLanguage
        let target = language
        guard source != target else { notice = "原文已是" + target.localizedName + "。"; return }
        working = true
        translation = Task {
            defer { if !Task.isCancelled { working = false } }
            do {
                let from = Locale.Language(identifier: source.rawValue)
                let to = Locale.Language(identifier: target.rawValue)
                let status = await LanguageAvailability().status(from: from, to: to)
                try Task.checkCancellation()
                guard status == .installed else {
                    throw MissingTranslationPack(pair: .init(source: source, target: target), supported: status == .supported)
                }
                let session = TranslationSession(installedSource: from, target: to)
                let translated = try await session.translate(text).targetText
                try Task.checkCancellation()
                guard text == draft.detail, language == target else { return }
                guard !translated.isEmpty, translated.count <= 450 else {
                    notice = "请手动填写当地语言。"
                    return
                }
                suggestion = translated
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }
}

private struct TripDisplayView: View {
    let content: TripCardDisplay
    let language: AppLanguage
    let urgent: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: urgent ? "cross.case" : "car")
                    .font(.title2).accessibilityHidden(true)
                Text(verbatim: content.heading).font(.title2.weight(.semibold))
                if !content.title.isEmpty { Text(verbatim: content.title).font(.title.weight(.semibold)) }
                if !content.value.isEmpty { Text(verbatim: content.value).font(.title2.weight(.medium)) }
                if !content.original.isEmpty {
                    Text(verbatim: content.original).font(.title3).foregroundStyle(AudioTheme.secondary)
                }
                if !content.contactLabel.isEmpty {
                    Divider()
                    Text(verbatim: content.contactLabel).font(.headline).foregroundStyle(AudioTheme.secondary)
                    if !content.contact.isEmpty { Text(verbatim: content.contact).font(.title2) }
                    if !content.phone.isEmpty {
                        Text(verbatim: content.phone).font(.title.weight(.semibold)).monospacedDigit()
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(24)
            .environment(\.layoutDirection, language.rawValue == "ar" ? .rightToLeft : .leftToRight)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .audioPage().navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .tabBar)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { AudioCloseButton { dismiss() } } }
        .privacySensitive()
        .overlay { if phase != .active { AudioTheme.canvas.ignoresSafeArea() } }
    }
}
