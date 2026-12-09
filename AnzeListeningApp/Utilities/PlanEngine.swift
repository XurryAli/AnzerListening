import Foundation
import SwiftData

/// 计划生成引擎：把家长的编排意图落地成 PlanDay / EbbinghausItem / DailyPlan。
enum PlanEngine {

    // MARK: - 手动编排：自动均分

    /// 把曲目池均分到 totalDays 天，生成 PlanDay。
    static func autoDistribute(trackIDs: [UUID], totalDays: Int, plan: Plan) -> [PlanDay] {
        guard totalDays > 0, !trackIDs.isEmpty else { return [] }
        var days: [PlanDay] = []
        for i in 0..<totalDays {
            days.append(PlanDay(planID: plan.id, dayIndex: i + 1, trackIDs: []))
        }
        // 轮转分配，保证每天数量尽量均衡且顺序稳定
        for (idx, trackID) in trackIDs.enumerated() {
            let dayIndex = idx % totalDays
            days[dayIndex].trackIDs.append(trackID)
        }
        return days
    }

    // MARK: - 艾宾浩斯排期

    /// 为选中的每首音频生成新听 + 复习项。到期日一次性算好落库。
    /// - Parameters:
    ///   - trackIDs: 选中的音频
    ///   - learnDate: Day 0（首次新听日，按零点对齐）
    ///   - useDay30: 是否开启第 30 天长期巩固
    static func buildEbbinghaus(planID: UUID, trackIDs: [UUID], learnDate: Date, useDay30: Bool) -> [EbbinghausItem] {
        var items: [EbbinghausItem] = []
        let stages: [EbbinghausStage] = useDay30
            ? [.new] + EbbinghausStage.defaultReviewStages + [.d30]
            : [.new] + EbbinghausStage.defaultReviewStages
        for trackID in trackIDs {
            for stage in stages {
                let due = DateUtil.addingDays(stage.dayOffset, to: learnDate)
                items.append(EbbinghausItem(
                    planID: planID,
                    trackID: trackID,
                    learnDate: DateUtil.startOfDay(learnDate),
                    stage: stage,
                    dueDate: due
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
        let stages: [EbbinghausStage] = useDay30
            ? [.new] + EbbinghausStage.defaultReviewStages + [.d30]
            : [.new] + EbbinghausStage.defaultReviewStages
        var items: [EbbinghausItem] = []
        for (trackID, learnDate) in learnDates {
            for stage in stages {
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
        if plan.mode == .ebbinghaus {
            // 艾宾浩斯模式以"新听日"为第 1 天，按经过天数算（最多显示到 totalDays）
            let elapsed = DateUtil.daysBetween(plan.startDate, today) + 1
            return max(1, elapsed)
        }
        let elapsed = DateUtil.daysBetween(plan.startDate, today) + 1
        if plan.totalDays <= 0 { return max(1, elapsed) }
        switch plan.endRule {
        case .loop:
            return ((elapsed - 1) % plan.totalDays) + 1
        case .holdOnLast:
            return min(max(1, elapsed), plan.totalDays)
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
