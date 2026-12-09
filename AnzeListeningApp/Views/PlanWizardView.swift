import SwiftUI
import SwiftData

/// 计划向导：创建计划 → 选音乐 → 手动编排 / 艾宾浩斯 → 完成
struct PlanWizardView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Query private var plans: [Plan]
    @Query private var planDays: [PlanDay]
    @Query private var existingItems: [EbbinghausItem]
    @Query private var allTracks: [Track]

    var editing: Plan?

    @State private var step = 1
    @State private var planName = "我的熏听计划"
    @State private var mode: PlanMode = .manual
    @State private var totalDays = 14
    @State private var endDate = Date()
    @State private var useDay30 = false
    @State private var startDate = Date()
    @State private var chosenTrackIDs: Set<UUID> = []
    @State private var trackStartDates: [UUID: Date] = [:]
    @State private var dayAssignments: [Int: [UUID]] = [:]
    @State private var selectedDay = 1
    @State private var showTrackPicker = false
    @State private var saved = false

    private var isEditing: Bool { editing != nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                stepIndicator
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        switch step {
                        case 1: stepOneBasics
                        case 2: stepTwoMusic
                        case 3: stepThreeArrange
                        default: EmptyView()
                        }
                    }
                    .padding(20)
                    .padding(.bottom, 90)
                }
                bottomBar
            }
            .background(Palette.appBg.ignoresSafeArea())
            .navigationTitle(isEditing ? "编辑计划" : "创建计划")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $showTrackPicker) { trackPickerSheet }
            .onAppear(perform: loadExisting)
            .alert("已完成", isPresented: $saved) {
                Button("好") { dismiss() }
            } message: {
                Text("计划已保存，今天的任务会自动出现在首页")
            }
        }
    }

    // MARK: 步骤指示
    private var stepIndicator: some View {
        HStack(spacing: 6) {
            ForEach(1...3, id: \.self) { s in
                VStack(spacing: 3) {
                    Capsule().fill(s <= step ? Palette.primary : Palette.line).frame(height: 5)
                    FitText(text: ["基本信息", "选择音乐", "编排方式"][s - 1],
                            font: .system(size: 10, weight: s == step ? .bold : .regular),
                            color: s <= step ? Palette.primary : Palette.textSub, lines: 1)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    // MARK: 步骤1：基本信息
    private var stepOneBasics: some View {
        VStack(alignment: .leading, spacing: 16) {
            FitText(text: "第一步 · 计划基本信息", font: .system(size: 18, weight: .heavy))
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    field(label: "计划名称") {
                        TextField("计划名称", text: $planName)
                            .font(.system(size: 14, weight: .semibold))
                            .textFieldStyle(.roundedBorder)
                    }
                    field(label: "起始日期") {
                        DatePicker("", selection: $startDate, displayedComponents: .date)
                            .datePickerStyle(.compact)
                    }
                    HStack(spacing: 6) {
                        ForEach(PlanMode.allCases) { m in
                            Button { mode = m } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: m == .manual ? "hand.draw.fill" : "brain.head.profile")
                                        .font(.system(size: 18))
                                    FitText(text: m.displayName, font: .system(size: 12, weight: .bold), lines: 1)
                                }
                                .frame(maxWidth: .infinity, minHeight: 70)
                                .background(mode == m ? Palette.primaryLight : Palette.surface)
                                .foregroundStyle(mode == m ? Palette.primaryDark : Palette.textSub)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(mode == m ? Palette.primary : Palette.line, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    FitText(text: mode == .manual
                            ? "手动编排：把音频分配到具体某一天，可自由调整顺序。"
                            : "艾宾浩斯：新听后第 1/2/4/7/15 天自动复习，间隔逐次拉长。",
                            font: .system(size: 12), color: Palette.textSub, lines: 3)
                }
            }
        }
    }

    // MARK: 步骤2：选音乐
    private var stepTwoMusic: some View {
        VStack(alignment: .leading, spacing: 16) {
            FitText(text: "第二步 · 选择音乐", font: .system(size: 18, weight: .heavy))
            FitText(text: "从已导入的音频里挑选，可多选", font: .system(size: 12), color: Palette.textSub)
            Button { showTrackPicker = true } label: {
                HStack {
                    Image(systemName: "plus.circle.fill").font(.system(size: 16))
                    FitText(text: "添加音频", font: .system(size: 14, weight: .bold))
                    Spacer()
                }
                .foregroundStyle(Palette.primary)
                .padding(14)
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            if chosenTrackIDs.isEmpty {
                FitText(text: "还没有选音乐，点上方「添加音频」",
                        font: .system(size: 13), color: Palette.textSub)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(chosenTrackIDs), id: \.self) { tid in
                        HStack(spacing: 10) {
                            IconSlot(symbol: "music.note", foreground: Palette.purple,
                                     background: Palette.purpleLight, size: 14, slot: 34)
                            FitText(text: allTracks.first(where: { $0.id == tid })?.title ?? "音频",
                                    font: .system(size: 13, weight: .semibold), lines: 1)
                            Spacer(minLength: 4)
                            Button { chosenTrackIDs.remove(tid) } label: {
                                Image(systemName: "minus.circle.fill").font(.system(size: 18)).foregroundStyle(Palette.primary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(Palette.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: 步骤3：编排
    private var stepThreeArrange: some View {
        VStack(alignment: .leading, spacing: 16) {
            if mode == .manual {
                manualArrange
            } else {
                ebbinghausArrange
            }
        }
    }

    private var manualArrange: some View {
        VStack(alignment: .leading, spacing: 12) {
            FitText(text: "第三步 · 手动编排", font: .system(size: 18, weight: .heavy))
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Stepper(value: $totalDays, in: 1...90) {
                        HStack {
                            FitText(text: "计划天数", font: .system(size: 14, weight: .semibold))
                            Spacer()
                            FitText(text: "\(totalDays) 天", font: .system(size: 14, weight: .bold),
                                    color: Palette.primary, monospaced: true)
                        }
                    }
                    FitText(text: "选好音乐后系统会自动均分到每天。也可以展开某一天，调整那天的音频。",
                            font: .system(size: 12), color: Palette.textSub, lines: 2)
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    FitText(text: "按天查看 / 调整", font: .system(size: 14, weight: .bold))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(1...totalDays, id: \.self) { day in
                                Button { selectedDay = day; ensureAssignment(for: day) } label: {
                                    VStack(spacing: 2) {
                                        FitText(text: "\(day)", font: .system(size: 14, weight: .heavy),
                                                color: selectedDay == day ? Palette.primaryDark : Palette.text)
                                        FitText(text: "\(dayAssignments[day]?.count ?? 0)",
                                                font: .system(size: 9), color: Palette.textSub)
                                    }
                                    .frame(width: 44, height: 50)
                                    .background(selectedDay == day ? Palette.primaryLight : Palette.appBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    FitText(text: "第 \(selectedDay) 天 · \(dayAssignments[selectedDay]?.count ?? 0) 首",
                            font: .system(size: 12, weight: .semibold), color: Palette.textSub)
                    if let ids = dayAssignments[selectedDay], !ids.isEmpty {
                        ForEach(ids, id: \.self) { tid in
                            HStack(spacing: 8) {
                                Image(systemName: "music.note").font(.system(size: 12)).foregroundStyle(Palette.mintDark)
                                FitText(text: allTracks.first(where: { $0.id == tid })?.title ?? "音频",
                                        font: .system(size: 12, weight: .semibold), lines: 1)
                                Spacer(minLength: 4)
                                Button {
                                    dayAssignments[selectedDay]?.removeAll { $0 == tid }
                                } label: {
                                    Image(systemName: "minus.circle.fill").font(.system(size: 16)).foregroundStyle(Palette.primary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
    }

    private var ebbinghausArrange: some View {
        VStack(alignment: .leading, spacing: 12) {
            FitText(text: "第三步 · 艾宾浩斯自动编排", font: .system(size: 18, weight: .heavy))
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        IconSlot(symbol: "brain", foreground: Palette.purple,
                                 background: Palette.purpleLight, size: 16)
                        FitText(text: "新听后的第 1/2/4/7/15 天自动复习，卡在快忘但还没忘的临界点。",
                                font: .system(size: 12), color: Palette.text, lines: 3)
                    }
                    Toggle(isOn: $useDay30) {
                        FitText(text: "开启第 30 天长期巩固", font: .system(size: 13, weight: .semibold))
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
    }

    // MARK: 底部按钮
    private var bottomBar: some View {
        VStack {
            Divider()
            HStack(spacing: 12) {
                if step > 1 {
                    Button { step -= 1 } label: {
                        FitText(text: "上一步", font: .system(size: 14, weight: .bold), color: Palette.textSub)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(Palette.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    if step < 3 { step += 1 }
                    else { save() }
                } label: {
                    FitText(text: step < 3 ? "下一步" : "完成",
                            font: .system(size: 14, weight: .bold), color: .white, alignment: .center)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(canAdvance ? Palette.primary : Palette.textSub)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canAdvance)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Palette.appBg)
        }
    }

    private var canAdvance: Bool {
        switch step {
        case 1: return !planName.trimmingCharacters(in: .whitespaces).isEmpty
        case 2: return !chosenTrackIDs.isEmpty
        case 3: return true
        default: return false
        }
    }

    // MARK: 选音频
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
                            if chosenTrackIDs.contains(track.id) {
                                chosenTrackIDs.remove(track.id)
                            } else {
                                chosenTrackIDs.insert(track.id)
                                trackStartDates[track.id] = startDate
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "music.note").foregroundStyle(Palette.mintDark)
                                VStack(alignment: .leading, spacing: 2) {
                                    FitText(text: track.title, font: .system(size: 14, weight: .semibold), lines: 1)
                                    FitText(text: track.album ?? "音频", font: .system(size: 11), color: Palette.textSub)
                                }
                                Spacer()
                                Image(systemName: chosenTrackIDs.contains(track.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(chosenTrackIDs.contains(track.id) ? Palette.primary : Palette.textSub)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("选择音频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { showTrackPicker = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: 辅助
    private func field<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FitText(text: label, font: .system(size: 13, weight: .semibold), color: Palette.textSub)
            content()
        }
    }

    private func ensureAssignment(for day: Int) {
        if dayAssignments[day] == nil {
            // 从均分结果里取这一天的分配
            let auto = PlanEngine.autoDistribute(trackIDs: Array(chosenTrackIDs), totalDays: totalDays, plan: temporaryPlan)
            dayAssignments[day] = auto.first(where: { $0.dayIndex == day })?.trackIDs ?? []
        }
    }

    private var temporaryPlan: Plan {
        Plan(name: planName, mode: mode, trackIDs: Array(chosenTrackIDs), totalDays: totalDays, startDate: startDate)
    }

    private func loadExisting() {
        guard let plan = editing else { return }
        planName = plan.name
        mode = plan.mode
        totalDays = plan.totalDays
        startDate = plan.startDate
        useDay30 = plan.useDay30
        chosenTrackIDs = Set(plan.trackIDs)
        if mode == .ebbinghaus {
            let newItems = existingItems.filter { $0.planID == plan.id && $0.isNew }
            chosenTrackIDs = Set(newItems.map { $0.trackID })
            for item in newItems { trackStartDates[item.trackID] = item.learnDate }
        } else {
            for day in planDays where day.planID == plan.id {
                dayAssignments[day.dayIndex] = day.trackIDs
            }
        }
        step = 1
    }

    private func save() {
        let plan: Plan
        if let existing = editing {
            plan = existing
        } else {
            plan = Plan(name: planName)
            context.insert(plan)
        }
        plan.name = planName
        plan.mode = mode
        plan.totalDays = totalDays
        plan.startDate = startDate
        plan.useDay30 = useDay30
        plan.isPaused = false

        // 清旧排期
        for day in planDays where day.planID == plan.id { context.delete(day) }
        for item in existingItems where item.planID == plan.id { context.delete(item) }
        let pid = plan.id
        let oldTasks = (try? context.fetch(FetchDescriptor<DailyTaskItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
        for task in oldTasks { context.delete(task) }

        switch mode {
        case .manual:
            let auto = PlanEngine.autoDistribute(trackIDs: Array(chosenTrackIDs), totalDays: totalDays, plan: plan)
            for d in auto {
                if let custom = dayAssignments[d.dayIndex] { d.trackIDs = custom }
                context.insert(d)
            }
            plan.trackIDs = Array(chosenTrackIDs)
        case .ebbinghaus:
            plan.trackIDs = Array(chosenTrackIDs)
            var learnDates: [UUID: Date] = [:]
            for id in chosenTrackIDs { learnDates[id] = trackStartDates[id] ?? startDate }
            let items = PlanEngine.buildEbbinghaus(planID: plan.id, learnDates: learnDates, useDay30: useDay30)
            for item in items { context.insert(item) }
        }

        try? context.save()
        app.refreshTodayTasks()
        saved = true
    }
}
