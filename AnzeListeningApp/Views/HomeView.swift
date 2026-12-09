import SwiftUI
import SwiftData

struct HomeView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query private var settingsQuery: [Settings]
    @Query private var playlists: [Playlist]
    @Query private var plans: [Plan]
    @State private var showPlaylist = false
    @State private var calendarMonth = Date()

    private var isPad: Bool { sizeClass == .regular }
    private var settings: Settings? { settingsQuery.first }
    private var calendarMode: CalendarViewMode { settings?.calendarView ?? .week }

    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    calendarCard
                    entryRow
                    todayTasksSection
                }
                .padding(.horizontal, isPad ? 24 : 16)
                .padding(.top, 8)
                .padding(.bottom, 120) // 给悬浮播放条留空间
                .frame(maxWidth: Metrics.contentWidth(isPad: isPad))
                .frame(maxWidth: .infinity)
            }
        }
        .background(Palette.appBg.ignoresSafeArea())
    }

    // MARK: - 学习日历卡（参考图）
    private var calendarCard: some View {
        VStack(spacing: 0) {
            // 顶部标题栏
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(Palette.sunLight)
                    Image(systemName: "child.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(Palette.primary)
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 1) {
                    FitText(text: "安安的学习日历", font: .system(size: 16, weight: .heavy), lines: 1)
                    FitText(text: DateUtil.yearMonthText(calendarMonth),
                            font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 6)
                // 最近学习
                Button { app.selectedTab = .stats } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "clock.fill").font(.system(size: 17))
                        FitText(text: "最近学习", font: .system(size: 10), lines: 1)
                    }
                    .foregroundStyle(Palette.textSub)
                    .frame(width: 52)
                }
                .buttonStyle(.plain)
                // 设置
                Button { app.selectedTab = .settings } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "gearshape.fill").font(.system(size: 17))
                        FitText(text: "设置", font: .system(size: 10), lines: 1)
                    }
                    .foregroundStyle(Palette.textSub)
                    .frame(width: 40)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Divider().background(Palette.line)

            // 日历网格
            CalendarGridView(month: $calendarMonth, mode: calendarMode, hasTaskOn: { key in
                app.allTaskItems().contains { $0.dateKey == key && $0.status == .pending }
            })
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 12)

            // 打卡提示卡
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    FitText(text: "快去学习，完成今天打卡吧",
                            font: .system(size: 14, weight: .bold), color: Color(hex: "6B5B2E"), lines: 1)
                    FitText(text: "今天学习 \(todayDoneCount) 个内容 · 完成计划 \(donePlanCount) 个",
                            font: .system(size: 11), color: Color(hex: "8A7A4E"), lines: 1)
                }
                Spacer(minLength: 6)
                Button {
                    Task { await app.playToday() }
                } label: {
                    FitText(text: "去打卡›", font: .system(size: 12, weight: .bold), color: .white, lines: 1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Palette.purple)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .padding(.horizontal, 4)
        }
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color.black.opacity(0.06), radius: 10, x: 0, y: 4)
    }

    private var todayDoneCount: Int { app.todayTaskItems().filter { $0.status == .done }.count }
    private var donePlanCount: Int {
        let groups = app.todayTaskGroups()
        return groups.filter { $0.items.allSatisfy { $0.status == .done } }.count
    }

    // MARK: - 我的听单 / 我的计划 入口
    private var entryRow: some View {
        HStack(spacing: Metrics.gap) {
            entryCard(
                title: "我的听单",
                sub: playlists.isEmpty ? "点这里创建听单" : "\(playlists.count) 个听单",
                symbol: "music.note.list",
                tint: Palette.sky,
                bg: Palette.skyLight
            ) { showPlaylist = true }

            entryCard(
                title: "我的计划",
                sub: plans.isEmpty ? "点这里创建计划" : "\(plans.count) 个计划",
                symbol: "calendar.badge.clock",
                tint: Palette.primary,
                bg: Palette.primaryLight
            ) { app.selectedTab = .plan }
        }
        .sheet(isPresented: $showPlaylist) { PlaylistListView().environmentObject(app) }
    }

    private func entryCard(title: String, sub: String, symbol: String,
                           tint: Color, bg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconSlot(symbol: symbol, foreground: tint, background: bg, size: 18, slot: 40)
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: title, font: .system(size: 14, weight: .heavy), lines: 1)
                    FitText(text: sub, font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Palette.textSub)
            }
            .padding(14)
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 今天任务
    private var todayTasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: "今天任务", font: .system(size: 22, weight: .heavy), lines: 1)
                    FitText(text: "\(app.todayTaskGroups().count) 个计划 · \(app.todayTaskItems().filter { $0.status == .pending }.count) 个内容",
                            font: .system(size: 12), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 6)
                Button { app.completeAllTasks() } label: {
                    FitText(text: "全部磨耳朵", font: .system(size: 11, weight: .bold), color: Palette.primary)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Palette.primaryLight)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                Button { app.skipAllTasks() } label: {
                    FitText(text: "全部请假", font: .system(size: 11, weight: .bold), color: Palette.sun)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Palette.sunLight)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            let groups = app.todayTaskGroups()
            if groups.isEmpty {
                emptyTasks
            } else {
                ForEach(groups) { group in
                    TaskGroupCard(group: group)
                }
            }
        }
        .padding(.top, 4)
    }

    private var emptyTasks: some View {
        VStack(spacing: 10) {
            BareIcon(symbol: "sparkles", size: 34, color: Palette.primary)
            FitText(text: "今天还没有任务", font: .system(size: 15, weight: .bold))
            FitText(text: "去「我的计划」创建计划，今天的内容会自动出现在这里",
                    font: .system(size: 12), color: Palette.textSub, lines: 2, alignment: .center)
            Button { app.selectedTab = .plan } label: {
                FitText(text: "去创建计划", font: .system(size: 12, weight: .bold), color: .white)
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(Palette.primary)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
        .padding()
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - 日历网格（周视图 / 月视图）

struct CalendarGridView: View {
    @Binding var month: Date
    let mode: CalendarViewMode
    let hasTaskOn: (String) -> Bool

    private var weekdayLabels: [String] { ["日", "一", "二", "三", "四", "五", "六"] }

    private var dates: [Date?] {
        mode == .week ? DateUtil.weekDates(around: month).map { Optional($0) } : DateUtil.monthDates(around: month)
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(weekdayLabels, id: \.self) { label in
                    FitText(text: label, font: .system(size: 12, weight: .semibold),
                            color: Palette.textSub, lines: 1, alignment: .center)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 8) {
                ForEach(Array(dates.enumerated()), id: \.offset) { _, date in
                    if let date {
                        dayCell(date)
                    } else {
                        Color.clear.frame(height: 36)
                    }
                }
            }
        }
    }

    private func dayCell(_ date: Date) -> some View {
        let isToday = DateUtil.isSameDay(date, Date())
        let key = DateUtil.key(date)
        let hasTask = hasTaskOn(key)
        let day = Calendar.current.component(.day, from: date)
        return VStack(spacing: 3) {
            ZStack {
                if isToday {
                    Circle().fill(Palette.sun)
                }
                FitText(text: isToday ? "今" : "\(day)",
                        font: .system(size: 14, weight: isToday ? .heavy : .semibold),
                        color: isToday ? Palette.primaryDark : Palette.text,
                        lines: 1, alignment: .center)
            }
            .frame(width: 36, height: 36)
            Circle().fill(hasTask ? Palette.primary : Color.clear).frame(width: 4, height: 4)
        }
        .frame(height: 44)
    }
}

// MARK: - 单个计划今日任务卡

struct TaskGroupCard: View {
    @EnvironmentObject var app: AppState
    let group: TaskGroup

    private var totalText: String {
        let seconds = group.items.reduce(0) { $0 + (app.track(byID: $1.trackID)?.duration ?? 0) }
        return "\(Int(seconds / 60)) 分钟"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 计划头部
            HStack(spacing: 8) {
                Image(systemName: group.plan.mode == .ebbinghaus ? "brain.head.profile" : "leaf.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 1) {
                    FitText(text: group.plan.name, font: .system(size: 15, weight: .heavy), color: .white, lines: 1)
                    FitText(text: "第 \(PlanEngine.currentDayIndex(plan: group.plan))/\(max(group.plan.totalDays, 1)) 天 · \(group.plan.mode.displayName)",
                            font: .system(size: 10), color: .white.opacity(0.9), lines: 1)
                }
                Spacer(minLength: 4)
                Button { app.selectedTab = .plan } label: {
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }

            // 统计条：音频数量 + 听力时间
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Image(systemName: "music.note").font(.system(size: 11))
                    FitText(text: "\(group.audioCount) 首", font: .system(size: 11, weight: .bold), color: .white, lines: 1)
                }
                HStack(spacing: 4) {
                    Image(systemName: "clock").font(.system(size: 11))
                    FitText(text: totalText, font: .system(size: 11, weight: .bold), color: .white, lines: 1)
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                    FitText(text: "\(group.doneCount)/\(group.audioCount)", font: .system(size: 11, weight: .bold), color: .white, lines: 1)
                }
            }

            // 今日音频横向列表
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(group.items) { item in
                        taskTrackTile(item)
                    }
                }
            }
        }
        .padding(14)
        .background(
            LinearGradient(colors: [Color(hex: "FFD9A8"), Color(hex: "FF9E7A"), Color(hex: "FF7A5C")],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.07), radius: 10, x: 0, y: 4)
    }

    private func taskTrackTile(_ item: DailyTaskItem) -> some View {
        let track = app.track(byID: item.trackID)
        let done = item.status == .done
        let skip = item.status == .skipped
        return VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [Palette.mintLight, Palette.skyLight],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 104, height: 92)
                Image(systemName: "book.closed.fill").font(.system(size: 30))
                    .foregroundStyle(Palette.primary.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if done || skip {
                    ZStack {
                        Circle().fill(done ? Palette.mint : Palette.sun)
                        Image(systemName: done ? "checkmark" : "minus")
                            .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    }
                    .frame(width: 24, height: 24)
                    .padding(6)
                }
                if item.isCarryOver {
                    FitText(text: "补", font: .system(size: 9, weight: .bold), color: .white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Palette.purple)
                        .clipShape(Capsule())
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .topTrailing)
                }
            }
            FitText(text: track?.title ?? "音频", font: .system(size: 11, weight: .bold), color: .white, lines: 2)
            HStack(spacing: 3) {
                if item.isNew {
                    FitText(text: "新听", font: .system(size: 9, weight: .bold), color: .white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.25)).clipShape(Capsule())
                } else {
                    FitText(text: "复习\(item.stage)天", font: .system(size: 9, weight: .bold), color: .white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.25)).clipShape(Capsule())
                }
                Button {
                    if let track { Task { await app.play(track: track, queue: app.todayQueue(), queueName: group.plan.name) } }
                } label: {
                    Image(systemName: "play.circle.fill").font(.system(size: 16)).foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 104)
    }
}
