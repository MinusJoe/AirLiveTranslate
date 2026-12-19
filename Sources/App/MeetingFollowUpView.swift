import SwiftUI
import EventKit
import EventKitUI

struct MeetingFollowUpView: View {
    private let followUp: MeetingFollowUp
    @State private var subject: String
    @State private var draft: String
    @State private var selected: MeetingFollowUp.Action?

    init(minutes: MeetingMinutes, summary: String) {
        let built = MeetingFollowUp(minutes: minutes, summary: summary)
        followUp = built
        _subject = State(initialValue: built.title)
        _draft = State(initialValue: built.body)
    }

    var body: some View {
        List {
            if !followUp.tasks.isEmpty {
                Section {
                    ForEach(followUp.tasks) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.text).font(.subheadline.weight(.semibold))
                            if let who = item.owner { LabeledContent("负责人线索", value: who) }
                            if let due = item.deadline { LabeledContent("期限线索", value: due) }
                            Text("[\(item.number)] " + item.original)
                                .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                            Button { selected = item } label: {
                                Label("编辑日历事项", systemImage: "calendar.badge.plus")
                            }.buttonStyle(.borderless).frame(minHeight: 44)
                        }.padding(.vertical, 4)
                    }
                } header: { Text("待跟进") } footer: {
                    Text("请对照原句核实负责人和期限。日历日期由你选择，只有在系统编辑器点保存才添加。")
                }.surfaceRow()
            }
            Section {
                TextField("主题", text: $subject).font(.headline)
                TextEditor(text: $draft).font(.body).frame(minHeight: 240)
                ShareLink(item: draft, subject: Text(subject)) {
                    Label("分享草稿", systemImage: AirLiveSymbol.exportFile.rawValue)
                }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: { Text("跟进邮件草稿") } footer: {
                Text("按当前总结整理，未发送给任何人。离开此页后不保留草稿。")
            }.surfaceRow()
        }
        .audioList().navigationTitle("会议跟进").navigationBarTitleDisplayMode(.inline)
        .audioSheet(item: $selected) { item in MeetingCalendarDraft(action: item) }
    }
}

private struct MeetingCalendarDraft: View {
    let action: MeetingFollowUp.Action
    @State private var date = Date().addingTimeInterval(3600)
    @State private var editor = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(action.text)
                    if let hint = action.deadline { LabeledContent("原话中的期限", value: hint) }
                    DatePicker("安排时间", selection: $date).datePickerStyle(.graphical)
                } footer: {
                    Text("请手动选择日期和时间，默认时间不代表对方承诺的日期。")
                }
                Button("在日历中核对") { editor = true }
            }
            .audioList().navigationTitle("选择跟进时间").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .sheet(isPresented: $editor) {
            CalendarReview(title: action.text, start: date) { saved in
                editor = false
                if saved { dismiss() }
            }
        }
    }
}

struct CalendarReview: UIViewControllerRepresentable {
    let title: String
    let start: Date
    var alertAtStart = false
    let finish: (Bool) -> Void

    @MainActor
    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let store = EKEventStore()
        let complete: (Bool) -> Void
        init(complete: @escaping (Bool) -> Void) { self.complete = complete }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            complete(action == .saved)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(complete: finish) }
    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let view = EKEventEditViewController()
        let store = context.coordinator.store
        let event = EKEvent(eventStore: store)
        event.title = String(title.prefix(240))
        event.startDate = start
        event.endDate = start.addingTimeInterval(1800)
        if alertAtStart { event.addAlarm(EKAlarm(relativeOffset: 0)) }
        view.eventStore = store
        view.event = event
        view.editViewDelegate = context.coordinator
        return view
    }
    func updateUIViewController(_ view: EKEventEditViewController, context: Context) {}
}
