import SwiftUI
import UserNotifications

private struct Departure: Identifiable, Codable, Equatable {
    let id: UUID
    let title: String
    let date: Date
    let minutes: Int?
    var key: String { "travel.event." + id.uuidString }
    var alarm: Date? { minutes.map { date.addingTimeInterval(-60 * Double($0)) } }
}

struct DepartureView: View {
    @State private var entries: [Departure] = []
    @State private var title = ""
    @State private var category = "航班"
    @State private var date = Date().addingTimeInterval(7200)
    @State private var minutes = -1
    @State private var busy = false
    @State private var ready = false
    @State private var message = ""
    @State private var denied = false
    @Environment(\.scenePhase) private var phase
    private let url = PrivateTravelFiles.directory.appendingPathComponent("departures.json")
    private let center = UNUserNotificationCenter.current()

    init(draft: String? = nil) {
        guard let draft else { return }
        let kind = ["航班", "退房", "还车"].first { draft.contains($0) } ?? "其他"
        _category = State(initialValue: kind)
        _title = State(initialValue: draft == kind ? "" : draft)
        _minutes = State(initialValue: 0)
    }

    var body: some View {
        List {
            if !entries.isEmpty {
                Section {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(verbatim: entry.title).font(.subheadline.weight(.semibold))
                                Spacer()
                                TimelineView(.periodic(from: .now, by: 30)) { tick in
                                    if entry.date > tick.date {
                                        Text(entry.date, style: .timer).monospacedDigit().multilineTextAlignment(.trailing)
                                            .foregroundStyle(AudioTheme.accent)
                                    } else { Text("已到时").foregroundStyle(.secondary) }
                                }
                            }
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.footnote)
                            if let lead = entry.minutes {
                                Label(denied ? "通知已关闭" : (lead == 0 ? "到时提醒" : "提前 \(lead) 分钟"),
                                      systemImage: denied ? "bell.slash" : "bell").font(.caption).foregroundStyle(.secondary)
                            }
                        }.swipeActions {
                            Button("删除", systemImage: "trash", role: .destructive) { remove(entry) }.disabled(busy)
                        }
                    }
                }.surfaceRow()
            }
            Section {
                Picker("类型", selection: $category) {
                    ForEach(["航班","退房","还车","其他"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented)
                TextField("备注（选填）", text: $title)
                DatePicker("时间", selection: $date, in: Date()...)
                Picker("提醒", selection: $minutes) {
                    Text("不提醒").tag(-1)
                    Text("到时").tag(0)
                    ForEach([15,30,60,120,180], id: \.self) { Text("提前 \($0) 分钟").tag($0) }
                }
                Button("添加倒计时", systemImage: "plus") { add() }
                    .disabled(!ready || entries.count >= 40 || title.count > 60)
                if busy { ProgressView() }
            } header: { Text("新行程 · " + TimeZone.current.identifier) } footer: {
                Text(message.isEmpty ? "按手机当前时区输入，最多 40 条。通知不显示备注。" : message)
            }
              .surfaceRow().disabled(busy)
        }.audioList().navigationTitle("出行倒计时")
            .task(id: phase) {
                guard phase == .active else { return }
                do { entries = try read(); ready = true }
                catch { ready = false; message = "无法读取，请解锁后重试。" }
                denied = await center.notificationSettings().authorizationStatus == .denied
            }
    }

    private func read() throws -> [Departure] {
        try PrivateTravelFiles.read([Departure].self, at: url) ?? []
    }

    private func persist(_ next: [Departure]) throws {
        guard ready, try read() == entries else { throw CocoaError(.fileWriteUnknown) }
        try PrivateTravelFiles.write(next, at: url)
        entries = next
    }

    private func remove(_ entry: Departure) {
        guard !busy else { return }
        do {
            try persist(entries.filter { $0.id != entry.id })
            clearNotification(entry)
            message = ""
        } catch { message = "删除失败，请重新打开后重试。" }
    }

    private func clearNotification(_ entry: Departure) {
        center.removePendingNotificationRequests(withIdentifiers: [entry.key])
        center.removeDeliveredNotifications(withIdentifiers: [entry.key])
    }

    private func add() {
        guard !busy, date > Date() else { message = "请选择未来时间。"; return }
        let type = category
        let lead = minutes
        let entry = Departure(id: UUID(), title: title.isEmpty ? type : type + " · " + title,
                              date: date, minutes: minutes < 0 ? nil : minutes)
        busy = true
        Task {
            defer { busy = false }
            do {
                if let alarm = entry.alarm {
                    guard alarm > Date() else { message = "提醒时间已过，请调整。"; return }
                    guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                        message = "未获通知权限，请改选不提醒或在系统设置中开启。"; return
                    }
                    let content = UNMutableNotificationContent()
                    content.title = "出行提醒"
                    content.body = lead == 0 ? type + "时间到了" : "\(type) · 还有 \(lead) 分钟"
                    content.sound = .default
                    let interval = alarm.timeIntervalSinceNow
                    guard interval > 0 else { message = "提醒时间已过，请调整。"; return }
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                    try await center.add(UNNotificationRequest(identifier: entry.key, content: content, trigger: trigger))
                }
                try persist((entries + [entry]).sorted { $0.date < $1.date })
                title = ""
                message = "已添加"
            } catch {
                clearNotification(entry)
                message = "未能添加行程，请检查通知权限或重新打开。"
            }
        }
    }
}
