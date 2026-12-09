import SwiftUI
import SwiftData

struct PlanView: View {
    @EnvironmentObject var app: AppState
    @Query private var plans: [Plan]
    @Query private var items: [EbbinghausItem]
    @State private var showPlanEditor = false
    @State private var editingPlan: Plan?
    @State private var selectedTrackID: UUID?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                header
                if plans.isEmpty {
                    emptyState
                } else {
                    ForEach(plans) { plan in
                        PlanCard(plan: plan, editingPlan: $editingPlan, showPlanEditor: $showPlanEditor)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 100)
        }
        .background(Palette.appBg.ignoresSafeArea())
        .sheet(isPresented: $showPlanEditor) {
            PlanWizardView(editing: editingPlan).environmentObject(app)
                .onDisappear { editingPlan = nil }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: "我的计划", font: .system(size: 24, weight: .heavy))
                FitText(text: "建立多个计划，今日任务自动汇总到首页", font: .system(size: 12), color: Palette.textSub)
            }
            Spacer(minLength: 8)
            Button {
                editingPlan = nil
                showPlanEditor = true
            } label: {
                IconSlot(symbol: "plus", foreground: .white,
                         background: Palette.primary, size: 18, slot: 38)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("创建计划")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            BareIcon(symbol: "calendar.badge.plus", size: 42, color: Palette.primary)
            FitText(text: "还没有熏听计划", font: .system(size: 18, weight: .heavy))
            FitText(text: "创建计划 → 选音乐 → 手动编排或艾宾浩斯 → 完成。完成后今天的任务会自动出现在首页。",
                    font: .system(size: 13), color: Palette.textSub, alignment: .center, lines: 4)
            PrimaryButton(title: "创建计划", symbol: "plus.circle.fill") {
                editingPlan = nil
                showPlanEditor = true
            }
            .padding(.horizontal, 50)
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 280)
    }
}

// MARK: - 单个计划卡片

struct PlanCard: View {
    @EnvironmentObject var app: AppState
    @Query private var allTracks: [Track]
    let plan: Plan
    @Binding var editingPlan: Plan?
    @Binding var showPlanEditor: Bool
    @State private var showTrackPicker = false
    @State private var showTimelineTrack: UUID?

    private var tracks: [Track] { app.planTracks(plan) }
    private var isNew: Bool { plan.mode == .ebbinghaus }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 头部
            HStack(spacing: 8) {
                Image(systemName: plan.isPaused ? "pause.circle.fill"
                      : (plan.mode == .ebbinghaus ? "brain.head.profile" : "leaf.fill"))
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 1) {
                    FitText(text: plan.name, font: .system(size: 17, weight: .heavy), color: .white, lines: 1)
                    FitText(text: plan.isPaused ? "已暂停"
                            : "第 \(PlanEngine.currentDayIndex(plan: plan))/\(max(plan.totalDays, 1)) 天 · \(plan.mode.displayName)",
                            font: .system(size: 11), color: .white.opacity(0.9), lines: 1)
                }
                Spacer(minLength: 4)
                Button { editingPlan = plan; showPlanEditor = true } label: {
                    Image(systemName: "square.and.pencil").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }

            // 统计 + 操作
            HStack(spacing: 10) {
                Label("\(tracks.count) 首", systemImage: "music.note")
                Label("\(Int(tracks.reduce(0) { $0 + $1.duration } / 60)) 分钟", systemImage: "clock")
                Spacer(minLength: 4)
                Button { showTrackPicker = true } label: {
                    Label("加音乐", systemImage: "plus.circle.fill").font(.system(size: 12, weight: .bold))
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)

            // 曲目列表（可增删、排序）
            if tracks.isEmpty {
                FitText(text: "还没有音乐，点「加音乐」添加",
                        font: .system(size: 12), color: .white.opacity(0.85))
                    .frame(maxWidth: .infinity, minHeight: 40)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(index: index, track: track)
                    }
                }
                .padding(10)
                .background(Color.white.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            // 底部：暂停 / 删除
            HStack(spacing: 10) {
                Button { app.togglePlanPaused(plan) } label: {
                    FitText(text: plan.isPaused ? "恢复计划" : "暂停计划",
                            font: .system(size: 12, weight: .bold), color: .white, alignment: .center)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(.white.opacity(0.22))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                Button { app.deletePlan(plan) } label: {
                    FitText(text: "删除计划", font: .system(size: 12, weight: .bold), color: .white, alignment: .center)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(Color.red.opacity(0.35))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(15)
        .background(
            LinearGradient(colors: plan.mode == .ebbinghaus
                           ? [Color(hex: "B8A5F0"), Color(hex: "8B7BEA")]
                           : [Color(hex: "FFD9A8"), Color(hex: "FF7A5C")],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.07), radius: 10, x: 0, y: 4)
        .sheet(isPresented: $showTrackPicker) { trackPickerSheet }
        .sheet(isPresented: Binding(
            get: { showTimelineTrack != nil },
            set: { if !$0 { showTimelineTrack = nil } }
        )) {
            if let tid = showTimelineTrack { TimelineSheet(trackID: tid).environmentObject(app) }
        }
    }

    private func trackRow(index: Int, track: Track) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "music.note").font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
            VStack(alignment: .leading, spacing: 1) {
                FitText(text: track.title, font: .system(size: 12, weight: .semibold), color: .white, lines: 1)
                FitText(text: DateUtil.timeString(track.duration), font: .system(size: 10), color: .white.opacity(0.8), lines: 1)
            }
            Spacer(minLength: 4)
            Button { app.moveInPlan(plan, trackID: track.id, direction: -1) } label: {
                Image(systemName: "chevron.up").font(.system(size: 12)).foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(index == 0)
            Button { app.moveInPlan(plan, trackID: track.id, direction: 1) } label: {
                Image(systemName: "chevron.down").font(.system(size: 12)).foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(index == tracks.count - 1)
            Button { showTimelineTrack = track.id } label: {
                Image(systemName: "calendar").font(.system(size: 12)).foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            Button { app.removeFromPlan(plan, trackID: track.id) } label: {
                Image(systemName: "minus.circle.fill").font(.system(size: 16)).foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 5)
    }

    private var trackPickerSheet: some View {
        NavigationStack {
            List {
                if allTracks.isEmpty {
                    FitText(text: "资源库还没有音频，先去资源页导入吧",
                            font: .system(size: 13), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    ForEach(allTracks) { track in
                        Button {
                            if plan.trackIDs.contains(track.id) {
                                app.removeFromPlan(plan, trackID: track.id)
                            } else {
                                app.addToPlan(plan, trackIDs: [track.id])
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "music.note").foregroundStyle(Palette.mintDark)
                                VStack(alignment: .leading, spacing: 2) {
                                    FitText(text: track.title, font: .system(size: 14, weight: .semibold), lines: 1)
                                    FitText(text: track.album ?? "音频", font: .system(size: 11), color: Palette.textSub)
                                }
                                Spacer()
                                Image(systemName: plan.trackIDs.contains(track.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(plan.trackIDs.contains(track.id) ? Palette.primary : Palette.textSub)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("给「\(plan.name)」加音乐")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { showTrackPicker = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 单曲复习时间轴 Sheet

private struct TimelineSheet: View {
    @EnvironmentObject var app: AppState
    let trackID: UUID
    @Environment(\.dismiss) private var dismiss
    @Query private var allItems: [EbbinghausItem]
    @Query private var allTracks: [Track]

    private var track: Track? { allTracks.first(where: { $0.id == trackID }) }
    private var trackItems: [EbbinghausItem] {
        allItems.filter { $0.trackID == trackID }.sorted { $0.stageRaw < $1.stageRaw }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: track?.title ?? "音频", font: .system(size: 20, weight: .heavy), lines: 1)
                    FitText(text: "艾宾浩斯复习路线", font: .system(size: 12), color: Palette.textSub)
                }
                Spacer()
                Button { dismiss() } label: {
                    BareIcon(symbol: "xmark.circle.fill", size: 22, color: Palette.textSub)
                }
            }
            if trackItems.isEmpty {
                FitText(text: "这首音频还没有艾宾浩斯排期", font: .system(size: 14), color: Palette.textSub)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(trackItems.enumerated()), id: \.element.id) { idx, item in
                        timelineRow(item: item, isLast: idx == trackItems.count - 1)
                    }
                }
                .padding(14)
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                HStack(spacing: 10) {
                    Button { app.markEbbinghausDone(trackID: trackID); dismiss() } label: {
                        FitText(text: "听完打勾", font: .system(size: 13, weight: .bold), color: .white, alignment: .center)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Palette.mint)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    Button { app.markEbbinghausMastered(trackID: trackID); dismiss() } label: {
                        FitText(text: "已掌握", font: .system(size: 13, weight: .bold), color: Palette.purple, alignment: .center)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Palette.purpleLight)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(20)
        .presentationDetents([.medium, .large])
    }

    private func timelineRow(item: EbbinghausItem, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                ZStack {
                    Circle().fill(nodeColor(item)).frame(width: 26, height: 26)
                    Image(systemName: nodeSymbol(item)).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                }
                if !isLast { Rectangle().fill(Palette.line).frame(width: 2, height: 34) }
            }
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: item.stage.label, font: .system(size: 14, weight: .bold))
                FitText(text: DateUtil.friendlyDate(item.dueDate) + " · " + statusText(item),
                        font: .system(size: 12), color: Palette.textSub)
            }
            Spacer(minLength: 4)
        }
    }

    private func nodeColor(_ item: EbbinghausItem) -> Color {
        switch item.status {
        case .done: return Palette.mint
        case .mastered: return Palette.sun
        case .skipped: return Palette.textSub
        case .pending: return Palette.primary
        }
    }
    private func nodeSymbol(_ item: EbbinghausItem) -> String {
        switch item.status {
        case .done: return "checkmark"
        case .mastered: return "star.fill"
        case .skipped: return "minus"
        case .pending: return item.isNew ? "sparkles" : "arrow.triangle.2.circlepath"
        }
    }
    private func statusText(_ item: EbbinghausItem) -> String {
        switch item.status {
        case .done: return "已完成"
        case .mastered: return "已掌握"
        case .skipped: return "已跳过"
        case .pending: return "待听"
        }
    }
}
