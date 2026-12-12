import SwiftUI

/// This page only chooses a saved model. Credentials and URLs live in the service editor.
struct ModelUseSelection: View {
    let use: ModelUse
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var live: TranslationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var choice: ModelChoice?
    @State private var manual = ""
    @State private var typingID = false
    @State private var confirm = false
    @State private var status = ""
    @State private var loaded = false

    private var service: SavedModelService? { preferences.catalog.services.first { $0.id == choice?.serviceID } }
    private var locked: Bool {
        (use == .live && (live.isBusy || live.isRunning)) || (use == .dialogue && live.dialogueOwnsAudio)
    }
    var body: some View {
        List {
            Section {
                Picker("提供商", selection: Binding<UUID?>(get: { choice?.serviceID }, set: { id in
                    choice = id.map { ModelChoice(serviceID: $0, model: nil) }
                    typingID = false; manual = ""; status = ""
                })) {
                    Text(use.localLabel).tag(nil as UUID?)
                    ForEach(preferences.catalog.services) { saved in Text(saved.title).tag(Optional(saved.id)) }
                }
                if let service {
                    Menu {
                        Button("跟随默认 · " + service.config.model) {
                            choice = ModelChoice(serviceID: service.id, model: nil); typingID = false
                        }
                        ForEach(service.options, id: \.self) { id in
                            Button(id) { choice = ModelChoice(serviceID: service.id, model: id); typingID = false }
                        }
                        Button("手填其他模型 ID") { manual = choice?.model ?? ""; typingID = true }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("模型").font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                            Text(verbatim: typingID ? "手动填写" : choice?.model ?? "默认 · " + service.config.model)
                                .fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    if typingID {
                        TextField("模型 ID", text: $manual).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
            } footer: {
                if let service { Text(service.config.baseURL) }
                else if preferences.catalog.services.isEmpty { Text("先在模型中心添加提供商，即可选择它的模型。") }
            }.surfaceRow()
            if locked { Text("结束当前会话后可以更换模型。").font(.footnote).surfaceRow() }
            if !status.isEmpty { Text(status).font(.footnote).surfaceRow() }
            Button {
                if service != nil && use != .summary { confirm = true } else { apply() }
            } label: { AudioActionLabel(title: "使用此模型", symbol: .confirm) }
            .buttonStyle(.plain).surfaceRow()
            .disabled(locked || (typingID && manual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
        .scrollDismissesKeyboard(.interactively)
        .audioList().navigationTitle(use.title + "模型").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        .onAppear {
            if !loaded { choice = preferences.catalog.choices[use]; loaded = true }
        }
        .confirmationDialog("为\(use.title)使用自定义服务？", isPresented: $confirm, titleVisibility: .visible) {
            Button("使用此服务") { apply() }
        } message: {
            if let service {
                Text("待译文字会发送到 \(service.config.baseURL)，模型为 \(typingID ? manual : choice?.model ?? service.config.model)。音频和声纹留在本机。")
            }
        }
    }

    private func apply() {
        guard !locked else { return }
        do {
            var selected = choice
            if typingID, let service {
                selected = ModelChoice(serviceID: service.id, model: manual.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            try preferences.select(selected, for: use)
            dismiss()
        } catch { status = error.localizedDescription }
    }
}
