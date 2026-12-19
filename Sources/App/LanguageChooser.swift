import SwiftUI
import Speech
import Translation

extension View {
    func languageSearchField(_ search: Binding<String>, prompt: Text = Text("搜索语种")) -> some View {
        searchable(text: search, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }
}

struct NoLanguageMatches: View {
    var body: some View {
        Label("没有找到匹配的语种或地区", systemImage: "magnifyingglass")
            .foregroundStyle(AudioTheme.secondary).surfaceRow()
    }
}

struct LanguageChooser: View {
    let title: String
    let languages: [AppLanguage]
    let selected: AppLanguage?
    var allowsAutomatic = false
    let choose: (AppLanguage?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    init(title: String, languages: [AppLanguage], selected: AppLanguage?, allowsAutomatic: Bool = false,
         choose: @escaping (AppLanguage?) -> Void) {
        self.title = title
        self.languages = languages
        self.selected = selected
        self.allowsAutomatic = allowsAutomatic
        self.choose = choose
    }

    var body: some View {
        let query = LanguageSearch(search)
        let matches = query.languages(in: languages)
        let showAutomatic = allowsAutomatic && query.matchesAutomatic
        List {
            if showAutomatic { option(nil) }
            ForEach(matches) { option($0) }
            if !query.isEmpty && matches.isEmpty && !showAutomatic { NoLanguageMatches() }
        }
        .audioList().navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .languageSearchField($search)
    }

    private func option(_ language: AppLanguage?) -> some View {
        Button {
            choose(language)
            dismiss()
        } label: {
            HStack {
                Text(language?.localizedName ?? "自动识别")
                Spacer()
                if language == selected { Image(airLive: .confirm).foregroundStyle(AudioTheme.accent) }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).surfaceRow()
            .accessibilityAddTraits(language == selected ? .isSelected : [])
    }
}

struct SpeechRegionChooser: View {
    @ObservedObject var model: TranslationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let query = LanguageSearch(search)
        let matches = query.regions(in: model.availableVariants)
        List {
            ForEach(matches) { variant in
                Button {
                    model.sourceVariant = variant
                    dismiss()
                } label: {
                    HStack {
                        Text(variant.name)
                        Spacer()
                        if model.sourceVariant == variant { Image(airLive: .confirm).foregroundStyle(AudioTheme.accent) }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).surfaceRow()
                    .disabled(!model.canConfigure)
                    .accessibilityAddTraits(model.sourceVariant == variant ? .isSelected : [])
            }
            if !query.isEmpty && matches.isEmpty { NoLanguageMatches() }
        }
        .audioList().navigationTitle("识别地区").navigationBarTitleDisplayMode(.inline)
        .languageSearchField($search, prompt: Text("搜索语种或地区"))
    }
}

struct LiveDirectionSettings: View {
    @ObservedObject var model: TranslationViewModel
    @EnvironmentObject private var workspace: TranslationWorkspace
    @Environment(\.dismiss) private var dismiss
    @State private var inputs: [AppLanguage] = []
    @State private var targets: [AppLanguage] = []
    @State private var search = ""
    @State private var loading = true

    private var choices: [AppLanguage] {
        let allowed = Set(targets.filter {
            model.automaticSource || $0 != model.source || inputs.contains(model.target)
        })
        var seen = Set<AppLanguage>()
        return ([model.target, .chinese, .english] + AppLanguage.common + targets)
            .filter { allowed.contains($0) && seen.insert($0).inserted }
    }

    var body: some View {
        let query = LanguageSearch(search)
        let matches = query.languages(in: choices)
        List {
            if query.isEmpty {
                Section {
                    NavigationLink {
                        LanguageChooser(title: "原文语言", languages: inputs.filter {
                            $0 != model.target || targets.contains(model.source)
                        }, selected: model.automaticSource ? nil : model.source, allowsAutomatic: true) { selected in
                            if let selected {
                                let target = selected == model.target ? model.source : model.target
                                model.selectLanguagePair(.init(source: selected, target: target))
                            } else { model.selectDirection(.automatic(model.target, home: model.homeLanguage)) }
                        }
                    } label: {
                        LabeledContent("原文", value: model.automaticSource ? "自动识别" : model.source.localizedName)
                    }
                    if model.automaticSource {
                        NavigationLink {
                            LanguageChooser(title: "我的语言", languages: targets, selected: model.homeLanguage) {
                                if let language = $0 { model.selectHomeLanguage(language) }
                            }
                        } label: {
                            LabeledContent("我的语言", value: model.homeLanguage.localizedName)
                        }
                    }
                    Picker("场景", selection: $workspace.preferences.scene) {
                        ForEach(TranslationScene.allCases, id: \.self) { option in
                            Label(option.title, systemImage: option.symbol).tag(option)
                        }
                    }
                } footer: {
                    Text(model.direction.descriptionText)
                }.surfaceRow()
            }
            Section {
                if loading && matches.isEmpty {
                    ProgressView("正在读取语种")
                } else if matches.isEmpty {
                    NoLanguageMatches()
                }
                ForEach(matches) { language in
                    Button {
                        guard model.canConfigure, choices.contains(language) else { return }
                        if model.automaticSource { model.selectDirection(.automatic(language, home: model.homeLanguage)) }
                        else {
                            let source = model.source == language ? model.target : model.source
                            model.selectLanguagePair(.init(source: source, target: language))
                        }
                        dismiss()
                    } label: {
                        HStack {
                            Text(language.localizedName)
                            Spacer()
                            if language == model.target {
                                Image(airLive: .confirm).foregroundStyle(AudioTheme.accent)
                            }
                        }
                        .frame(minHeight: AudioTheme.touchTarget).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(language == model.target ? .isSelected : [])
                }
            } header: { AudioSectionTitle("译成") }.surfaceRow()
        }
        .disabled(!model.canConfigure)
        .audioList().navigationTitle("翻译方向").navigationBarTitleDisplayMode(.inline)
        .languageSearchField($search, prompt: Text("搜索目标语言"))
        .task(id: model.liveConnection != nil) {
            loading = true
            let online = model.liveConnection != nil
            async let variants = SpeechRecognizer.deviceVariants()
            let offered: [AppLanguage]
            if online { offered = AppLanguage.allCases }
            else { offered = await ModelLibrary.translationLanguages() }
            let regions = await variants
            guard !Task.isCancelled, online == (model.liveConnection != nil) else { return }
            let fixed = Set(regions.map(\.language))
            targets = offered
            inputs = AppLanguage.allCases.filter { fixed.contains($0) }
            loading = false
        }
    }
}
