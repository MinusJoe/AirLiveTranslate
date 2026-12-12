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
    @State private var inputs: [AppLanguage] = []
    @State private var targets: [AppLanguage] = []

    var body: some View {
        List {
            NavigationLink {
                LanguageChooser(title: "原文语言", languages: inputs.filter { $0 != model.target || targets.contains(model.source) }, selected: model.automaticSource ? nil : model.source,
                                allowsAutomatic: true) { language in
                    if let language {
                        model.selectLanguagePair(LiveLanguagePair(source: language, target: language == model.target ? model.source : model.target))
                    } else { model.selectDirection(.automatic(model.target)) }
                }
            } label: { LabeledContent("原文", value: model.automaticSource ? "自动识别" : model.source.localizedName) }
            NavigationLink {
                LanguageChooser(title: "译文语言", languages: targets.filter { model.automaticSource || $0 != model.source || inputs.contains(model.target) },
                                selected: model.target) { language in
                    guard let language else { return }
                    let source = model.source == language ? model.target : model.source
                    model.selectDirection(model.automaticSource ? .automatic(language) : .fixed(LiveLanguagePair(source: source, target: language)))
                }
            } label: { LabeledContent("译成", value: model.target.localizedName) }
        }
        .disabled(!model.canConfigure)
        .audioList().navigationTitle("翻译方向").navigationBarTitleDisplayMode(.inline)
        .task {
            let variants = await SpeechRecognizer.deviceVariants()
            let fixed = Set(variants.map(\.language))
            inputs = AppLanguage.allCases.filter { fixed.contains($0) }
            if model.modelPreferences.remote(for: .live) != nil { targets = AppLanguage.allCases }
            else { targets = await ModelLibrary.translationLanguages() }
        }
    }
}
