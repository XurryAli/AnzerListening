import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct PlanView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    // 仅用于数据变化时触发重绘；渲染一律走 app.planSummaries() 的纯值快照
    @Query private var plans: [Plan]
    @State private var showPlanEditor = false
    @State private var editingPlanID: UUID?
    /// 从首页任务卡进来时，直接定位到这个计划的卡片（首页"点卡片看详情"）
    var focusPlanID: UUID? = nil

    private var summaries: [PlanSummary] { app.planSummaries() }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    header
                    if summaries.isEmpty {
                        emptyState
                    } else {
                        ForEach(summaries) { summary in
                            PlanCardView(summary: summary) {
                                editingPlanID = summary.id
                                showPlanEditor = true
                            }
                            .id(summary.id)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
            }
            .onAppear {
                guard let focusPlanID else { return }
                // 等一帧再滚，否则卡片还没布局完，scrollTo 会落空
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(focusPlanID, anchor: .top)
                    }
                }
            }
        }
        .appBackdrop()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showPlanEditor) {
            PlanWizardView(editingID: editingPlanID).environmentObject(app)
                .onDisappear { editingPlanID = nil }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: "我的计划", font: .system(size: 23, weight: .heavy))
                FitText(text: "可建多个计划，今天的内容会自动汇总到首页",
                        font: .system(size: 12), color: Palette.textSub)
            }
            Spacer(minLength: 8)
            Button {
                editingPlanID = nil
                showPlanEditor = true
            } label: {
                // 无底板，只有主题色的「+」，与页面其他文字同级
                Image(systemName: "plus")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Palette.primary)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("创建计划")
        }
        .padding(.top, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            BareIcon(symbol: "calendar.badge.plus", size: 42, color: Palette.primary)
            FitText(text: "还没有熏听计划", font: .system(size: 18, weight: .heavy), lines: 1)
            FitText(text: "创建计划 → 选音乐 → 手动编排或艾宾浩斯 → 完成。完成后今天的内容会自动出现在首页。",
                    font: .system(size: 13), color: Palette.textSub, lines: 4, alignment: .center)
            PrimaryButton(title: "创建计划", symbol: "plus.circle.fill") {
                editingPlanID = nil
                showPlanEditor = true
            }
            .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, minHeight: 300)
        .padding()
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

// MARK: - 单个计划卡片

struct PlanCardView: View {
    @EnvironmentObject var app: AppState
    @Query private var allTracks: [Track]
    /// 正在被长按拖动的那一条「今天要听」
    @State private var draggingEntryID: String?

    let summary: PlanSummary
    var onEdit: () -> Void

    @State private var showAllDays = false
    @State private var showTracks = false
    @State private var showTrackPicker = false
    @State private var confirmDelete = false

    private var isEbbinghaus: Bool { summary.mode == .ebbinghaus }
    private var today: Date { DateUtil.startOfDay(Date()) }
    private var todaySnapshot: PlanDaySnapshot? {
        let key = DateUtil.key(today)
        return summary.days.first { DateUtil.key($0.date) == key }
    }
    private var todayIndex: Int {
        PlanEngine.dayIndex(startDate: summary.startDate, totalDays: summary.totalDays,
                            endRule: summary.endRule,
                            isEbbinghaus: summary.mode == .ebbinghaus)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            statsRow
            todayBlock
            daysBlock
            tracksBlock
            footer
        }
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color.black.opacity(0.06), radius: 10, x: 0, y: 4)
        .sheet(isPresented: $showTrackPicker) { trackPickerSheet }
        .alert("删除这个计划？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { app.deletePlan(planID: summary.id) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("「\(summary.name)」的排期和打卡记录会一起删除，音频本身不受影响。")
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isEbbinghaus ? Palette.purpleLight : Palette.primaryLight)
                Image(systemName: isEbbinghaus ? "brain.head.profile" : "leaf.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(isEbbinghaus ? Palette.purple : Palette.primary)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                FitText(text: summary.name, font: .system(size: 17, weight: .heavy), lines: 1)
                HStack(spacing: 6) {
                    pill(summary.mode.displayName,
                         isEbbinghaus ? Palette.purple : Palette.primary,
                         isEbbinghaus ? Palette.purpleLight : Palette.primaryLight)
                    if summary.isPaused {
                        pill("已暂停", Palette.textSub, Palette.field)
                    }
                    FitText(text: "第 \(todayIndex)/\(summary.totalDays) 天",
                            font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
            }
            Spacer(minLength: 4)
            Button(action: onEdit) {
                // 图标与计划名同色（Palette.text），不再压一层浅色底
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑计划")
        }
        .padding(14)
    }

    private var statsRow: some View {
        HStack(spacing: 14) {
            Label("\(summary.trackCount) 首", systemImage: "music.note")
            Label("\(summary.totalMinutes) 分钟", systemImage: "clock")
            if isEbbinghaus {
                Label("每天新学 \(summary.newPerDay) 首", systemImage: "book")
            } else {
                Label("共 \(summary.totalDays) 天", systemImage: "calendar")
            }
            Spacer(minLength: 0)
            Button { showTrackPicker = true } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus.circle.fill").font(.system(size: 11, weight: .bold))
                    FitText(text: "加音乐", font: .system(size: 11, weight: .bold), color: Palette.primary, lines: 1)
                }
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Palette.textSub)
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    // MARK: 今日安排

    private var todayBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sun.max.fill").font(.system(size: 11)).foregroundStyle(Palette.sun)
                FitText(text: "今天要听", font: .system(size: 12, weight: .bold), lines: 1)
                if let snap = todaySnapshot {
                    FitText(text: "新学 \(snap.newCount) · 复习 \(snap.reviewCount)",
                            font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 4)
                if let snap = todaySnapshot, !snap.entries.isEmpty {
                    Button {
                        Task { await app.playDay(startingAt: nil, date: today, queueName: summary.name) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Palette.primary)
                            FitText(text: "播放", font: .system(size: 11.5, weight: .bold),
                                    color: Palette.primary, lines: 1)
                        }
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if let snap = todaySnapshot, !snap.entries.isEmpty {
                ForEach(snap.entries) { entry in
                    todayRow(entry)
                        .opacity(draggingEntryID == entry.id ? 0.55 : 1)
                        // 长按（onDrag 天然是长按启动）即可拖动排序
                        .onDrag {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            draggingEntryID = entry.id
                            return NSItemProvider(object: entry.id as NSString)
                        }
                        .onDrop(of: [UTType.text], delegate: TodayEntryDropDelegate(
                            targetID: entry.id,
                            draggingID: $draggingEntryID,
                            move: { source, target in
                                guard let snap = todaySnapshot,
                                      let from = snap.entries.firstIndex(where: { $0.id == source }),
                                      let to = snap.entries.firstIndex(where: { $0.id == target }),
                                      from != to else { return }
                                app.moveTodayTasks(planID: summary.id, from: from, to: to)
                            }
                        ))
                }
                if snap.entries.count > 1 {
                    FitText(text: "长按任意一条可拖动调整播放顺序",
                            font: .system(size: 10), color: Palette.textSub.opacity(0.75), lines: 1)
                        .padding(.top, 2)
                }
            } else {
                FitText(text: summary.isPaused ? "计划已暂停，恢复后今天的内容会重新出现" : "今天没有安排内容",
                        font: .system(size: 12), color: Palette.textSub, lines: 2)
                    .padding(.vertical, 6)
            }
        }
        .padding(12)
        .background(Palette.field)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 14)
    }

    private func todayRow(_ entry: PlanEntrySnapshot) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(entry.status == .done ? Palette.mint : (entry.status == .skipped ? Palette.sun : Palette.line))
                .frame(width: 7, height: 7)
            FitText(text: entry.title, font: .system(size: 12, weight: .semibold),
                    color: entry.status == .pending ? Palette.text : Palette.textSub, lines: 1)
            tag(entry.isNew ? "新学" : "复习\(entry.stage)天",
                entry.isNew ? Palette.mintDark : Palette.sky)
            Spacer(minLength: 4)
            FitText(text: entry.status == .done ? "已完成" : (entry.status == .skipped ? "已请假" : ""),
                    font: .system(size: 10), color: Palette.textSub, lines: 1)
        }
        .padding(.vertical, 3)
    }

    // MARK: 全部安排（艾宾浩斯按天分组）

    private var daysBlock: some View {
        let days = visibleDayList()
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showAllDays.toggle() }
            } label: {
                HStack(spacing: 6) {
                    FitText(text: isEbbinghaus ? "复习安排" : "每日编排",
                            font: .system(size: 12, weight: .bold), lines: 1)
                    FitText(text: "共 \(summary.days.count) 天", font: .system(size: 11),
                            color: Palette.textSub, lines: 1)
                    Spacer(minLength: 4)
                    Image(systemName: showAllDays ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.textSub)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack(spacing: 0) {
                ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                    dayRow(day)
                    // 分割线只在行间，且压到很淡：整块没有底色后，
                    // 太实的分割线会变成一排"格子"
                    if index < days.count - 1 {
                        Divider()
                            .background(Palette.line.opacity(0.45))
                            .padding(.leading, 14)
                    }
                }
            }
            .padding(.horizontal, 14)

            if summary.days.count > 5 {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showAllDays.toggle() }
                } label: {
                    FitText(text: showAllDays ? "收起" : "展开全部 \(summary.days.count) 天",
                            font: .system(size: 11, weight: .bold), color: Palette.primary, lines: 1, alignment: .center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 8)
    }

    /// 兼容 ForEach 的小包装：避免在 ViewBuilder 里写条件数组
    private func visibleDayList() -> [PlanDaySnapshot] {
        showAllDays ? summary.days : Array(summary.days.prefix(5))
    }

    private func dayRow(_ day: PlanDaySnapshot) -> some View {
        let isToday = DateUtil.isSameDay(day.date, today)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    FitText(text: "第\(day.dayIndex)天", font: .system(size: 12, weight: .heavy),
                            color: isToday ? Palette.primary : Palette.text, lines: 1)
                    if isToday {
                        pill("今天", Palette.primary, Palette.primaryLight)
                    }
                }
                FitText(text: DateUtil.friendlyDate(day.date), font: .system(size: 10),
                        color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)
            if isEbbinghaus {
                FitText(text: "新学 \(day.newCount) · 复习 \(day.reviewCount)",
                        font: .system(size: 11), color: Palette.textSub, lines: 1)
            } else {
                FitText(text: "\(day.entries.count) 首", font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            FitText(text: "\(day.pendingCount)", font: .system(size: 11, weight: .bold),
                    color: day.pendingCount == 0 ? Palette.mint : Palette.textSub, lines: 1, monospaced: true)
                .frame(width: 22)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: 音频列表

    private var tracksBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showTracks.toggle() }
            } label: {
                HStack(spacing: 6) {
                    FitText(text: "音频列表", font: .system(size: 12, weight: .bold), lines: 1)
                    FitText(text: "\(summary.trackCount) 首", font: .system(size: 11),
                            color: Palette.textSub, lines: 1)
                    Spacer(minLength: 4)
                    Image(systemName: showTracks ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.textSub)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showTracks {
                if summary.tracks.isEmpty {
                    FitText(text: "还没有音乐，点上方「加音乐」添加",
                            font: .system(size: 12), color: Palette.textSub, lines: 1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(summary.tracks.enumerated()), id: \.element.id) { index, track in
                            trackRow(index: index, track: track)
                            if index != summary.tracks.count - 1 {
                                Divider().background(Palette.line.opacity(0.45)).padding(.leading, 40)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
        .padding(.top, 4)
    }

    private func trackRow(index: Int, track: PlanTrackSnapshot) -> some View {
        HStack(spacing: 8) {
            FitText(text: "\(index + 1)", font: .system(size: 11, weight: .bold),
                    color: Palette.textSub, lines: 1, alignment: .center)
                .frame(width: 18)
            FitText(text: track.title, font: .system(size: 12, weight: .semibold), lines: 1)
            if track.isDownloaded {
                tag("已下载", Palette.mintDark)
            }
            Spacer(minLength: 4)
            FitText(text: DateUtil.timeString(track.duration), font: .system(size: 10),
                    color: Palette.textSub, lines: 1, monospaced: true)
            Button { app.moveInPlan(planID: summary.id, trackID: track.id, direction: -1) } label: {
                Image(systemName: "chevron.up").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(index == 0 ? Palette.line : Palette.textSub)
                    .frame(width: 24, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(index == 0)
            Button { app.moveInPlan(planID: summary.id, trackID: track.id, direction: 1) } label: {
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(index == summary.tracks.count - 1 ? Palette.line : Palette.textSub)
                    .frame(width: 24, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(index == summary.tracks.count - 1)
            Button { app.removeFromPlan(planID: summary.id, trackID: track.id) } label: {
                Image(systemName: "minus.circle.fill").font(.system(size: 16))
                    .foregroundStyle(Palette.primary.opacity(0.8))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    // MARK: 底部

    private var footer: some View {
        HStack(spacing: 10) {
            Button { app.togglePlanPaused(planID: summary.id) } label: {
                FitText(text: summary.isPaused ? "恢复计划" : "暂停计划",
                        font: .system(size: 12, weight: .bold), color: Palette.text, lines: 1, alignment: .center)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Palette.field)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            Button { confirmDelete = true } label: {
                FitText(text: "删除计划", font: .system(size: 12, weight: .bold), color: Color.red.opacity(0.85), lines: 1, alignment: .center)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Color.red.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
    }

    // MARK: 加音乐

    private var trackPickerSheet: some View {
        NavigationStack {
            List {
                if allTracks.isEmpty {
                    FitText(text: "资源库还没有音频，先去资源页导入吧",
                            font: .system(size: 13), color: Palette.textSub, lines: 2)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    ForEach(allTracks) { track in
                        Button {
                            if summary.tracks.contains(where: { $0.id == track.id }) {
                                app.removeFromPlan(planID: summary.id, trackID: track.id)
                            } else {
                                app.addToPlan(planID: summary.id, trackIDs: [track.id])
                            }
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    FitText(text: track.title, font: .system(size: 14, weight: .semibold), lines: 1)
                                    FitText(text: track.album ?? "音频", font: .system(size: 11), color: Palette.textSub, lines: 1)
                                }
                                Spacer()
                                Image(systemName: summary.tracks.contains(where: { $0.id == track.id }) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(summary.tracks.contains(where: { $0.id == track.id }) ? Palette.primary : Palette.textSub)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("给「\(summary.name)」加音乐")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { showTrackPicker = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func pill(_ text: String, _ fg: Color, _ bg: Color) -> some View {
        FitText(text: text, font: .system(size: 9, weight: .bold), color: fg, lines: 1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(bg)
            .clipShape(Capsule())
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        FitText(text: text, font: .system(size: 9, weight: .bold), color: color, lines: 1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }
}


// MARK: - 「今天要听」拖动排序
//
// 这块列表在自绘卡片 + ScrollView 里，没有 List 的编辑态可用，
// 所以走 `onDrag` / `onDrop`：系统本来就是"长按拿起"，正好对上"长按排序"的手感。
// 松手时落在哪一条上，就插到那一条的位置 —— 比"上下各挪一格"更好对准。

struct TodayEntryDropDelegate: DropDelegate {
    let targetID: String
    @Binding var draggingID: String?
    let move: (String, String) -> Void

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { draggingID = nil }
        guard let source = draggingID, source != targetID else { return false }
        move(source, targetID)
        return true
    }
}
