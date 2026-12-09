import SwiftUI
import SwiftData

struct PlanView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Query private var plans: [Plan]
    @Query private var items: [EbbinghausItem]
    @Query private var tracks: [Track]
    @State private var selectedTrackID: UUID?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                FitText(text: "我的计划", font: .system(size: 24, weight: .heavy))
                FitText(text: "每天自动更新，不用自己排", font: .system(size: 12), color: Palette.textSub)

                if let plan = app.activePlan {
                    planHero(plan: plan)
                    if plan.mode == .ebbinghaus {
                        ebbinghausInfo(plan: plan)
                    }
                    todaySection
                    if plan.mode == .ebbinghaus { legend }
                } else {
                    emptyState
                }
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.appBg.ignoresSafeArea())
        .sheet(isPresented: Binding(
            get: { selectedTrackID != nil },
            set: { if !$0 { selectedTrackID = nil } }
        )) {
            if let tid = selectedTrackID {
                TimelineSheet(trackID: tid).environmentObject(app)
            }
        }
    }

    private func planHero(plan: Plan) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: plan.mode == .ebbinghaus ? "brain.head.profile" : "leaf.fill")
                        .font(.system(size: 12, weight: .bold))
                    FitText(text: plan.mode == .ebbinghaus ? "进行中 · 艾宾浩斯复习" : "进行中 · \(plan.endRule.displayName)",
                            font: .system(size: 11, weight: .heavy))
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.white.opacity(0.9))
                .foregroundStyle(Palette.primaryDark)
                .clipShape(Capsule())

                FitText(text: plan.name, font: .system(size: 22, weight: .heavy), color: .white, lines: 1)
                FitText(text: "第 \(PlanEngine.currentDayIndex(plan: plan)) 天 / 共 \(plan.totalDays) 天",
                        font: .system(size: 12), color: .white.opacity(0.92), monospaced: true)

                PlanCells(plan: plan)
            }
        }
        .background(
            LinearGradient(colors: [Color(hex: "FFD9A8"), Color(hex: "FF7A5C")],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
    }

    private func ebbinghausInfo(plan: Plan) -> some View {
        HStack(spacing: 8) {
            IconSlot(symbol: "brain", foreground: Palette.sky, background: Palette.skyLight, size: 16)
            FitText(text: "选中音频会在第 1 / 2 / 4 / 7 / 15 天自动复习",
                    font: .system(size: 12, weight: .semibold), color: Palette.text, lines: 2)
        }
        .padding(12)
        .background(Palette.skyLight)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusInner, style: .continuous))
    }

    private var todaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                FitText(text: "今天要听", font: .system(size: 13, weight: .bold), color: Palette.textSub)
                Spacer(minLength: 6)
                let newCount = app.todayTracks().filter { isNewTrack($0.id) }.count
                FitText(text: "复习 \(app.todayTracks().count - newCount) · 新听 \(newCount)",
                        font: .system(size: 11, weight: .semibold), color: Palette.primary, monospaced: true)
            }

            let list = orderedTodayTracks()
            if list.isEmpty {
                FitText(text: "今天暂无内容，去资源库添加吧",
                        font: .system(size: 13), color: Palette.textSub)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ForEach(list) { track in
                    trackRow(track)
                }
            }
        }
    }

    /// 按"复习在前、新听在后"排序
    private func orderedTodayTracks() -> [Track] {
        let all = app.todayTracks()
        return all.sorted { a, b in
            let aNew = isNewTrack(a.id)
            let bNew = isNewTrack(b.id)
            if aNew != bNew { return !aNew }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    private func trackRow(_ track: Track) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.mintLight)
                Text("🎵").font(.system(size: 18))
            }
            .frame(width: 42, height: 42).fixedSize()

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    FitText(text: track.title, font: .system(size: 13, weight: .bold), lines: 1)
                    if isNewTrack(track.id) {
                        StateTag(kind: .new)
                    } else if let stage = stageText(for: track.id) {
                        StateTag(kind: .review, suffix: " \(stage)")
                    }
                }
                FitText(text: "\(DateUtil.timeString(track.duration)) · \(track.album ?? "音频")",
                        font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)
            Button { Task { await app.play(track: track) } } label: {
                Image(systemName: "play.circle.fill").font(.system(size: 24)).foregroundStyle(Palette.primary)
            }
            .buttonStyle(.plain)
            Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Palette.textSub)
        }
        .padding(11)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { selectedTrackID = track.id }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            StateTag(kind: .new)
            StateTag(kind: .review)
            Spacer(minLength: 4)
        }
        .padding(.top, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            BareIcon(symbol: "calendar.badge.plus", size: 38, color: Palette.textSub)
            FitText(text: "还没有熏听计划", font: .system(size: 17, weight: .bold))
            FitText(text: "让家长在设置里创建一个吧", font: .system(size: 13), color: Palette.textSub)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private func isNewTrack(_ id: UUID) -> Bool {
        items.first(where: { $0.trackID == id && $0.statusRaw == "pending" })?.isNew ?? false
    }

    private func stageText(for id: UUID) -> String? {
        let item = items.first(where: { $0.trackID == id && $0.statusRaw == "pending" })
        guard let item else { return nil }
        return "第 \(item.stageRaw) 次"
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
                    Button {
                        app.markEbbinghausDone(trackID: trackID)
                        dismiss()
                    } label: {
                        FitText(text: "听完打勾", font: .system(size: 13, weight: .bold), color: .white, alignment: .center)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Palette.mint)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    Button {
                        app.markEbbinghausMastered(trackID: trackID)
                        dismiss()
                    } label: {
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
                        font: .system(size: 12), color: Palette.textSub, monospaced: false)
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
