import SwiftUI
import UIKit

/// Only final text is eligible. The comparison never changes the subtitle,
/// issues a network request, or sends speech to the audio session.
struct TranslationCheckRow: View {
    private struct Input: Hashable, Sendable {
        let original: String
        let translated: String
        let source: AppLanguage?
        let target: AppLanguage?
        let home: AppLanguage
    }
    private let input: Input?
    private let conversionText: String?
    private let replayOriginal: (() -> Void)?
    private let warningsOnly: Bool
    @AppStorage("captions.highlightInformation") private var enabled = true
    @State private var review: (input: Input, result: TranslationCheck)?
    @State private var expanded = false
    @State private var copied = false

    init(original: String, translated: String, source: AppLanguage?, target: AppLanguage?,
         home: AppLanguage = .chinese, warningsOnly: Bool = false, originalOnly: Bool = false, replayOriginal: (() -> Void)? = nil) {
        input = original.isEmpty || translated.isEmpty || original == translated ? nil :
            Input(original: original, translated: translated, source: source, target: target, home: home)
        conversionText = !original.isEmpty && (!translated.isEmpty || originalOnly) ? original : nil
        self.replayOriginal = replayOriginal
        self.warningsOnly = warningsOnly
    }

    init(entry: DialogueEntry, warningsOnly: Bool = false) {
        let eligible = !entry.isProvisional && !entry.translationPending && entry.supersededBy == nil
        self.init(original: entry.original, translated: eligible ? entry.translated : "",
                  source: entry.sourceLanguage, target: entry.translatedLanguage, home: entry.homeLanguage, warningsOnly: warningsOnly,
                  originalOnly: eligible)
    }

    init(caption: Caption, model: TranslationViewModel, warningsOnly: Bool = false) {
        let eligible = !caption.isProvisional && caption.status != .superseded && caption.status != .unconfirmed
        let play: (() -> Void)?
        if model.hasOriginal(caption) {
            play = { [weak model] in model?.requestListeningReplay(caption.id, mode: .original) }
        } else { play = nil }
        self.init(original: caption.original, translated: eligible ? caption.translated : "",
                  source: caption.detectedLanguage ?? caption.sourceLanguage, target: caption.targetLanguage, home: model.homeLanguage,
                  warningsOnly: warningsOnly, originalOnly: eligible && caption.status == .originalOnly, replayOriginal: play)
    }

    var body: some View {
        if let conversionText { ConversionReferenceRow(text: conversionText) }
        if enabled, let input {
            VStack(alignment: .leading, spacing: 4) {
                if let review, review.input == input, !warningsOnly || !review.result.concerns.isEmpty {
                    disclosure(review.result, input: input)
                }
            }
            .task(id: input) {
                expanded = false
                copied = false
                review = nil
                let task = Task.detached(priority: .utility) {
                    guard !Task.isCancelled else { return nil as TranslationCheck? }
                    return TranslationCheck(original: input.original, translated: input.translated,
                                            source: input.source, target: input.target)
                }
                let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled, let result else { return }
                review = (input, result)
            }
        }
    }

    @ViewBuilder
    private func disclosure(_ check: TranslationCheck, input: Input) -> some View {
        let first = check.concerns.first
        let items = check.original.isEmpty ? check.translated : check.original
        let excerpt = items.prefix(3).map(\.raw).joined(separator: " · ")
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: first == nil ? "text.magnifyingglass" : "exclamationmark.triangle")
                Text(first?.rawValue ?? "核对")
                Text(verbatim: excerpt).lineLimit(1).truncationMode(.tail)
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(first == nil ? AudioTheme.accent : Color.primary)
            .background((first == nil ? AudioTheme.accent : Color.orange).opacity(0.13), in: Capsule())
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityHint(expanded ? "收起原文与译文对照" : "展开原文与译文对照")
        if expanded {
            VStack(alignment: .leading, spacing: 8) {
                if !check.concerns.isEmpty {
                    Text(check.concerns.map(\.rawValue).joined(separator: " · "))
                        .font(.footnote.weight(.semibold))
                }
                line("原文", details: check.original, text: input.original)
                line("译文", details: check.translated, text: input.translated)
                Text("本机只比对可识别的字面信息，语义和单位请与对方确认。")
                    .font(.caption).foregroundStyle(AudioTheme.secondary)
                if let question = followUp(check, input: input) {
                    Divider()
                    Text(question).font(.body).textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = question
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : "复制追问", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }.font(.footnote).buttonStyle(.borderless).frame(minHeight: 44)
                }
                if let replayOriginal {
                    Button(action: replayOriginal) { Label("回听原声", systemImage: AirLiveSymbol.listen.rawValue) }
                        .font(.footnote).buttonStyle(.borderless).frame(minHeight: 44)
                }
            }
            .padding(AudioTheme.rowInset).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: AudioTheme.cardShape)
        }
    }

    private func line(_ title: String, details: [TranslationCheck.Detail], text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
            if !details.isEmpty {
                Text(verbatim: details.prefix(12).map(\.raw).joined(separator: " · "))
                    .font(.subheadline.weight(.semibold)).monospacedDigit().textSelection(.enabled)
            }
            HighlightedCaptionText(text: text, enabled: true).equatable().captionLine().textSelection(.enabled)
        }
    }

    private func followUp(_ check: TranslationCheck, input: Input) -> String? {
        guard let language = input.source else { return nil }
        let other = language == input.home ? input.target : language
        guard let other else { return nil }
        let question: DialogueQuestion
        if check.concerns.contains(.negative) || check.concerns.contains(.timing) ||
            check.original.contains(where: { $0.kind == .negation || $0.kind == .dateTime || $0.excluded }) {
            question = .repeatLast
        } else if check.original.count == 1, let value = check.original.first,
                  value.kind == .number || value.kind == .amount, value.raw.count <= 32,
                  language != input.home, check.concerns.isEmpty {
            question = .confirm(value.raw)
        } else { question = .writeNumber }
        return question.phrase(in: other) ?? DialogueQuestion.repeatLast.phrase(in: other)
    }
}
