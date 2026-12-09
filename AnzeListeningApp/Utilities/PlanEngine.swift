import Foundation
import SwiftData

/// 计划生成引擎：把家长的编排意图落地成 PlanDay / EbbinghausItem / DailyPlan。
enum PlanEngine {

    // MARK: - 手动编排：自动均分

    /// 把曲目池按顺序切块均分到 totalDays 天，生成 PlanDay。
    /// 例：10 首 / 3 天 → 第1天 4 首、第2天 3 首、第3天 3 首（顺序保持，符合「按书/按单元听」的直觉）。
    static func autoDistribute(trackIDs: [UUID], totalDays: Int, plan: Plan) -> [PlanDay] {
        guard totalDays > 0, !trackIDs.isEmpty else { return [] }
        var days: [PlanDay] = []
        for i in 0..<totalDays {
            days.append(PlanDay(planID: plan.id, dayIndex: i + 1, trackIDs: []))
        }
        let base = trackIDs.count / totalDays
        var remainder = trackIDs.count % totalDays
        var cursor = 0
        for i in 0..<totalDays {
            var take = base
            if remainder > 0 { take += 1; remainder -= 1 }
            guard cursor < trackIDs.count else { break }
            let end = min(cursor + take, trackIDs.count)
            days[i].trackIDs = Array(trackIDs[cursor..<end])
            cursor = end
        }
        return days
    }

    // MARK: - 艾宾浩斯排期

    /// 复习节点：新听 + 第 1/2/4/7/15 天（可选第 30 天）。与参考产品的「第2、3、5、8、16(31)天」等价。
    static func stages(useDay30: Bool) -> [EbbinghausStage] {
        useDay30 ? [.new] + EbbinghausStage.defaultReviewStages + [.d30]
                 : [.new] + EbbinghausStage.defaultReviewStages
    }

    /// 艾宾浩斯分批排期（产品核心）：
    /// 把音频按「每天新学 newPerDay 首」切成若干批，第 g 批的新听日 = 起始日 + g 天；
    /// 每首再按 1/2/4/7/15(/30) 天生成复习项。这样每天既有新学也有对应天的复习，
    /// 而不是把所有音频都塞在第 1 天。
    static func buildEbbinghausBatched(
        planID: UUID,
        trackIDs: [UUID],
        startDate: Date,
        newPerDay: Int,
        useDay30: Bool
    ) -> [EbbinghausItem] {
        let per = max(newPerDay, 1)
        let stageList = stages(useDay30: useDay30)
        var items: [EbbinghausItem] = []
        let base = DateUtil.startOfDay(startDate)
        for (idx, trackID) in trackIDs.enumerated() {
            let batch = idx / per
            let learnDate = DateUtil.addingDays(batch, to: base)
            for stage in stageList {
                items.append(EbbinghausItem(
                    planID: planID,
                    trackID: trackID,
                    learnDate: learnDate,
                    stage: stage,
                    dueDate: DateUtil.addingDays(stage.dayOffset, to: learnDate)
                ))
            }
        }
        return items
    }

    /// 艾宾浩斯计划总天数 = 批次数 + 最长复习间隔
    static func ebbinghausTotalDays(trackCount: Int, newPerDay: Int, useDay30: Bool) -> Int {
        guard trackCount > 0 else { return 1 }
        let per = max(newPerDay, 1)
        let batches = (trackCount + per - 1) / per
        let tail = useDay30 ? 30 : 15
        return max(batches + tail, 1)
    }

    /// 为选中的每首音频生成新听 + 复习项（所有音频同一天新听，旧逻辑保留兼容）。
    /// - Parameters:
    ///   - trackIDs: 选中的音频
    ///   - learnDate: Day 0（首次新听日，按零点对齐）
    ///   - useDay30: 是否开启第 30 天长期巩固
    static func buildEbbinghaus(planID: UUID, trackIDs: [UUID], learnDate: Date, useDay30: Bool) -> [EbbinghausItem] {
        let stageList = stages(useDay30: useDay30)
        var items: [EbbinghausItem] = []
        for trackID in trackIDs {
            for stage in stageList {
                items.append(EbbinghausItem(
                    planID: planID,
                    trackID: trackID,
                    learnDate: DateUtil.startOfDay(learnDate),
                    stage: stage,
                    dueDate: DateUtil.addingDays(stage.dayOffset, to: learnDate)
                ))
            }
        }
        return items
    }

    /// 每首音频可有自己的起始日，支持多首并行但起始日不同。
    static func buildEbbinghaus(
        planID: UUID,
        learnDates: [UUID: Date],
        useDay30: Bool
    ) -> [EbbinghausItem] {
        let stageList = stages(useDay30: useDay30)
        var items: [EbbinghausItem] = []
        for (trackID, learnDate) in learnDates {
            for stage in stageList {
                items.append(EbbinghausItem(
                    planID: planID,
                    trackID: trackID,
                    learnDate: DateUtil.startOfDay(learnDate),
                    stage: stage,
                    dueDate: DateUtil.addingDays(stage.dayOffset, to: learnDate)
                ))
            }
        }
        return items
    }

    /// 取某天到期的艾宾浩斯项（复习在前、新听在后），并排除已完成/已跳过/已掌握。
    static func itemsDue(on date: Date, planID: UUID?, context: ModelContext) -> [EbbinghausItem] {
        let key = DateUtil.key(date)
        let descriptor = FetchDescriptor<EbbinghausItem>(
            predicate: #Predicate { item in
                item.statusRaw == "pending"
            },
            sortBy: [SortDescriptor(\EbbinghausItem.dueDate, order: .forward)]
        )
        let all = (try? context.fetch(descriptor)) ?? []
        return all.filter { item in
            (planID == nil || item.planID == planID!) && DateUtil.key(item.dueDate) == key
        }.sorted { a, b in
            if a.isNew != b.isNew { return !a.isNew } // 复习排前
            return a.dueDate < b.dueDate
        }
    }

    /// 计划当前处于第几天（从 1 开始）；超出天数时按 endRule 处理。
    static func currentDayIndex(plan: Plan, today: Date = Date()) -> Int {
        dayIndex(startDate: plan.startDate, totalDays: plan.totalDays,
                 endRule: plan.endRule, isEbbinghaus: plan.mode == .ebbinghaus, today: today)
    }

    /// 纯参数版本（页面用快照渲染时调用，避免临时造 Plan 对象）
    static func dayIndex(startDate: Date, totalDays: Int, endRule: EndRule,
                         isEbbinghaus: Bool, today: Date = Date()) -> Int {
        let elapsed = DateUtil.daysBetween(startDate, today) + 1
        if isEbbinghaus {
            return max(1, min(elapsed, max(totalDays, 1)))
        }
        if totalDays <= 0 { return max(1, elapsed) }
        switch endRule {
        case .loop:
            return ((elapsed - 1) % totalDays) + 1
        case .holdOnLast:
            return min(max(1, elapsed), totalDays)
        case .nextPlan:
            return max(1, elapsed)
        }
    }

    /// 生成/更新今天听单。孩子首页只读这个 DailyPlan。
    static func ensureTodayPlan(
        today: Date,
        activePlan: Plan?,
        context: ModelContext
    ) -> DailyPlan {
        let key = DateUtil.key(today)
        let descriptor = FetchDescriptor<DailyPlan>(predicate: #Predicate { $0.dateKey == key })
        let existing = (try? context.fetch(descriptor))?.first

        guard let plan = activePlan, !plan.isPaused else {
            if let existing { return existing }
            let empty = DailyPlan(dateKey: key, source: .manual)
            context.insert(empty)
            try? context.save()
            return empty
        }

        let dayIndex = currentDayIndex(plan: plan, today: today)
        let daily: DailyPlan
        if let existing { daily = existing } else {
            daily = DailyPlan(dateKey: key)
            context.insert(daily)
        }

        switch plan.mode {
        case .manual:
            let planID = plan.id
            let dayDesc = FetchDescriptor<PlanDay>(
                predicate: #Predicate { $0.planID == planID && $0.dayIndex == dayIndex }
            )
            let planDay = (try? context.fetch(dayDesc))?.first
            daily.source = .plan
            daily.planDayID = planDay?.id
            daily.trackIDs = planDay?.trackIDs ?? []
            daily.ebbinghausItemIDs = []

        case .ebbinghaus:
            let due = itemsDue(on: today, planID: plan.id, context: context)
            daily.source = .ebbinghaus
            daily.planDayID = nil
            daily.ebbinghausItemIDs = due.map { $0.id }
            // trackIDs 由视图层根据 itemIDs 展开（复习在前、新听在后）
            daily.trackIDs = due.compactMap { item in
                let tid = item.trackID
                let tDesc = FetchDescriptor<Track>(predicate: #Predicate { $0.id == tid })
                return (try? context.fetch(tDesc))?.first?.id
            }
        }
        try? context.save()
        return daily
    }

    /// 统计某曲目在艾宾浩斯 + 手动计划里的状态标签
    static func reviewStageText(for trackID: UUID, on date: Date, context: ModelContext) -> String? {
        let tid = trackID
        let desc = FetchDescriptor<EbbinghausItem>(
            predicate: #Predicate { $0.trackID == tid && $0.statusRaw == "pending" },
            sortBy: [SortDescriptor(\EbbinghausItem.stageRaw, order: .forward)]
        )
        guard let item = (try? context.fetch(desc))?.first else { return nil }
        return item.isNew ? "新听" : "复习第 \(item.stageRaw) 次"
    }
}
