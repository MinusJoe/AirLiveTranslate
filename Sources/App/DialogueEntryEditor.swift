import SwiftUI

struct DialogueEntryEditor: View {
    let editor: DialogueEditor
    let busy: Bool
    let message: String
    let submit: (String) -> Void
    let cancel: () -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(editor: DialogueEditor, busy: Bool, message: String,
         submit: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.editor = editor
        self.busy = busy
        self.message = message
        self.submit = submit
        self.cancel = cancel
        _text = State(initialValue: editor.initialText)
    }

    private var partner: Bool {
        if case .partnerInput = editor.purpose { return true }
        return false
    }
    private var hasReaderLabels: Bool {
        [.english, .japanese, .korean].contains(editor.language)
    }
    private func readerText(_ english: String, _ japanese: String, _ korean: String) -> String {
        switch editor.language {
        case .japanese: return japanese
        case .korean: return korean
        default: return english
        }
    }
    private var title: String {
        guard partner else { return "更正我的发言" }
        if let prompt = editor.partnerPrompt { return prompt }
        if !hasReaderLabels { return editor.language.nativeName }
        return readerText("Please type here", "こちらに入力してください", "여기에 입력해 주세요")
    }
    private var hint: String {
        guard partner else { return "修改中文后，将用 \(editor.language.name) 播出更正。" }
        return readerText("Amount, time, name or address", "金額、時刻、名前、住所など", "금액, 시간, 이름 또는 주소")
    }
    private var confirmLabel: String {
        guard partner else { return "翻译并播报更正" }
        return readerText("Confirm", "確定", "확인")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AudioPageTitle(title)
                if !partner || hasReaderLabels { Text(hint).font(.subheadline).foregroundStyle(AudioTheme.secondary) }
                TextField("", text: $text, axis: .vertical)
                    .accessibilityLabel(title)
                    .font(.body)
                    .lineLimit(2...6)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .disabled(busy)
                    .padding(16).frame(minHeight: 100, alignment: .topLeading)
                    .background(AudioTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(focused ? AudioTheme.accent : AudioTheme.separator, lineWidth: focused ? 1.5 : 1)
                            .allowsHitTesting(false)
                    }
                if text.count > ReplayPolicy.maximumCaptionCharacters {
                    Text(verbatim: "\(text.count) / \(ReplayPolicy.maximumCaptionCharacters)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !partner && !message.isEmpty {
                    HStack {
                        if busy { ProgressView() }
                        Text(message).font(.footnote)
                    }
                }
                if partner && hasReaderLabels {
                    Text(readerText("Tap Confirm to return to the conversation and resume listening.", "確定すると会話に戻り、通訳を再開します。",
                                    "확인을 누르면 대화로 돌아가 통역을 재개합니다."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    focused = false
                    submit(text)
                } label: {
                    if partner && !hasReaderLabels {
                        Image(airLive: .confirm).font(.title2)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .foregroundStyle(.white).glassSurface(in: Capsule(), role: .primary)
                            .accessibilityLabel("确认输入")
                    } else {
                        AudioActionLabel(title: confirmLabel, symbol: partner ? .confirm : .speaker)
                    }
                }
                .buttonStyle(.plain)
                .opacity(busy || !editor.accepts(text) ? 0.5 : 1)
                .disabled(busy || !editor.accepts(text))
                Button(action: cancel) {
                    if partner && !hasReaderLabels {
                        Label("取消", systemImage: "xmark").labelStyle(.iconOnly)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        Text(partner ? readerText("Cancel", "キャンセル", "취소") : "取消")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
            .padding(22)
        }
        .scrollDismissesKeyboard(.interactively)
        .audioPage()
        .onAppear { focused = true }
    }
}
