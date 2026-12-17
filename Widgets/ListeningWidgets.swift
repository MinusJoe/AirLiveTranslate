import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct AirLiveWidgets: WidgetBundle {
    var body: some Widget {
        ListeningControl()
        OpenAirLiveControl()
        ListeningActivityWidget()
    }
}

private struct ListeningControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: ListeningControlIdentity.kind) {
            ControlWidgetButton(action: ControlListeningIntent()) {
                Label("实时听译", systemImage: ListeningControlIdentity.symbol)
            }
        }
        .displayName("实时听译")
        .description("点一下开始麦克风听译，再点一下暂停。")
    }
}

private struct OpenAirLiveControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: ListeningControlIdentity.openKind) {
            ControlWidgetButton(action: OpenAirLiveIntent()) {
                Label("打开 VoxTranslate", systemImage: ListeningControlIdentity.openSymbol)
            }
        }
        .displayName("打开 VoxTranslate")
        .description("在前台打开 VoxTranslate，不开始听译。")
    }
}

private struct ListeningActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Label(context.state.label, systemImage: context.state.icon).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    if let pending = context.state.pending, pending > 0 {
                        Text("等待 \(pending)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    pauseButton(context)
                }
                HStack(spacing: 10) {
                    if let direction = context.state.direction { Text(direction).lineLimit(1) }
                    if let mode = context.state.recognitionMode { Text(mode) }
                }.font(.caption).foregroundStyle(.secondary)
                captions(context)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.label, systemImage: context.state.icon).font(.caption.weight(.semibold))
                }
                DynamicIslandExpandedRegion(.trailing) { pauseButton(context) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            if let direction = context.state.direction { Text(direction).lineLimit(1) }
                            if let mode = context.state.recognitionMode { Text(mode) }
                            Spacer()
                            if let pending = context.state.pending, pending > 0 { Text("等待 \(pending)") }
                        }.font(.caption2).foregroundStyle(.secondary)
                        captions(context)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: context.state.icon).foregroundStyle(.cyan)
            } compactTrailing: {
                if let count = context.state.pending, count > 0 {
                    Text("\(count)").monospacedDigit().accessibilityLabel("等待 \(count) 段")
                } else {
                    Text(context.state.dialogueState != nil ? "对话" : (context.state.simultaneous == true ? "同传" : "听译"))
                }
            } minimal: {
                Image(systemName: context.state.icon)
            }
        }
    }

    @ViewBuilder private func captions(_ context: ActivityViewContext<ListeningActivityAttributes>) -> some View {
        if !context.isStale, context.state.phase == .listening, let translation = context.state.translated {
            Text(verbatim: translation).font(.subheadline.weight(.medium)).lineLimit(2).privacySensitive()
            if let original = context.state.original {
                Text(verbatim: original).font(.caption).lineLimit(1).foregroundStyle(.secondary).privacySensitive()
            }
        }
    }

    @ViewBuilder private func pauseButton(_ context: ActivityViewContext<ListeningActivityAttributes>) -> some View {
        if context.state.phase != .paused && context.state.phase != .failed {
            Button(intent: PauseListeningIntent(sessionID: context.attributes.sessionID)) {
                if context.state.dialogueState != nil {
                    Label("结束对话", systemImage: "stop.fill").labelStyle(.iconOnly)
                } else { Label("暂停听译", systemImage: "pause.fill").labelStyle(.iconOnly) }
            }.buttonStyle(.bordered)
        }
    }
}
