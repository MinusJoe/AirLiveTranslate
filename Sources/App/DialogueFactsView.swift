import SwiftUI

struct DialogueFactsSection: View {
    let record: SavedDialogue
    @ObservedObject var store: DialogueHistoryStore
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @State private var proposal: MeetingConnection?
    @State private var expanded = true
    @State private var calendar: DialogueFact?
    @AppStorage("travel.destination") private var destination = "JP"
    private var place: TravelDestination {
        TravelDestination.places.first { $0.id == destination } ?? TravelDestination.places[0]
    }

    var body: some View {
        Section {
            if let facts = record.facts, !facts.isEmpty {
                DisclosureGroup(isExpanded: $expanded) {
                    ForEach(facts) { fact in
                        if fact.number > 0, fact.number <= record.turns.count,
                           record.turns[fact.number - 1].original.contains(fact.quote) {
                            factRow(fact, turn: record.turns[fact.number - 1])
                        }
                    }
                } label: {
                    Label { Text("对话要点 · \(facts.count)") } icon: { AssistantGlyph(size: 18) }.font(.subheadline.weight(.semibold))
                }
            }
            if store.analyzing == record.id {
                HStack {
                    ProgressView("正在提取")
                    Spacer()
                    Button("取消") { store.cancelAnalysis() }.buttonStyle(.borderless)
                }
            } else if let service = preferences.dialogueAssistant {
                Button { proposal = service } label: {
                    Label { Text(record.facts == nil ? "AI 提取要点" : "重新提取") } icon: { AssistantGlyph(size: 18) }
                }.disabled(store.analyzing != nil || !store.available(record))
            } else if record.facts == nil && !preferences.travelLocalOnly {
                NavigationLink { ModelCenterDestination(showServices: true) } label: {
                    Label { Text("配置 AI 助手") } icon: { AssistantGlyph(size: 18) }
                }
            }
            if let issue = store.analysisError, issue.id == record.id {
                Text(issue.text).font(.footnote).foregroundStyle(AudioTheme.secondary)
            }
        } footer: {
            if let model = record.factsModel { Text("由 \(model) 提取，请对照原句核实。") }
        }
        .surfaceRow()
        .actionPrompt(item: $proposal) { service in
            ActionPrompt("在线提取对话要点？",
                         message: "发送 \(record.turns.count) 句原文和说话人标签到 \(service.baseURL) · \(service.model)。长对话将分批处理。",
                         primary: PromptAction("提取", .cloud) {
                store.extract(record, service: service, preferences: preferences)
            })
        }
        .audioSheet(item: $calendar) { fact in FactCalendarView(fact: fact) }
    }

    private func factRow(_ fact: DialogueFact, turn: SavedDialogue.Turn) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(fact.kind.title).foregroundStyle(AudioTheme.accent)
                Text("第 \(fact.number) 句 · " + turn.speaker).foregroundStyle(AudioTheme.secondary)
                Spacer()
                Menu {
                    if let draft = fact.itinerary {
                        NavigationLink {
                            TravelCardView(destination: place.title, code: place.id, suggested: draft)
                        } label: { Label("填入行程卡 · " + place.title, systemImage: "suitcase") }
                    }
                    Button("添加日历提醒", systemImage: "calendar.badge.plus") { calendar = fact }
                    ShareLink(item: fact.quote) { Label("分享原文", systemImage: "square.and.arrow.up") }
                } label: { Image(airLive: .more).frame(width: 44, height: 44) }
                    .accessibilityLabel("使用这条信息")
            }.font(AudioTheme.meta)
            Text(verbatim: fact.quote).captionLine().textSelection(.enabled)
            if turn.original != fact.quote {
                Text(verbatim: turn.original).font(.footnote).foregroundStyle(AudioTheme.secondary).textSelection(.enabled)
            }
            if !turn.translation.isEmpty && turn.translation != turn.original {
                Text(verbatim: turn.translation).captionLine().foregroundStyle(AudioTheme.accent)
            }
        }.padding(.bottom, 6)
    }
}

private struct FactCalendarView: View {
    let fact: DialogueFact
    @Environment(\.dismiss) private var dismiss
    @State private var time = Date().addingTimeInterval(3600)
    @State private var edit = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: fact.quote)
                    DatePicker("提醒时间", selection: $time).datePickerStyle(.graphical)
                    Button("在日历中核对", systemImage: "calendar") { edit = true }
                } footer: { Text("请手动核对日期和时区，保存后在开始时提醒。") }.surfaceRow()
            }.audioList().navigationTitle("日历提醒").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { AudioCloseButton { dismiss() } } }
        }
        .sheet(isPresented: $edit) {
            CalendarReview(title: fact.quote, start: time, alertAtStart: true) { saved in
                edit = false
                if saved { dismiss() }
            }
        }
    }
}
