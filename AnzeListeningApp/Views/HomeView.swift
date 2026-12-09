import SwiftUI
import SwiftData

struct HomeView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query private var settingsQuery: [Settings]
    @Query private var playlists: [Playlist]
    @Query private var plans: [Plan]
    @State private var month = Date()
    @State private var selectedDay = DateUtil.startOfDay(Date())
    @State private var showPlaylists = false
    @State private var showPlans = false

    private var isPad: Bool { sizeClass == .regular }
    private var settings: Settings? { settingsQuery.first }
    private var calendarMode: CalendarViewMode { settings?.calendarView ?? .week }
    private var isTodaySelected: Bool { DateUtil.isSameDay(selectedDay, Date()) }
    private var canCheckSelected: Bool { DateUtil.key(selectedDay) <= DateUtil.key(Date()) }

    private var selectedGroups: [TaskGroup] { app.taskGroups(on: selectedDay) }
    private var selectedDoneCount: Int { selectedGroups.reduce(0) { $0 + $1.doneCount } }
    private var selectedPendingCount: Int { selectedGroups.reduce(0) { $0 + $1.pendingCount } }
    private var selectedAudioCount: Int { selectedGroups.reduce(0) { $0 + $1.audioCount } }
    private var selectedTotalSeconds: TimeInterval { selectedGroups.reduce(0) { $0 + $1.totalDuration } }
    private var selectedQueueCount: Int { app.queueIDs(on: selectedDay).count }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    greeting
                    calendarCard
                    libraryEntry
                    tasksSection
                }
                .padding(.horizontal, isPad ? 24 : 16)
                .padding(.top, 6)
                .padding(.bottom, 20)
                .frame(maxWidth: Metrics.contentWidth(isPad: isPad))
                .frame(maxWidth: .infinity)
            }
            .background(Palette.appBg.ignoresSafeArea())
            .navigationBarHidden(true)
            .sheet(isPresented: $showPlaylists) { PlaylistListView().environmentObject(app) }
            .sheet(isPresented: $showPlans) { PlanView().environmentObject(app) }
        }
    }

    // MARK: - 顶部问候（极简：头像 + 名字 + 今天进度）

    private var greeting: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Palette.primaryLight)
                Text("安").font(.system(size: 15, weight: .heavy)).foregroundStyle(Palette.primaryDark)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                FitText(text: "安安", font: .system(size: 17, weight: .heavy), lines: 1)
                FitText(text: todaySummary,
                        font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private var todaySummary: String {
        let todayGroups = app.taskGroups(on: Date())
        let pending = todayGroups.reduce(0) { $0 + $1.pendingCount }
        let done = todayGroups.reduce(0) { $0 + $1.doneCount }
        let minutes = Int(app.dailyListenedSeconds / 60)
        var parts: [String] = [DateUtil.friendlyDate(Date())]
        if pending > 0 { parts.append("还剩 \(pending) 首") }
        else if done > 0 { parts.append("今天已完成") }
        if minutes > 0 { parts.append("已听 \(minutes) 分钟") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 学习日历

    private var calendarCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Button { shiftRange(-1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.textSub)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                FitText(text: calendarMode == .week ? weekTitle : DateUtil.yearMonthText(month),
                        font: .system(size: 14, weight: .bold), lines: 1, alignment: .center)
                    .frame(maxWidth: .infinity)

                Button { shiftRange(1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.textSub)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                if !isTodaySelected {
                    Button {
                        month = Date()
                        selectedDay = DateUtil.startOfDay(Date())
                    } label: {
                        FitText(text: "今天", font: .system(size: 11, weight: .bold),
                                color: Palette.primary, lines: 1)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Palette.primaryLight)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            CalendarGridView(month: $month, mode: calendarMode, selected: $selectedDay,
                             mark: { app.dayMark($0) })

            Divider().background(Palette.line)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: isTodaySelected ? "今天" : DateUtil.friendlyDate(selectedDay),
                            font: .system(size: 13, weight: .bold), lines: 1)
                    FitText(text: daySubtitle, font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 4)
                Button {
                    Task {
                        await app.playDay(startingAt: nil, date: selectedDay,
                                          queueName: isTodaySelected ? "今日任务"
                                                     : DateUtil.friendlyDate(selectedDay) + "任务")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill").font(.system(size: 10, weight: .bold))
                        FitText(text: "开始听", font: .system(size: 12, weight: .bold),
                                color: .white, lines: 1)
                    }
                    .padding(.horizontal, 13).padding(.vertical, 8)
                    .background(selectedQueueCount > 0 ? Palette.primary : Palette.line)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(selectedQueueCount == 0)
            }
        }
        .padding(14)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 3)
    }

    private var daySubtitle: String {
        guard selectedAudioCount > 0 else { return "没有安排，去资源库加几首" }
        let minutes = Int(selectedTotalSeconds / 60)
        let time = minutes > 0 ? "约 \(minutes) 分钟" : "\(Int(selectedTotalSeconds)) 秒"
        return "\(selectedAudioCount) 首 · \(time) · 已完成 \(selectedDoneCount) 首"
    }

    private var weekTitle: String {
        let week = DateUtil.weekDates(around: month)
        guard let first = week.first, let last = week.last else { return DateUtil.yearMonthText(month) }
        return "\(DateUtil.friendlyDate(first)) - \(DateUtil.friendlyDate(last))"
    }

    private func shiftRange(_ direction: Int) {
        var comps = DateComponents()
        if calendarMode == .week { comps.day = direction * 7 } else { comps.month = direction }
        month = Calendar.current.date(byAdding: comps, to: month) ?? month
    }

    // MARK: - 我的听单 / 我的计划（一行两个入口，不再用彩色大卡）

    private var libraryEntry: some View {
        HStack(spacing: 0) {
            Button { showPlaylists = true } label: {
                entryCell(symbol: "music.note.list", title: "我的听单",
                          detail: playlists.isEmpty ? "未创建" : "\(playlists.count) 个")
            }
            .buttonStyle(.plain)

            Rectangle().fill(Palette.line).frame(width: 0.5, height: 34)

            Button { showPlans = true } label: {
                entryCell(symbol: "calendar", title: "我的计划",
                          detail: plans.isEmpty ? "未创建" : "\(plans.count) 个")
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 12)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func entryCell(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.primary)
            VStack(alignment: .leading, spacing: 1) {
                FitText(text: title, font: .system(size: 13, weight: .semibold), lines: 1)
                FitText(text: detail, font: .system(size: 10), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Palette.textSub.opacity(0.7))
        }
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
    }

    // MARK: - 当天任务

    private var tasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                FitText(text: isTodaySelected ? "今天任务" : "\(DateUtil.friendlyDate(selectedDay))任务",
                        font: .system(size: 19, weight: .heavy), lines: 1)
                Spacer(minLength: 4)

                if canCheckSelected && selectedPendingCount > 0 {
                    Button { app.completeAllTasks(dateKey: DateUtil.key(selectedDay)) } label: {
                        FitText(text: "全部打卡", font: .system(size: 11, weight: .bold),
                                color: Palette.primary, lines: 1)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Palette.primaryLight)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Menu {
                    Button { app.completeAllTasks(dateKey: DateUtil.key(selectedDay)) } label: {
                        Label("全部打卡", systemImage: "checkmark.circle")
                    }
                    Button { app.skipAllTasks(dateKey: DateUtil.key(selectedDay)) } label: {
                        Label("今天请假", systemImage: "moon.zzz")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.textSub)
                        .frame(width: 30, height: 30)
                        .background(Palette.surface)
                        .clipShape(Circle())
                }
                .disabled(!canCheckSelected)
            }

            if !canCheckSelected {
                FitText(text: "这一天还没到，只能查看安排", font: .system(size: 11),
                        color: Palette.textSub, lines: 1)
            }

            if selectedGroups.isEmpty {
                emptyTasks
            } else {
                ForEach(selectedGroups) { group in
                    TaskGroupCard(group: group, dateKey: DateUtil.key(selectedDay),
                                  canCheck: canCheckSelected)
                }
            }
        }
    }

    private var emptyTasks: some View {
        VStack(spacing: 8) {
            Image(systemName: "sun.max")
                .font(.system(size: 26))
                .foregroundStyle(Palette.primary.opacity(0.85))
            FitText(text: isTodaySelected ? "今天还没有安排" : "这一天没有任务",
                    font: .system(size: 14, weight: .bold), lines: 1, alignment: .center)
            FitText(text: "创建计划，或把音频加入听单后直接播放",
                    font: .system(size: 11), color: Palette.textSub, lines: 2, alignment: .center)
            Button { showPlans = true } label: {
                FitText(text: "去创建计划", font: .system(size: 12, weight: .bold),
                        color: .white, lines: 1)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(Palette.primary)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, minHeight: 150)
        .padding()
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - 日历网格（周 / 月，可点选）

struct CalendarGridView: View {
    @Binding var month: Date
    let mode: CalendarViewMode
    @Binding var selected: Date
    let mark: (String) -> DayMark

    private var weekdayLabels: [String] { ["日", "一", "二", "三", "四", "五", "六"] }

    private var dates: [Date?] {
        mode == .week ? DateUtil.weekDates(around: month).map { Optional($0) } : DateUtil.monthDates(around: month)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(weekdayLabels, id: \.self) { label in
                    FitText(text: label, font: .system(size: 10, weight: .medium),
                            color: Palette.textSub, lines: 1, alignment: .center)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(Array(dates.enumerated()), id: \.offset) { _, date in
                    if let date {
                        dayCell(date)
                    } else {
                        Color.clear.frame(height: 40)
                    }
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private func dayCell(_ date: Date) -> some View {
        let isToday = DateUtil.isSameDay(date, Date())
        let isSelected = DateUtil.isSameDay(date, selected)
        let marker = mark(DateUtil.key(date))
        let day = Calendar.current.component(.day, from: date)

        return Button {
            selected = DateUtil.startOfDay(date)
            month = date
        } label: {
            VStack(spacing: 3) {
                ZStack {
                    if isSelected {
                        Circle().fill(Palette.primary)
                    } else if isToday {
                        Circle().stroke(Palette.primary.opacity(0.6), lineWidth: 1.2)
                    }
                    FitText(text: "\(day)",
                            font: .system(size: 13, weight: isSelected || isToday ? .bold : .regular),
                            color: isSelected ? .white : Palette.text,
                            lines: 1, alignment: .center)
                }
                .frame(width: 30, height: 30)

                Circle()
                    .fill(dotColor(for: marker))
                    .frame(width: 3.5, height: 3.5)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func dotColor(for marker: DayMark) -> Color {
        switch marker {
        case .pending: return Palette.primary.opacity(0.55)
        case .done: return Palette.mint
        case .none: return .clear
        }
    }
}

// MARK: - 单个计划的当天任务卡

struct TaskGroupCard: View {
    @EnvironmentObject var app: AppState
    let group: TaskGroup
    let dateKey: String
    let canCheck: Bool

    private var minutesText: String {
        let seconds = group.totalDuration
        if seconds <= 0 { return "—" }
        let minutes = Int(seconds / 60)
        return minutes > 0 ? "\(minutes) 分钟" : "\(Int(seconds)) 秒"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: group.planName, font: .system(size: 14, weight: .bold), lines: 1)
                    FitText(text: "第 \(group.dayIndex)/\(group.totalDays) 天 · \(group.audioCount) 首 · \(minutesText) · 完成 \(group.doneCount)/\(group.audioCount)",
                            font: .system(size: 10), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 4)
                Button {
                    Task {
                        await app.playDay(startingAt: nil,
                                          date: DateUtil.date(fromKey: dateKey) ?? Date(),
                                          queueName: group.planName)
                    }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Palette.primary)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放这组任务")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                itemRow(item, index: index)
                if index != group.items.count - 1 {
                    Divider().background(Palette.line.opacity(0.7)).padding(.leading, 40)
                }
            }
            .padding(.bottom, 6)
        }
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func itemRow(_ item: TaskItemSnapshot, index: Int) -> some View {
        let done = item.status == .done
        let skipped = item.status == .skipped
        return HStack(spacing: 9) {
            FitText(text: "\(index + 1)", font: .system(size: 11, weight: .semibold),
                    color: Palette.textSub.opacity(0.8), lines: 1, alignment: .center)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                FitText(text: item.title,
                        font: .system(size: 13, weight: .regular),
                        color: done || skipped ? Palette.textSub : Palette.text, lines: 1)
                HStack(spacing: 6) {
                    if item.isCarryOver {
                        label("补听", Palette.primary)
                    }
                    label(item.isNew ? "新学" : "复习 \(item.stage) 天",
                          item.isNew ? Palette.primary : Palette.textSub)
                    if item.duration > 0 {
                        FitText(text: DateUtil.timeString(item.duration), font: .system(size: 10),
                                color: Palette.textSub.opacity(0.85), lines: 1, monospaced: true)
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                app.toggleDone(dateKey: dateKey, planID: group.planID, trackID: item.trackID)
            } label: {
                Image(systemName: done ? "checkmark.circle.fill" : (skipped ? "minus.circle.fill" : "circle"))
                    .font(.system(size: 21))
                    .foregroundStyle(done ? Palette.mint : (skipped ? Palette.sun : Palette.line))
            }
            .buttonStyle(.plain)
            .disabled(!canCheck)
            .opacity(canCheck ? 1 : 0.45)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            let queue = app.queueIDs(on: DateUtil.date(fromKey: dateKey) ?? Date())
            let trackID = item.trackID
            let name = group.planName
            Task { await app.play(trackID: trackID, queue: queue, queueName: name) }
        }
    }

    private func label(_ text: String, _ color: Color) -> some View {
        FitText(text: text, font: .system(size: 9, weight: .semibold), color: color, lines: 1)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(color.opacity(0.10))
            .clipShape(Capsule())
    }
}
