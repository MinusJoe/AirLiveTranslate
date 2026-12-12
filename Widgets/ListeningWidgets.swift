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
                Label("打开 DuoWave", systemImage: ListeningControlIdentity.openSymbol)
            }
        }
        .displayName("打开 DuoWave")
        .description("在前台打开 DuoWave，不开始听译。")
    }
}

private struct ListeningActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { context in
            HStack {
                Label(context.state.phase.title, systemImage: "waveform")
                Spacer()
                pauseButton(context)
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) { Text(context.state.phase.title) }
                DynamicIslandExpandedRegion(.trailing) { pauseButton(context) }
            } compactLeading: {
                Image(systemName: "waveform")
            } compactTrailing: {
                Text("听译")
            } minimal: {
                Image(systemName: "waveform")
            }
        }
    }

    @ViewBuilder private func pauseButton(_ context: ActivityViewContext<ListeningActivityAttributes>) -> some View {
        if context.state.phase != .paused && context.state.phase != .failed {
            Button(intent: PauseListeningIntent(sessionID: context.attributes.sessionID)) {
                Label("暂停听译", systemImage: "pause.fill").labelStyle(.iconOnly)
            }.buttonStyle(.bordered)
        }
    }
}
