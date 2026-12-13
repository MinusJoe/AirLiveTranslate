import SwiftUI

/// Keep the language and the two controls on one line only if their labels fit.
struct TranscriptToolsRow<Language: View, Tool: View>: View {
    @Binding var layout: TranscriptLayout
    let language: Language
    let tool: Tool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(layout: Binding<TranscriptLayout>, @ViewBuilder language: () -> Language, @ViewBuilder tool: () -> Tool) {
        _layout = layout
        self.language = language()
        self.tool = tool()
    }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize { wrapped }
            else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        language.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        TranscriptLayoutTags(layout: $layout)
                        tool.fixedSize(horizontal: true, vertical: false)
                    }
                    wrapped
                }
            }
        }
        .transcriptToolFont()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var wrapped: some View {
        VStack(alignment: .leading, spacing: 0) {
            language.fixedSize(horizontal: false, vertical: true)
            AdaptiveRow {
                TranscriptLayoutTags(layout: $layout)
                tool
            }
        }
    }
}

struct TranscriptLayoutTags: View {
    @Binding var layout: TranscriptLayout
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionFrame

    var body: some View {
        HStack(spacing: 0) {
            ForEach(TranscriptLayout.allCases, id: \.self) { item in
                let selected = item == layout
                Button {
                    if !selected { layout = item }
                } label: {
                    HStack(spacing: 3) {
                        if selected && differentiateWithoutColor {
                            Image(airLive: .confirm).accessibilityHidden(true)
                        }
                        Text(item.title)
                    }
                    .transcriptToolFont(selected ? .bold : .medium)
                    .foregroundStyle(selected ? Color.white : AudioTheme.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 12)
                    .frame(minWidth: 36, minHeight: 44)
                    .matchedGeometryEffect(id: item, in: selectionFrame)
                    .padding(item == .article ? .leading : .trailing, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background {
            ZStack {
                GlassChoiceTrack().padding(.horizontal, 6).padding(.vertical, 10)
                // Project one lens onto either label's measured frame. The
                // padding keeps the compact visual size and full touch area.
                Color.clear.glassSurface(in: Capsule(), role: .selection)
                    .padding(.vertical, 12)
                    .matchedGeometryEffect(id: layout, in: selectionFrame, isSource: false)
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0.025), value: layout)
        .fixedSize(horizontal: true, vertical: false).textCase(nil)
        .accessibilityElement(children: .contain).accessibilityLabel("阅读方式")
    }
}

struct TranscriptParagraphView<Row: Identifiable, Detail: View, Accessory: View>: View {
    let paragraph: ReadingParagraph<Row>
    let detail: (Row) -> Detail
    let accessory: (Row) -> Accessory
    let onInspect: () -> Void
    @AppStorage("captions.highlightInformation") private var highlight = true
    @State private var expanded = false

    init(paragraph: ReadingParagraph<Row>, onInspect: @escaping () -> Void = {}, @ViewBuilder accessory: @escaping (Row) -> Accessory,
         @ViewBuilder detail: @escaping (Row) -> Detail) {
        self.paragraph = paragraph
        self.onInspect = onInspect
        self.accessory = accessory
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if paragraph.speaker != nil || paragraph.note != nil {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let speaker = paragraph.speaker {
                            Text(speaker).font(.subheadline.weight(.semibold)).foregroundStyle(AudioTheme.accent)
                                .accessibilityAddTraits(.isHeader)
                        }
                        if let note = paragraph.note {
                            Text(note).font(AudioTheme.meta).foregroundStyle(AudioTheme.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    disclosure
                }
                paragraphText
            } else {
                HStack(alignment: .top, spacing: 2) {
                    paragraphText
                    disclosure
                }
            }
            if expanded {
                ForEach(paragraph.rows) { row in
                    Divider().accessibilityHidden(true)
                    detail(row)
                }
            } else {
                ForEach(paragraph.rows) { row in accessory(row) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
    }

    private var paragraphText: some View {
        HighlightedCaptionText(text: paragraph.text, enabled: highlight)
            .equatable().captionLine().textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var disclosure: some View {
        Button {
            if !expanded { onInspect() }
            expanded.toggle()
        } label: {
            Image(airLive: expanded ? .collapseDetails : .sentenceDetails)
                .font(.subheadline.weight(.medium)).frame(width: AudioTheme.touchTarget, height: AudioTheme.touchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(AudioTheme.secondary)
        .accessibilityLabel(expanded ? "收起逐句详情" : "查看逐句详情")
        .accessibilityValue("\(paragraph.rows.count) 条")
    }
}

extension TranscriptParagraphView where Accessory == EmptyView {
    init(paragraph: ReadingParagraph<Row>, onInspect: @escaping () -> Void = {}, @ViewBuilder detail: @escaping (Row) -> Detail) {
        self.init(paragraph: paragraph, onInspect: onInspect, accessory: { _ in EmptyView() }, detail: detail)
    }
}
