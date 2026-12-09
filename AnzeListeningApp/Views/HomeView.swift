import SwiftUI
import SwiftData

struct HomeView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query private var settingsQuery: [Settings]
    @Query private var playlists: [Playlist]
    @Query private var plans: [Plan]
    @State private var showPlaylist = false
    @State private var showPlans = false
    @State private var showStats = false
    @State private var showSettings = false
    @State private var month = Date()
    @State private var selectedDay = DateUtil.startOfDay(Date())

    private var isPad: Bool { sizeClass == .regular }
    private var settings: Settings? { settingsQuery.first }
    private var calendarMode: CalendarViewMode { settings?.calendarView ?? .week }
    private var isTodaySelected: Bool { DateUtil.isSameDay(selectedDay, Date()) }
    private var canCheckSelected: Bool { DateUtil.key(selectedDay) <= DateUtil.key(Date()) }

    var body: some View {
        NavigationStack {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    calendarCard
                    entryRow
                    dayTasksSection
                }
                .padding(.horizontal, isPad ? 24 : 16)
                .padding(.top, 8)
                .padding(.bottom, 96)
                .frame(maxWidth: Metrics.contentWidth(isPad: isPad))
                .frame(maxWidth: .infinity)
            }
        }
        .background(Palette.appBg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $showPlaylist) { PlaylistListView().environmentObject(app) }
        .navigationDestination(isPresented: $showPlans) { PlanView().environmentObject(app) }
        .navigationDestination(isPresented: $showStats) { StatsView().environmentObject(app) }
        .navigationDestination(isPresented: $showSettings) { SettingsView().environmentObject(app) }
        }
    }

    // MARK: - 学习日历卡

    private var calendarCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(Palette.sunLight)
                    Text("安").font(.system(size: 18, weight: .heavy)).foregroundStyle(Palette.primaryDark)
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 1) {
                    FitText(text: "安安的学习日历", font: .system(size: 16, weight: .heavy), lines: 1)
                    FitText(text: DateUtil.yearMonthText(month),
                            font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 6)
                headerButton(title: "最近学习", symbol: "clock.fill") { showStats = true }
                headerButton(title: "设置", symbol: "gearshape.fill") { showSettings = true }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)

            // 月份 / 周切换
            HStack(spacing: 10) {
                Button { shiftRange(-1) } label: {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.textSub).frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                FitText(text: calendarMode == .week ? weekTitle : DateUtil.yearMonthText(month),
                        font: .system(size: 14, weight: .heavy), lines: 1, alignment: .center)
                    .frame(maxWidth: .infinity)
                Button { shiftRange(1) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.textSub).frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                Button {
                    month = Date()
                    selectedDay = DateUtil.startOfDay(Date())
                } label: {
                    FitText(text: "回今天", font: .system(size: 11, weight: .bold), color: Palette.primary, lines: 1)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Palette.primaryLight)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)

            CalendarGridView(month: $month, mode: calendarMode, selected: $selectedDay,
                             mark: { app.dayMark($0) })

            // 打卡提示
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: isTodaySelected ? "完成今天的打卡吧" : "\(DateUtil.friendlyDate(selectedDay))的学习记录",
                            font: .system(size: 13, weight: .bold), color: Color(hex: "6B5B2E"), lines: 1)
                    FitText(text: "已听 \(selectedDoneCount) 个 · 待听 \(selectedPendingCount) 个",
                            font: .system(size: 11), color: Color(hex: "8A7A4E"), lines: 1)
                }
                Spacer(minLength: 4)
                Button {
                    Task { await app.playDay(startingAt: nil, date: selectedDay,
                                             queueName: isTodaySelected ? "今日任务" : DateUtil.friendlyDate(selectedDay) + "任务") }
                } label: {
                    FitText(text: selectedQueueCount > 0 ? "开始听›" : "暂无音频",
                            font: .system(size: 12, weight: .bold), color: .white, lines: 1)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(selectedQueueCount > 0 ? Palette.purple : Palette.textSub)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(selectedQueueCount == 0)
            }
            .padding(10)
            .background(Color(hex: "FFF6E0"))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color.black.opacity(0.06), radius: 10, x: 0, y: 4)
    }

    private var weekTitle: String {
        let week = DateUtil.weekDates(around: month)
        guard let first = week.first, let last = week.last else { return DateUtil.yearMonthText(month) }
        return "\(DateUtil.friendlyDate(first)) - \(DateUtil.friendlyDate(last))"
    }

    private func shiftRange(_ direction: Int) {
        let step = calendarMode == .week ? 7 : 0
        var comps = DateComponents()
        if calendarMode == .week {
            comps.day = direction * step
        } else {
            comps.month = direction
        }
        month = Calendar.current.date(byAdding: comps, to: month) ?? month
    }

    private func headerButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 16))
                FitText(text: title, font: .system(size: 10), lines: 1)
            }
            .foregroundStyle(Palette.textSub)
            .frame(width: 46)
        }
        .buttonStyle(.plain)
    }

    private var selectedGroups: [TaskGroup] { app.taskGroups(on: selectedDay) }
    private var selectedDoneCount: Int { selectedGroups.reduce(0) { $0 + $1.doneCount } }
    private var selectedPendingCount: Int { selectedGroups.reduce(0) { $0 + $1.pendingCount } }
    private var selectedQueueCount: Int { app.queueIDs(on: selectedDay).count }

    // MARK: - 我的听单 / 我的计划

    private var entryRow: some View {
        HStack(spacing: Metrics.gap) {
            entryCard(title: "我的听单",
                      sub: playlists.isEmpty ? "点这里创建听单" : "\(playlists.count) 个听单",
                      symbol: "music.note.list",
                      tint: Palette.sky, bg: Palette.skyLight) { showPlaylist = true }

            entryCard(title: "我的计划",
                      sub: plans.isEmpty ? "点这里创建计划" : "\(plans.count) 个计划",
                      symbol: "calendar.badge.clock",
                      tint: Palette.primary, bg: Palette.primaryLight) { showPlans = true }
        }
    }

    private func entryCard(title: String, sub: String, symbol: String,
                           tint: Color, bg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconSlot(symbol: symbol, foreground: tint, background: bg, size: 18, slot: 38)
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: title, font: .system(size: 14, weight: .heavy), lines: 1)
                    FitText(text: sub, font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Palette.textSub)
            }
            .padding(13)
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 当天任务

    private var dayTasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: isTodaySelected ? "今天任务" : "\(DateUtil.friendlyDate(selectedDay))任务",
                            font: .system(size: 21, weight: .heavy), lines: 1)
                    FitText(text: "\(selectedGroups.count) 个计划 · \(selectedPendingCount) 个待听",
                            font: .system(size: 12), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 4)
                Button { app.completeAllTasks(dateKey: DateUtil.key(selectedDay)) } label: {
                    FitText(text: "全部打卡", font: .system(size: 11, weight: .bold),
                            color: canCheckSelected ? Palette.primary : Palette.textSub, lines: 1)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(canCheckSelected ? Palette.primaryLight : Palette.appBg)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canCheckSelected)

                Button { app.skipAllTasks(dateKey: DateUtil.key(selectedDay)) } label: {
                    FitText(text: "全部请假", font: .system(size: 11, weight: .bold),
                            color: canCheckSelected ? Palette.sun : Palette.textSub, lines: 1)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(canCheckSelected ? Palette.sunLight : Palette.appBg)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canCheckSelected)
            }

            if !canCheckSelected {
                HStack(spacing: 6) {
                    Image(systemName: "clock.badge.exclamationmark").font(.system(size: 11))
                    FitText(text: "这一天还没到，只能查看安排，不能打卡", font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                .foregroundStyle(Palette.textSub)
            }

            if selectedGroups.isEmpty {
                emptyTasks
            } else {
                ForEach(selectedGroups) { group in
                    TaskGroupCard(group: group, dateKey: DateUtil.key(selectedDay),
                                  canCheck: canCheckSelected,
                                  onOpenPlan: { showPlans = true })
                }
            }
        }
        .padding(.top, 2)
    }

    private var emptyTasks: some View {
        VStack(spacing: 10) {
            BareIcon(symbol: "sparkles", size: 32, color: Palette.primary)
            FitText(text: isTodaySelected ? "今天还没有任务" : "这一天没有安排",
                    font: .system(size: 15, weight: .bold), lines: 1)
            FitText(text: "去「我的计划」创建计划，或给今天的听单加几首音频",
                    font: .system(size: 12), color: Palette.textSub, lines: 2, alignment: .center)
            Button { showPlans = true } label: {
                FitText(text: "去创建计划", font: .system(size: 12, weight: .bold), color: .white, lines: 1)
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(Palette.primary)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, minHeight: 160)
        .padding()
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - 日历网格（周视图 / 月视图，可点选）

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
                    FitText(text: label, font: .system(size: 11, weight: .semibold),
                            color: Palette.textSub, lines: 1, alignment: .center)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 6) {
                ForEach(Array(dates.enumerated()), id: \.offset) { _, date in
                    if let date {
                        dayCell(date)
                    } else {
                        Color.clear.frame(height: 42)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    private func dayCell(_ date: Date) -> some View {
        let isToday = DateUtil.isSameDay(date, Date())
        let isSelected = DateUtil.isSameDay(date, selected)
        let key = DateUtil.key(date)
        let marker = mark(key)
        let day = Calendar.current.component(.day, from: date)

        return Button {
            selected = DateUtil.startOfDay(date)
            month = date
        } label: {
            VStack(spacing: 2) {
                ZStack {
                    if isSelected {
                        Circle().fill(isToday ? Palette.sun : Palette.primaryLight)
                    }
                    FitText(text: isToday ? "今" : "\(day)",
                            font: .system(size: 14, weight: isSelected || isToday ? .heavy : .semibold),
                            color: isSelected ? (isToday ? Palette.primaryDark : Palette.primaryDark) : Palette.text,
                            lines: 1, alignment: .center)
                }
                .frame(width: 32, height: 32)
                .overlay(
                    Circle().stroke(isSelected ? Palette.primary : Color.clear, lineWidth: 1.5)
                )
                Circle()
                    .fill(marker == .pending ? Palette.primary : (marker == .done ? Palette.mint : Color.clear))
                    .frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 单个计划的当天任务卡（纯文本行，音频条目不带图标）

struct TaskGroupCard: View {
    @EnvironmentObject var app: AppState
    let group: TaskGroup
    let dateKey: String
    let canCheck: Bool
    let onOpenPlan: () -> Void

    private var minutesText: String {
        let seconds = group.totalDuration
        if seconds <= 0 { return "—" }
        let minutes = Int(seconds / 60)
        return minutes > 0 ? "\(minutes) 分钟" : "\(Int(seconds)) 秒"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 头部
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: group.planName, font: .system(size: 15, weight: .heavy), lines: 1)
                    FitText(text: "第 \(group.dayIndex)/\(group.totalDays) 天 · \(group.modeName)\(group.isPaused ? " · 已暂停" : "")",
                            font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 4)
                Button {
                    Task { await app.playDay(startingAt: nil, date: DateUtil.date(fromKey: dateKey) ?? Date(),
                                             queueName: group.planName) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                        FitText(text: "播放", font: .system(size: 11, weight: .bold), color: .white, lines: 1)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Palette.primary)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                Button { onOpenPlan() } label: {
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.textSub)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // 统计
            HStack(spacing: 12) {
                statItem(symbol: "music.note", text: "\(group.audioCount) 首")
                statItem(symbol: "clock", text: minutesText)
                Spacer(minLength: 4)
                statItem(symbol: "checkmark.circle", text: "\(group.doneCount)/\(group.audioCount)")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)

            Divider().background(Palette.line).padding(.horizontal, 14)

            VStack(spacing: 0) {
                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                    itemRow(item, index: index)
                    if index != group.items.count - 1 {
                        Divider().background(Palette.line.opacity(0.6)).padding(.leading, 44)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 3)
    }

    private func statItem(symbol: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10))
            FitText(text: text, font: .system(size: 11, weight: .semibold), color: Palette.textSub, lines: 1)
        }
    }

    private func itemRow(_ item: TaskItemSnapshot, index: Int) -> some View {
        let done = item.status == .done
        let skipped = item.status == .skipped
        return HStack(spacing: 10) {
            // 序号（不是图标）
            FitText(text: "\(index + 1)", font: .system(size: 12, weight: .bold),
                    color: Palette.textSub, lines: 1, alignment: .center)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                FitText(text: item.title, font: .system(size: 13, weight: .semibold),
                        color: done || skipped ? Palette.textSub : Palette.text, lines: 1)
                HStack(spacing: 6) {
                    if item.isCarryOver {
                        tag("补听", Palette.purple)
                    }
                    tag(item.isNew ? "新学" : "复习\(item.stage)天", item.isNew ? Palette.mintDark : Palette.sky)
                    if item.duration > 0 {
                        FitText(text: DateUtil.timeString(item.duration), font: .system(size: 10),
                                color: Palette.textSub, lines: 1, monospaced: true)
                    }
                }
            }
            Spacer(minLength: 4)

            Button {
                app.toggleDone(dateKey: dateKey, planID: group.planID, trackID: item.trackID)
            } label: {
                Image(systemName: done ? "checkmark.circle.fill" : (skipped ? "minus.circle.fill" : "circle"))
                    .font(.system(size: 22))
                    .foregroundStyle(done ? Palette.mint : (skipped ? Palette.sun : Palette.line))
            }
            .buttonStyle(.plain)
            .disabled(!canCheck)
            .opacity(canCheck ? 1 : 0.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture {
            let queue = app.queueIDs(on: DateUtil.date(fromKey: dateKey) ?? Date())
            let trackID = item.trackID
            let name = group.planName
            Task { await app.play(trackID: trackID, queue: queue, queueName: name) }
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        FitText(text: text, font: .system(size: 9, weight: .bold), color: color, lines: 1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }
}
