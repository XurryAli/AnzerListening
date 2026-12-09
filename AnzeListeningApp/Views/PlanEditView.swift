import SwiftUI
import SwiftData

struct PlanEditView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Query private var plans: [Plan]
    @Query private var planDays: [PlanDay]
    @Query private var existingItems: [EbbinghausItem]
    @Query private var allTracks: [Track]

    @State private var planName = "牛津树 Stage 1"
    @State private var mode: PlanMode = .manual
    @State private var totalDays = 14
    @State private var endRule: EndRule = .loop
    @State private var useDay30 = false
    @State private var startDate = Date()
    @State private var selectedDay = 1
    @State private var chosenTrackIDs: Set<UUID> = []
    @State private var trackStartDates: [UUID: Date] = [:]
    @State private var dayAssignments: [Int: [UUID]] = [:]
    @State private var showTrackPicker = false
    @State private var saved = false

    private var editingPlan: Plan? { plans.first }

    private var plannedTrackIDs: [UUID] {
        mode == .ebbinghaus
            ? Array(chosenTrackIDs)
            : Array(Set(dayAssignments.values.flatMap { $0 }))
    }

    private var estimatedDailySeconds: TimeInterval {
        let ids = plannedTrackIDs
        guard !ids.isEmpty else { return 0 }
        let total = ids.compactMap { id in allTracks.first(where: { $0.id == id })?.duration }.reduce(0, +)
        let days = max(totalDays, 1)
        return total / Double(days)
    }

    private var overLimit: Bool { estimatedDailySeconds > app.dailyLimitSeconds() }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                header
                modeTabs
                modeDescription
                basicSection
                if mode == .manual { manualSection }
                if mode == .ebbinghaus { ebbinghausSection }
                managementSection
                saveButton
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.appBg.ignoresSafeArea())
        .sheet(isPresented: $showTrackPicker) { trackPickerSheet }
        .onAppear(perform: loadExisting)
        .alert("已保存", isPresented: $saved) {
            Button("好") { dismiss() }
        } message: {
            Text("计划已更新，孩子端首页会立即生效")
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: "编辑熏听计划", font: .system(size: 24, weight: .heavy))
                FitText(text: "家长设置 · 孩子看不到这一页", font: .system(size: 12), color: Palette.textSub)
            }
            Spacer(minLength: 8)
            Button { dismiss() } label: {
                BareIcon(symbol: "xmark.circle.fill", size: 24, color: Palette.textSub)
            }
        }
    }

    private var modeTabs: some View {
        HStack(spacing: 6) {
            ForEach(PlanMode.allCases) { m in
                Button {
                    mode = m
                } label: {
                    FitText(text: m.displayName, font: .system(size: 13, weight: .bold),
                            color: mode == m ? .white : Palette.textSub, lines: 1, alignment: .center)
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(mode == m ? Palette.primary : Palette.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var modeDescription: some View {
        switch mode {
        case .manual:
            HStack(spacing: 8) {
                IconSlot(symbol: "hand.draw.fill", foreground: Palette.sky, background: Palette.skyLight, size: 16)
                FitText(text: "选好音频后自动均分到每天，也可以手动指定第几天、拖拽调整顺序。",
                        font: .system(size: 12), color: Palette.text, lines: 3)
            }
            .padding(12).background(Palette.skyLight)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusInner, style: .continuous))
        case .ebbinghaus:
            HStack(spacing: 8) {
                IconSlot(symbol: "brain", foreground: Palette.purple, background: Palette.purpleLight, size: 16)
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: "艾宾浩斯智能排期", font: .system(size: 13, weight: .bold))
                    FitText(text: "勾选音频 App 自动在新听后的第 1/2/4/7/15 天生成复习，间隔逐次拉长，卡在快忘但还没忘的临界点。",
                            font: .system(size: 12), color: Palette.text, lines: 4)
                }
            }
            .padding(12).background(Palette.purpleLight)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusInner, style: .continuous))
        }
    }

    private var basicSection: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                fieldRow(label: "计划名称") {
                    TextField("计划名称", text: $planName)
                        .font(.system(size: 14, weight: .semibold))
                        .textFieldStyle(.roundedBorder)
                        .minimumScaleFactor(0.9)
                }
                Stepper(value: $totalDays, in: 0...90) {
                    HStack {
                        FitText(text: "计划天数", font: .system(size: 14, weight: .semibold))
                        Spacer()
                        FitText(text: totalDays == 0 ? "听完即止" : "\(totalDays) 天",
                                font: .system(size: 14, weight: .bold), color: Palette.primary, monospaced: true)
                    }
                }
                fieldRow(label: "到期处理") {
                    Picker("", selection: $endRule) {
                        ForEach(EndRule.allCases) { r in Text(r.displayName).tag(r) }
                    }
                    .pickerStyle(.segmented)
                }
                DatePicker("起始日期", selection: $startDate, displayedComponents: .date)
                    .font(.system(size: 14, weight: .semibold))

                if overLimit {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13))
                        FitText(text: "预计每天 \(Int(estimatedDailySeconds / 60)) 分钟，超过当前上限 \(app.dailyLimitSeconds() / 60) 分钟。到点会停止，复习会优先保留。",
                                font: .system(size: 11), color: Palette.primaryDark, lines: 3)
                    }
                    .padding(10)
                    .background(Palette.primaryLight)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }

    // MARK: 手动编排
    private var manualSection: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    FitText(text: "每日曲目", font: .system(size: 14, weight: .bold))
                    Spacer()
                    Button { showTrackPicker = true } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill").font(.system(size: 14))
                            FitText(text: "添加音频", font: .system(size: 12, weight: .bold))
                        }
                        .foregroundStyle(Palette.primary)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(1...max(totalDays, 1), id: \.self) { day in
                            Button { selectedDay = day } label: {
                                VStack(spacing: 2) {
                                    FitText(text: "\(day)", font: .system(size: 15, weight: .heavy),
                                            color: selectedDay == day ? Palette.primaryDark : Palette.text)
                                    FitText(text: "\(dayAssignments[day]?.count ?? 0)",
                                            font: .system(size: 9), color: Palette.textSub)
                                }
                                .frame(width: 46, height: 52)
                                .background(selectedDay == day ? Palette.primaryLight : Palette.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .stroke(selectedDay == day ? Palette.primary : Palette.line, lineWidth: 2)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                FitText(text: "第 \(selectedDay) 天 · \(dayAssignments[selectedDay]?.count ?? 0) 首（长按拖拽排序）",
                        font: .system(size: 12, weight: .semibold), color: Palette.textSub)

                let ids = dayAssignments[selectedDay] ?? []
                if ids.isEmpty {
                    FitText(text: "这一天还没有音频，点右上角「添加音频」",
                            font: .system(size: 12), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 56)
                } else {
                    ForEach(ids, id: \.self) { tid in
                        assignedRow(trackID: tid, day: selectedDay)
                    }
                }
            }
        }
    }

    private func assignedRow(trackID: UUID, day: Int) -> some View {
        let track = allTracks.first(where: { $0.id == trackID })
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").font(.system(size: 14)).foregroundStyle(Palette.textSub)
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.mintLight)
                Text("🎵").font(.system(size: 16))
            }.frame(width: 34, height: 34).fixedSize()
            FitText(text: track?.title ?? "音频", font: .system(size: 13, weight: .semibold), lines: 1)
            Spacer(minLength: 4)
            Button { moveTrack(trackID, in: day, direction: -1) } label: {
                Image(systemName: "chevron.up").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.textSub)
            }
            Button { moveTrack(trackID, in: day, direction: 1) } label: {
                Image(systemName: "chevron.down").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.textSub)
            }
            Button {
                dayAssignments[day]?.removeAll(where: { $0 == trackID })
            } label: {
                Image(systemName: "minus.circle.fill").font(.system(size: 18)).foregroundStyle(Palette.primary)
            }
        }
        .padding(9)
        .background(Palette.appBg)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: 艾宾浩斯
    private var ebbinghausSection: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    FitText(text: "本次要学的音频", font: .system(size: 14, weight: .bold))
                    Spacer()
                    Button { showTrackPicker = true } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill").font(.system(size: 14))
                            FitText(text: "选音频", font: .system(size: 12, weight: .bold))
                        }
                        .foregroundStyle(Palette.purple)
                    }
                }

                if chosenTrackIDs.isEmpty {
                    FitText(text: "勾选音频后，App 会自动生成复习日程",
                            font: .system(size: 12), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 56)
                } else {
                    ForEach(Array(chosenTrackIDs).sorted(by: { (trackStartDates[$0] ?? startDate) < (trackStartDates[$1] ?? startDate) }), id: \.self) { tid in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                IconSlot(symbol: "music.note", foreground: Palette.purple,
                                         background: Palette.purpleLight, size: 14, slot: 32)
                                FitText(text: allTracks.first(where: { $0.id == tid })?.title ?? "音频",
                                        font: .system(size: 13, weight: .semibold), lines: 1)
                                Spacer(minLength: 4)
                                Button { chosenTrackIDs.remove(tid); trackStartDates.removeValue(forKey: tid) } label: {
                                    Image(systemName: "minus.circle.fill").font(.system(size: 18)).foregroundStyle(Palette.primary)
                                }
                            }
                            DatePicker("这首的新听日", selection: Binding(
                                get: { trackStartDates[tid] ?? startDate },
                                set: { trackStartDates[tid] = $0 }
                            ), displayedComponents: .date)
                            .font(.system(size: 11))
                        }
                        .padding(9)
                        .background(Palette.appBg)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }

                Divider()
                Toggle(isOn: $useDay30) {
                    VStack(alignment: .leading, spacing: 1) {
                        FitText(text: "开启第 30 天长期巩固", font: .system(size: 13, weight: .semibold))
                        FitText(text: "默认关闭，只在 1/2/4/7/15 天复习", font: .system(size: 11), color: Palette.textSub)
                    }
                }
                .tint(Palette.purple)

                HStack(spacing: 6) {
                    ForEach(EbbinghausStage.defaultReviewStages, id: \.self) { stage in
                        FitText(text: stage.label, font: .system(size: 11, weight: .bold),
                                color: Palette.mintDark, lines: 1, alignment: .center)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(Palette.mintLight)
                            .clipShape(Capsule())
                    }
                }
            }
        }
    }

    private var managementSection: some View {
        HStack(spacing: 10) {
            if let plan = editingPlan {
                Button {
                    app.togglePlanPaused()
                } label: {
                    FitText(text: plan.isPaused ? "恢复计划" : "暂停计划",
                            font: .system(size: 13, weight: .bold), color: Palette.primary, alignment: .center)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Palette.primaryLight)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                Button {
                    app.deletePlan()
                    dismiss()
                } label: {
                    FitText(text: "删除计划", font: .system(size: 13, weight: .bold), color: .red, alignment: .center)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.red.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var saveButton: some View {
        PrimaryButton(title: "保存计划", symbol: "checkmark.circle.fill") { save() }
            .padding(.top, 4)
    }

    private func fieldRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FitText(text: label, font: .system(size: 13, weight: .semibold), color: Palette.textSub)
            content()
        }
    }

    // MARK: 选音频 Sheet
    private var trackPickerSheet: some View {
        NavigationStack {
            List {
                ForEach(allTracks) { track in
                    Button {
                        toggleTrack(track.id)
                    } label: {
                        HStack(spacing: 10) {
                            Text("🎵").font(.system(size: 18))
                            VStack(alignment: .leading, spacing: 2) {
                                FitText(text: track.title, font: .system(size: 14, weight: .semibold), lines: 1)
                                FitText(text: track.album ?? "音频", font: .system(size: 11), color: Palette.textSub)
                            }
                            Spacer()
                            Image(systemName: isChosen(track.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isChosen(track.id) ? Palette.primary : Palette.textSub)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("选择音频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showTrackPicker = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func isChosen(_ id: UUID) -> Bool {
        if mode == .ebbinghaus { return chosenTrackIDs.contains(id) }
        return (dayAssignments[selectedDay] ?? []).contains(id)
    }

    private func toggleTrack(_ id: UUID) {
        if mode == .ebbinghaus {
            if chosenTrackIDs.contains(id) {
                chosenTrackIDs.remove(id)
                trackStartDates.removeValue(forKey: id)
            } else {
                chosenTrackIDs.insert(id)
                trackStartDates[id] = startDate
            }
        } else {
            var arr = dayAssignments[selectedDay] ?? []
            if arr.contains(id) { arr.removeAll(where: { $0 == id }) } else { arr.append(id) }
            dayAssignments[selectedDay] = arr
        }
    }

    private func moveTrack(_ id: UUID, in day: Int, direction: Int) {
        guard var ids = dayAssignments[day],
              let index = ids.firstIndex(of: id) else { return }
        let target = index + direction
        guard target >= 0, target < ids.count else { return }
        ids.swapAt(index, target)
        dayAssignments[day] = ids
    }

    // MARK: 加载 / 保存

    private func loadExisting() {
        guard let plan = editingPlan else { return }
        planName = plan.name
        mode = plan.mode
        totalDays = plan.totalDays
        endRule = plan.endRule
        useDay30 = plan.useDay30
        startDate = plan.startDate
        if mode == .ebbinghaus {
            let newItems = existingItems.filter { $0.planID == plan.id && $0.isNew }
            chosenTrackIDs = Set(newItems.map { $0.trackID })
            for item in newItems { trackStartDates[item.trackID] = item.learnDate }
        } else {
            for day in planDays where day.planID == plan.id {
                dayAssignments[day.dayIndex] = day.trackIDs
            }
        }
    }

    private func save() {
        let plan: Plan
        if let existing = editingPlan {
            plan = existing
        } else {
            plan = Plan(name: planName)
            context.insert(plan)
        }
        plan.name = planName
        plan.mode = mode
        plan.totalDays = totalDays
        plan.endRule = endRule
        plan.useDay30 = useDay30
        plan.startDate = startDate
        plan.isPaused = false

        // 清掉旧排期
        for day in planDays where day.planID == plan.id { context.delete(day) }
        for item in existingItems where item.planID == plan.id { context.delete(item) }

        switch mode {
        case .manual:
            let ids = dayAssignments.values.flatMap { $0 }
            plan.trackIDs = Array(Set(ids))
            if dayAssignments.isEmpty {
                // 没手动指定 → 自动均分
                let auto = PlanEngine.autoDistribute(trackIDs: plan.trackIDs, totalDays: totalDays, plan: plan)
                for d in auto { context.insert(d) }
            } else {
                for (day, tracks) in dayAssignments {
                    context.insert(PlanDay(planID: plan.id, dayIndex: day, trackIDs: tracks))
                }
            }
        case .ebbinghaus:
            plan.trackIDs = Array(chosenTrackIDs)
            var learnDates: [UUID: Date] = [:]
            for id in chosenTrackIDs { learnDates[id] = trackStartDates[id] ?? startDate }
            let items = PlanEngine.buildEbbinghaus(
                planID: plan.id,
                learnDates: learnDates,
                useDay30: useDay30
            )
            for item in items { context.insert(item) }
        }

        try? context.save()
        app.refreshPlan()
        saved = true
    }
}
