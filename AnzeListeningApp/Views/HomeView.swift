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
    /// 点任务卡进入「我的计划」时要定位到的那一个
    @State private var focusPlanID: UUID?

    private var isPad: Bool { sizeClass == .regular }
    private var settings: Settings? { settingsQuery.first }
    private var calendarMode: CalendarViewMode { settings?.calendarView ?? .week }
    private var isTodaySelected: Bool { DateUtil.isSameDay(selectedDay, Date()) }
    private var canCheckSelected: Bool { DateUtil.key(selectedDay) <= DateUtil.key(Date()) }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    heroHeader
                    calendarCard
                    checkInRow
                    entryRow
                    dayTasksSection
                }
                .padding(.horizontal, isPad ? 24 : 18)
                // 整体往下移：原来内容贴着状态栏，视觉上"顶"在一起
                .padding(.top, 26)
                .padding(.bottom, 100)
                .frame(maxWidth: Metrics.contentWidth(isPad: isPad))
                .frame(maxWidth: .infinity)
            }
            // 卡通背景：与顶部封面占位呼应（同一套配色、同样的圆头山丘与云朵）
            .background(alignment: .top) { HomeBackdrop() }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showPlaylist) { PlaylistListView().environmentObject(app) }
            .navigationDestination(isPresented: $showPlans) {
                PlanView(focusPlanID: focusPlanID).environmentObject(app)
            }
            .navigationDestination(isPresented: $showStats) { StatsView().environmentObject(app) }
            .navigationDestination(isPresented: $showSettings) { SettingsView().environmentObject(app) }
        }
    }

    // MARK: - 顶部：封面占位 + 标题 + 工具

    private var heroHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            CoverSlotView()

            VStack(alignment: .leading, spacing: 3) {
                FitText(text: "安安的学习日历", font: .system(size: 18, weight: .heavy), lines: 1)
                FitText(text: DateUtil.yearMonthText(month),
                        font: .system(size: 11, weight: .medium), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)

            heroToolButton(title: "最近学习", symbol: "clock.fill") { showStats = true }
            heroToolButton(title: "设置", symbol: "gearshape.fill") { showSettings = true }
        }
    }

    private func heroToolButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                FitText(text: title, font: .system(size: 9.5, weight: .medium), lines: 1)
            }
            .foregroundStyle(Palette.textSub)
            .frame(width: 46, height: 50)
            .background(Palette.surface.opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(Palette.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - 学习日历卡

    private var calendarCard: some View {
        VStack(spacing: 0) {
            // 月份 / 周切换
            HStack(spacing: 8) {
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
                    FitText(text: "回今天", font: .system(size: 11, weight: .bold), color: .white, lines: 1)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Palette.primary)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 6)

            CalendarGridView(month: $month, mode: calendarMode, selected: $selectedDay,
                             mark: { app.dayMark($0) })
                .padding(.bottom, 12)
        }
        // 取消边框、去掉阴影：原来那层"深色描边感"就是阴影造成的
        .cardSurface(shadow: false)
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

    // MARK: - 打卡提示（无背景色）

    private var checkInRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: isTodaySelected ? "完成今天的打卡吧" : "\(DateUtil.friendlyDate(selectedDay))的学习记录",
                        font: .system(size: 13.5, weight: .heavy), lines: 1)
                FitText(text: "已听 \(selectedDoneCount) 个 · 待听 \(selectedPendingCount) 个",
                        font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)
            Button {
                Task { await app.playDay(startingAt: nil, date: selectedDay,
                                         queueName: isTodaySelected ? "今日任务" : DateUtil.friendlyDate(selectedDay) + "任务") }
            } label: {
                FitText(text: selectedQueueCount > 0 ? "开始听" : "暂无音频",
                        font: .system(size: 12, weight: .bold), color: .white, lines: 1)
                    .padding(.horizontal, 15).padding(.vertical, 8)
                    .background(selectedQueueCount > 0 ? Palette.primary : Palette.textSub)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(selectedQueueCount == 0)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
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
            .cardSurface(radius: 18, shadow: false)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 当天任务

    private var dayTasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: isTodaySelected ? "今天任务" : "\(DateUtil.friendlyDate(selectedDay))任务",
                        font: .system(size: 21, weight: .heavy), lines: 1)
                FitText(text: "\(selectedGroups.count) 个计划 · \(selectedPendingCount) 个待听",
                        font: .system(size: 12), color: Palette.textSub, lines: 1)
            }

            if !canCheckSelected {
                HStack(spacing: 6) {
                    Image(systemName: "clock.badge.exclamationmark").font(.system(size: 11))
                    FitText(text: "这一天还没到，只能查看安排，不能打卡", font: .system(size: 11),
                            color: Palette.textSub, lines: 1)
                }
                .foregroundStyle(Palette.textSub)
            }

            if selectedGroups.isEmpty {
                emptyTasks
            } else {
                ForEach(selectedGroups) { group in
                    TaskGroupCard(group: group, dateKey: DateUtil.key(selectedDay),
                                  canCheck: canCheckSelected,
                                  onOpenPlan: {
                                      focusPlanID = group.planID
                                      showPlans = true
                                  })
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
        .cardSurface(radius: 20, shadow: false)
    }
}

// MARK: - 顶部封面占位
//
// 没有图片资源：用渐变 + 表情 + 圆弧山丘拼一个"卡通封面"，
// 既是封面位（以后换成绘本封面图即可），又能和背景的云朵山丘对上色。

struct CoverSlotView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(LinearGradient(colors: [Palette.sunLight, Palette.mintLight],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))

            // 后景小山坡
            VStack {
                Spacer(minLength: 0)
                Ellipse()
                    .fill(Palette.mint.opacity(0.35))
                    .frame(height: 26)
                    .offset(y: 10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

            // 小太阳
            Circle()
                .fill(Palette.sun.opacity(0.85))
                .frame(width: 14, height: 14)
                .offset(x: 19, y: -18)

            // 主体形象（系统表情，随系统字体渲染，不需要资源文件）
            Text("🐻")
                .font(.system(size: 30))
                .offset(y: -1)
        }
        .frame(width: 66, height: 66)
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Palette.hairline, lineWidth: 1)
        )
        .shadow(color: Palette.shadow.opacity(0.07), radius: 8, x: 0, y: 4)
        .accessibilityHidden(true)
    }
}

// MARK: - 卡通背景
//
// 一段柔光 + 两朵云 + 底部圆头山丘，全部用形状叠出来（矢量、深浅色都自适应）。
// 透明度压得很低，保证正文可读性优先。

struct HomeBackdrop: View {
    var body: some View {
        ZStack(alignment: .top) {
            Palette.appBg.ignoresSafeArea()

            // 顶部柔光（与封面占位的黄绿渐变同源）
            RadialGradient(colors: [Palette.sunLight.opacity(0.9), Palette.sunLight.opacity(0)],
                           center: .topLeading, startRadius: 10, endRadius: 340)
                .frame(height: 360)
                .offset(y: -60)

            RadialGradient(colors: [Palette.mintLight.opacity(0.85), Palette.mintLight.opacity(0)],
                           center: .topTrailing, startRadius: 10, endRadius: 300)
                .frame(height: 340)
                .offset(y: -80)

            // 云朵
            HStack(spacing: 18) {
                cloud(width: 54, height: 20)
                Spacer()
                cloud(width: 40, height: 16)
            }
            .padding(.horizontal, 26)
            .offset(y: 74)

            // 底部山丘
            VStack {
                Spacer(minLength: 0)
                Ellipse()
                    .fill(Palette.mint.opacity(0.10))
                    .frame(height: 240)
                    .offset(y: 120)
                Ellipse()
                    .fill(Palette.sky.opacity(0.08))
                    .frame(height: 190)
                    .offset(y: 40)
            }
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func cloud(width: CGFloat, height: CGFloat) -> some View {
        Capsule()
            .fill(Palette.surface.opacity(0.75))
            .frame(width: width, height: height)
            .blur(radius: 0.5)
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
                            color: isSelected ? Palette.primaryDark : Palette.text,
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
            // 头部：整卡可点 → 计划详情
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
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                        FitText(text: "播放", font: .system(size: 11, weight: .bold), color: .white, lines: 1)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Palette.primary)
                    .clipShape(Capsule())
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
            .padding(.bottom, 8)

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
        .cardSurface(radius: 20)
        // 点卡片任意空白处进计划详情；行内的"播放/打卡"按钮优先级更高，不会被这里抢走
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture { onOpenPlan() }
    }

    private func statItem(symbol: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10))
            FitText(text: text, font: .system(size: 11, weight: .semibold), color: Palette.textSub, lines: 1)
        }
        .foregroundStyle(Palette.textSub)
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
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }
}
