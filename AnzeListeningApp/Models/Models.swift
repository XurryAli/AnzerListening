import Foundation
import SwiftData

// MARK: - 枚举（以 String 落库，SwiftData 原生支持）

enum PlanMode: String, Codable, CaseIterable, Identifiable {
    case manual      // 自动均分 / 手动编排
    case ebbinghaus  // 艾宾浩斯智能排期

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .manual: return "手动编排"
        case .ebbinghaus: return "艾宾浩斯"
        }
    }
}

enum EndRule: String, Codable, CaseIterable, Identifiable {
    case loop
    case holdOnLast
    case nextPlan

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .loop: return "循环重播"
        case .holdOnLast: return "停在最末天"
        case .nextPlan: return "进入下一期"
        }
    }
}

/// 艾宾浩斯复习阶段。间隔节点固定为 1/2/4/7/15 天（可选第 30 天）。
enum EbbinghausStage: Int, Codable, CaseIterable {
    case new = 0
    case d1 = 1
    case d2 = 2
    case d4 = 3
    case d7 = 4
    case d15 = 5
    case d30 = 6

    /// 距首次新听的天数。1/2/4/7/15 为产品定死的节点；30 为可选长期巩固。
    var dayOffset: Int {
        switch self {
        case .new: return 0
        case .d1: return 1
        case .d2: return 2
        case .d4: return 4
        case .d7: return 7
        case .d15: return 15
        case .d30: return 30
        }
    }

    var label: String {
        switch self {
        case .new: return "新听"
        case .d1: return "1天"
        case .d2: return "2天"
        case .d4: return "4天"
        case .d7: return "7天"
        case .d15: return "15天"
        case .d30: return "30天"
        }
    }

    /// 产品默认启用的 5 个复习节点（不含 30 天）。
    static let defaultReviewStages: [EbbinghausStage] = [.d1, .d2, .d4, .d7, .d15]
}

enum ReviewStatus: String, Codable {
    case pending
    case done
    case skipped
    case mastered
}

enum DailyPlanSource: String, Codable {
    case manual
    case plan
    case ebbinghaus
}

/// 每日任务项状态。独立于艾宾浩斯项，用于首页「今日任务」的执行态。
enum TaskStatus: String, Codable {
    case pending
    case done
    case skipped
}

/// 播放模式：一个按钮轮流切换（单曲循环 → 顺序播放 → 随机播放）
///
/// “顺序播放”在队列**播完最后一首后回到第一首**继续：
/// 听力宝是给孩子长时间熏听用的，播完就停会让家长以为坏了；
/// 而旧版这里正好踩了另一个坑——队列只有一首时从结尾“重播”，
/// 因为续播位置停在结尾，一秒就再次触发结束，于是界面无限闪烁。
enum PlayMode: String, CaseIterable, Identifiable {
    case repeatOne
    case sequential
    case shuffle

    var id: String { rawValue }

    /// 按钮上的主标题（要能塞进 1/4 屏宽）
    var title: String {
        switch self {
        case .repeatOne: return "单曲"
        case .sequential: return "顺序"
        case .shuffle:    return "随机"
        }
    }

    /// 完整名称（toast / 无障碍）
    var displayName: String {
        switch self {
        case .repeatOne: return "单曲循环"
        case .sequential: return "顺序播放"
        case .shuffle:    return "随机播放"
        }
    }

    var symbol: String {
        switch self {
        case .repeatOne: return "repeat.1"
        case .sequential: return "repeat"
        case .shuffle:    return "shuffle"
        }
    }

    /// 点一下切到下一个模式
    var next: PlayMode {
        let all = PlayMode.allCases
        guard let index = all.firstIndex(of: self) else { return .sequential }
        return all[(index + 1) % all.count]
    }
}

enum CalendarViewMode: String, Codable, CaseIterable, Identifiable {
    case week
    case month

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .week: return "周视图"
        case .month: return "月视图"
        }
    }
}

enum TodayPlanSort: String, Codable, CaseIterable, Identifiable {
    case time
    case name

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .time: return "按创建时间"
        case .name: return "按名称"
        }
    }
}

// MARK: - 曲目

@Model
final class Track {
    var id: UUID
    var title: String
    var remotePath: String          // 网盘绝对路径（/apps/安泽听力宝/...）
    var fsID: String?               // 百度网盘 fs_id，在线播放必需
    var localFileName: String?      // 已下载时沙盒 Documents 下的文件名
    var duration: TimeInterval
    var fileSize: Int64
    var album: String?              // 网盘子目录名
    var addedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        remotePath: String,
        fsID: String? = nil,
        localFileName: String? = nil,
        duration: TimeInterval = 0,
        fileSize: Int64 = 0,
        album: String? = nil,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.remotePath = remotePath
        self.fsID = fsID
        self.localFileName = localFileName
        self.duration = duration
        self.fileSize = fileSize
        self.album = album
        self.addedAt = addedAt
    }

    var isDownloaded: Bool { localFileName != nil }
}

// MARK: - 熏听计划

@Model
final class Plan {
    var id: UUID
    var name: String
    var modeRaw: String
    var sourceAlbumPath: String?
    var trackIDs: [UUID]
    var totalDays: Int              // 0 表示听完即止
    var startDate: Date
    var endRuleRaw: String
    var isPaused: Bool
    var useDay30: Bool              // 是否开启第 30 天长期巩固
    var newPerDayRaw: Int?          // 艾宾浩斯：每天新学数量（可选，兼容旧数据）
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        mode: PlanMode = .manual,
        sourceAlbumPath: String? = nil,
        trackIDs: [UUID] = [],
        totalDays: Int = 14,
        startDate: Date = Date(),
        endRule: EndRule = .loop,
        isPaused: Bool = false,
        useDay30: Bool = false,
        newPerDay: Int = 3,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.modeRaw = mode.rawValue
        self.sourceAlbumPath = sourceAlbumPath
        self.trackIDs = trackIDs
        self.totalDays = totalDays
        self.startDate = startDate
        self.endRuleRaw = endRule.rawValue
        self.isPaused = isPaused
        self.useDay30 = useDay30
        self.newPerDayRaw = newPerDay
        self.createdAt = createdAt
    }

    var mode: PlanMode {
        get { PlanMode(rawValue: modeRaw) ?? .manual }
        set { modeRaw = newValue.rawValue }
    }

    /// 每天新学数量（艾宾浩斯分批用），旧数据缺省 3 首。
    var newPerDay: Int {
        get { max(newPerDayRaw ?? 3, 1) }
        set { newPerDayRaw = max(newValue, 1) }
    }

    var endRule: EndRule {
        get { EndRule(rawValue: endRuleRaw) ?? .loop }
        set { endRuleRaw = newValue.rawValue }
    }
}

/// manual 模式下某一天的曲目安排。
@Model
final class PlanDay {
    var id: UUID
    var planID: UUID
    var dayIndex: Int               // 从 1 开始
    var trackIDs: [UUID]
    var generatedDate: Date?

    init(
        id: UUID = UUID(),
        planID: UUID,
        dayIndex: Int,
        trackIDs: [UUID] = [],
        generatedDate: Date? = nil
    ) {
        self.id = id
        self.planID = planID
        self.dayIndex = dayIndex
        self.trackIDs = trackIDs
        self.generatedDate = generatedDate
    }
}

/// ebbinghaus 模式下，一首音频对应一条排期项。到期日在生成时一次性算好落库。
@Model
final class EbbinghausItem {
    var id: UUID
    var planID: UUID
    var trackID: UUID
    var learnDate: Date             // Day 0 = 首次新听日（按自然日零点对齐）
    var stageRaw: Int
    var dueDate: Date               // 到期日
    var statusRaw: String
    var completedAt: Date?

    init(
        id: UUID = UUID(),
        planID: UUID,
        trackID: UUID,
        learnDate: Date,
        stage: EbbinghausStage,
        dueDate: Date,
        status: ReviewStatus = .pending,
        completedAt: Date? = nil
    ) {
        self.id = id
        self.planID = planID
        self.trackID = trackID
        self.learnDate = learnDate
        self.stageRaw = stage.rawValue
        self.dueDate = dueDate
        self.statusRaw = status.rawValue
        self.completedAt = completedAt
    }

    var stage: EbbinghausStage {
        get { EbbinghausStage(rawValue: stageRaw) ?? .new }
        set { stageRaw = newValue.rawValue }
    }

    var status: ReviewStatus {
        get { ReviewStatus(rawValue: statusRaw) ?? .pending }
        set { statusRaw = newValue.rawValue }
    }

    var isNew: Bool { stage == .new }
}

/// 某一天的听单。孩子首页永远只渲染这一个数据源。
@Model
final class DailyPlan {
    var id: UUID
    var dateKey: String             // "yyyy-MM-dd"，本地日历
    var trackIDs: [UUID]
    var sourceRaw: String
    var planDayID: UUID?
    var ebbinghausItemIDs: [UUID]
    var temporaryTrackIDs: [UUID]   // 当天临时加听，不写回计划
    var completedTrackIDs: [UUID]

    init(
        id: UUID = UUID(),
        dateKey: String,
        trackIDs: [UUID] = [],
        source: DailyPlanSource = .manual,
        planDayID: UUID? = nil,
        ebbinghausItemIDs: [UUID] = [],
        temporaryTrackIDs: [UUID] = [],
        completedTrackIDs: [UUID] = []
    ) {
        self.id = id
        self.dateKey = dateKey
        self.trackIDs = trackIDs
        self.sourceRaw = source.rawValue
        self.planDayID = planDayID
        self.ebbinghausItemIDs = ebbinghausItemIDs
        self.temporaryTrackIDs = temporaryTrackIDs
        self.completedTrackIDs = completedTrackIDs
    }

    var source: DailyPlanSource {
        get { DailyPlanSource(rawValue: sourceRaw) ?? .manual }
        set { sourceRaw = newValue.rawValue }
    }
}

// MARK: - 听单（可建立多个，与熏听计划完全独立）

/// 一个可命名的听单。可建立多个，支持增删音频与排序。
@Model
final class Playlist {
    var id: UUID
    var name: String
    var trackIDs: [UUID]
    var createdAt: Date

    init(id: UUID = UUID(), name: String, trackIDs: [UUID] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.trackIDs = trackIDs
        self.createdAt = createdAt
    }
}

// MARK: - 每日任务项（首页「今日任务」执行态）

/// 某计划在某一天的一项听音任务。由 AppState 每天从计划展开生成，
/// 支持「昨日未完成顺延」——未完成的项会在次日继续显示并标记 isCarryOver。
@Model
final class DailyTaskItem {
    var id: UUID
    var dateKey: String             // "yyyy-MM-dd"
    var planID: UUID
    var trackID: UUID
    var statusRaw: String
    var order: Int                  // 当日排序
    var isCarryOver: Bool           // 是否昨日顺延而来
    var isNew: Bool                 // 是否新听（艾宾浩斯用）
    var stage: Int                  // 艾宾浩斯阶段（0=新听）
    var createdAt: Date

    init(
        id: UUID = UUID(),
        dateKey: String,
        planID: UUID,
        trackID: UUID,
        status: TaskStatus = .pending,
        order: Int = 0,
        isCarryOver: Bool = false,
        isNew: Bool = true,
        stage: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.dateKey = dateKey
        self.planID = planID
        self.trackID = trackID
        self.statusRaw = status.rawValue
        self.order = order
        self.isCarryOver = isCarryOver
        self.isNew = isNew
        self.stage = stage
        self.createdAt = createdAt
    }

    var status: TaskStatus {
        get { TaskStatus(rawValue: statusRaw) ?? .pending }
        set { statusRaw = newValue.rawValue }
    }
}

// MARK: - 播放状态 / 事件 / 设置

@Model
final class PlaybackState {
    var trackID: UUID               // 主键
    var position: TimeInterval
    var rate: Float
    var aRatio: Double?             // AB 点用比例（0-1），切倍速不错位
    var bRatio: Double?
    var updatedAt: Date

    init(
        trackID: UUID,
        position: TimeInterval = 0,
        rate: Float = 1.0,
        aRatio: Double? = nil,
        bRatio: Double? = nil,
        updatedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.position = position
        self.rate = rate
        self.aRatio = aRatio
        self.bRatio = bRatio
        self.updatedAt = updatedAt
    }
}

@Model
final class PlayEvent {
    var id: UUID
    var trackID: UUID
    var startAt: Date
    var endAt: Date
    var playedDuration: TimeInterval
    var rate: Float
    var abRepeatCount: Int
    var completed: Bool

    init(
        id: UUID = UUID(),
        trackID: UUID,
        startAt: Date = Date(),
        endAt: Date = Date(),
        playedDuration: TimeInterval = 0,
        rate: Float = 1.0,
        abRepeatCount: Int = 0,
        completed: Bool = false
    ) {
        self.id = id
        self.trackID = trackID
        self.startAt = startAt
        self.endAt = endAt
        self.playedDuration = playedDuration
        self.rate = rate
        self.abRepeatCount = abRepeatCount
        self.completed = completed
    }
}

@Model
final class Settings {
    var dailyLimitMinutes: Int
    var sleepTimerMinutes: Int
    var parentalGateEnabled: Bool
    var gateAnswer: String
    var lastResetDateKey: String
    var playbackRateOptions: [Double]  // 倍速范围（家长门后可改）
    var isSimpleMode: Bool?            // 孩子端极简模式（可选，兼容旧数据）
    var calendarViewRaw: String?       // 日历视图：week / month
    var todayPlanSortRaw: String?      // 今日计划排序：time / name

    init(
        dailyLimitMinutes: Int = 20,
        sleepTimerMinutes: Int = 30,
        parentalGateEnabled: Bool = true,
        gateAnswer: String = "15",
        lastResetDateKey: String = "",
        playbackRateOptions: [Double] = [0.6, 0.8, 1.0, 1.2, 1.5],
        isSimpleMode: Bool = false,
        calendarView: CalendarViewMode = .week,
        todayPlanSort: TodayPlanSort = .time
    ) {
        self.dailyLimitMinutes = dailyLimitMinutes
        self.sleepTimerMinutes = sleepTimerMinutes
        self.parentalGateEnabled = parentalGateEnabled
        self.gateAnswer = gateAnswer
        self.lastResetDateKey = lastResetDateKey
        self.playbackRateOptions = playbackRateOptions
        self.isSimpleMode = isSimpleMode
        self.calendarViewRaw = calendarView.rawValue
        self.todayPlanSortRaw = todayPlanSort.rawValue
    }

    var calendarView: CalendarViewMode {
        get { CalendarViewMode(rawValue: calendarViewRaw ?? "week") ?? .week }
        set { calendarViewRaw = newValue.rawValue }
    }

    var todayPlanSort: TodayPlanSort {
        get { TodayPlanSort(rawValue: todayPlanSortRaw ?? "time") ?? .time }
        set { todayPlanSortRaw = newValue.rawValue }
    }
}
