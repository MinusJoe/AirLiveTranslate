import SwiftUI

/// This page only chooses a saved model. Credentials and URLs live in the service editor.
struct ModelUseSelection: View {
    @EnvironmentObject private var saveFeedback: SaveFeedback
    let use: ModelUse
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var live: TranslationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var choice: ModelChoice?
    @State private var follow = false
    @State private var searching: SavedModelService?
    @State private var confirm = false
    @State private var status = ""
    @State private var loaded = false

    private var service: SavedModelService? { preferences.catalog.services.first { $0.id == choice?.serviceID } }
    private var locked: Bool {
        preferences.travelLocalOnly || (use == .live && (live.isBusy || live.isRunning)) || (use == .dialogue && live.dialogueOwnsAudio)
    }
    var body: some View {
        List {
            Section {
                Toggle("跟随默认模型", isOn: $follow)
                if follow {
                    LabeledContent("默认模型", value: preferences.catalog.sharedDefaults.choice.map {
                        preferences.catalog.label(for: $0)
                    } ?? use.localLabel)
                } else {
                    Picker("提供商", selection: Binding<UUID?>(get: { choice?.serviceID }, set: { id in
                        choice = id.map { ModelChoice(serviceID: $0, model: nil) }
                    })) {
                        Text(use.localLabel).tag(nil as UUID?)
                        ForEach(preferences.catalog.services) { saved in Text(saved.title).tag(Optional(saved.id)) }
                    }
                    if let service {
                        Button { searching = service } label: {
                            LabeledContent("模型", value: choice?.model ?? "默认 · " + service.config.model)
                        }
                        if choice?.model != nil {
                            Button("使用提供商默认模型") { choice = ModelChoice(serviceID: service.id, model: nil) }
                        }
                    }
                }
            } footer: {
                if !follow, let service { Text(service.config.baseURL) }
                else if preferences.catalog.services.isEmpty { Text("先在模型中心添加提供商，即可选择它的模型。") }
            }.surfaceRow()
            if locked { Text("结束当前会话后可以更换模型。").font(.footnote).surfaceRow() }
            if !status.isEmpty { Text(status).font(.footnote).surfaceRow() }
            Button {
                if !follow && service != nil && use != .summary { confirm = true } else { apply() }
            } label: { AudioActionLabel(title: "使用此模型", symbol: .confirm) }
            .buttonStyle(.plain).surfaceRow()
            .disabled(locked)
        }
        .scrollDismissesKeyboard(.interactively)
        .audioList().navigationTitle(use.title + "模型").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        .onAppear {
            if !loaded { choice = preferences.catalog.choices[use]; follow = preferences.catalog.followsDefault(use); loaded = true }
        }
        .audioSheet(item: $searching) { provider in
            TranslationModelSearch(provider: provider, selectedID: choice?.model) { id in
                choice = ModelChoice(serviceID: provider.id, model: id)
            }
        }
        .actionPrompt("启用在线翻译？", isPresented: $confirm, message: destination,
                      action: "启用", icon: .cloud) { apply() }
    }

    private var destination: String {
        guard let service else { return "" }
        return "待译文字发往 \(service.config.baseURL) · \(choice?.model ?? service.config.model)。\n音频、声纹留在本机。"
    }

    private func apply() {
        guard !locked else { return }
        do {
            if follow { try preferences.followDefault(use) }
            else { try preferences.select(choice, for: use) }
            saveFeedback.show("模型选择已保存")
            dismiss()
        } catch { status = error.localizedDescription }
    }
}
