import Foundation
import SwiftData
import SwiftUI
import Combine
import OSLog

// MARK: - 纯值快照
// 页面只渲染快照，不长期持有 SwiftData 对象，避免「删除计划 → 旧视图读已删除对象」闪退。

struct TaskItemSnapshot: Identifiable, Hashable {
    let id: String
    let trackID: UUID
    let title: String
    let duration: TimeInterval
    let status: TaskStatus
    let isNew: Bool
    let stage: Int
    let isCarryOver: Bool
}

struct TaskGroup: Identifiable {
    let planID: UUID
    let planName: String
    let modeName: String
    let dayIndex: Int
    let totalDays: Int
    let isPaused: Bool
    let items: [TaskItemSnapshot]

    var id: UUID { planID }
    var audioCount: Int { items.count }
    var totalDuration: TimeInterval { items.reduce(0) { $0 + $1.duration } }
    var doneCount: Int { items.filter { $0.status == .done }.count }
    var pendingCount: Int { items.filter { $0.status == .pending }.count }
    var allDone: Bool { items.allSatisfy { $0.status != .pending } }
}

struct PlanTrackSnapshot: Identifiable, Hashable {
    let id: UUID
    let title: String
    let duration: TimeInterval
    let isDownloaded: Bool
}

struct PlanEntrySnapshot: Identifiable, Hashable {
    let id: String
    let title: String
    let isNew: Bool
    let stage: Int
    let status: TaskStatus
    let isFuture: Bool
}

struct PlanDaySnapshot: Identifiable {
    let dayIndex: Int
    let date: Date
    let entries: [PlanEntrySnapshot]

    var id: Int { dayIndex }
    var newCount: Int { entries.filter { $0.isNew }.count }
    var reviewCount: Int { entries.count - newCount }
    var pendingCount: Int { entries.filter { $0.status == .pending }.count }
}

struct PlanSummary: Identifiable {
    let id: UUID
    let name: String
    let mode: PlanMode
    let endRule: EndRule
    let startDate: Date
    let totalDays: Int
    let currentDay: Int
    let isPaused: Bool
    let useDay30: Bool
    let newPerDay: Int
    let tracks: [PlanTrackSnapshot]
    let days: [PlanDaySnapshot]

    var trackCount: Int { tracks.count }
    var totalDuration: TimeInterval { tracks.reduce(0) { $0 + $1.duration } }
    var totalMinutes: Int { Int(totalDuration / 60) }
}

/// 日历圆点：有未完成任务 / 已全部完成
enum DayMark {
    case none, pending, done
}

/// 一路下载的来源信息。只活在内存里：够用来"继续下载"（重新取一次 dlink），
/// 重启后丢掉也无所谓 —— 没下完的文件本来就还不算已下载。
struct DownloadSource {
    let name: String        // 网盘里的文件名
    let path: String        // 网盘绝对路径
    let fsID: String        // 取下载链接要用
    let size: Int64         // 校验完整性要用
}

/// 一条"正在下载"的记录（资源页「下载中」列表的模型）
struct DownloadProgressItem: Identifiable, Equatable {
    /// 相对 Documents/Audio 的路径，形如 "Unit 1/a.mp3"（唯一标识，也是进度表的 key）
    let name: String
    let progress: Double
    var id: String { name }

    private var baseName: String { (name as NSString).lastPathComponent }

    /// 去掉目录与扩展名的标题，列表里比文件名好读
    var title: String {
        let value = (baseName as NSString).deletingPathExtension
        return value.isEmpty ? baseName : value
    }

    /// 所在的网盘文件夹（根目录为空串）
    var folder: String {
        let dir = (name as NSString).deletingLastPathComponent
        return dir == "." ? "" : dir
    }
}

/// 全局状态：把授权、网盘、播放器、听单、计划和每日任务串起来。
@MainActor
final class AppState: ObservableObject {
    let auth = BaiduAuth()
    lazy var netdisk: NetdiskService = NetdiskService(auth: auth)
    /// 核心播放器：正式播放听单 / 计划任务
    let audio = AudioEngine()
    /// 预览播放器：资源库点听，与核心播放完全隔离
    let preview = PreviewPlayer()

    @Published var selectedTab: Tab = .home

    // 底部 Tab 栏与播放条的收起/展开不再由 App 管：
    // 现在是原生 TabView 的 `tabBarMinimizeBehavior` + `tabViewBottomAccessory`，
    // 系统按页面滚动自己收放，任何页面（含二级页）都生效。

    @Published var showingPlayer = false
    @Published var currentTrackID: UUID?
    @Published var playQueue: [UUID] = []
    @Published var playQueueName: String = ""
    @Published var parentalGatePassed = false
    @Published var dailyListenedSeconds: TimeInterval = 0
    @Published var toastMessage: String?
    /// 正在准备音频（取地址 / 下载）
    @Published var preparing = false
    /// 0...1 下载进度，仅在 preparing 时有意义
    @Published var downloadProgress: Double = 0
    /// 播放失败时的中文原因（播放页展示）
    @Published var playFailure = ""
    /// 播放模式：单曲循环 / 顺序播放 / 随机播放（持久化到 UserDefaults）
    @Published var playMode: PlayMode = .sequential

    /// 每日额度用完后被拦下时的提示（全局 alert 绑定，ContentView / PlayerView 各挂一次）
    @Published var limitAlert = false
    /// 任务顺序变更的版本号。
    /// 「今天要听」改的是 `DailyTaskItem.order`，而计划页的 @Query 只观察 Plan，
    /// 必须显式发一次变更，否则拖完顺序界面不动（要等别的刷新才"跳"过来）。
    @Published private(set) var taskOrderVersion = 0

    private var context: ModelContext?
    private var saveCache: [UUID: Date] = [:]
    private var lastProgress: [UUID: TimeInterval] = [:]
    private var pendingSeconds: [UUID: TimeInterval] = [:]
    private var limitHandled = false
    private var dayMarks: [String: DayMark] = [:]
    /// 每路下载的来源（暂停后"继续"要用它重新取 dlink）。内存态，重启即失效 ——
    /// 没下完的文件本来也不会被当成"已下载"，重启后重新点下载即可。
    private var downloadSources: [String: DownloadSource] = [:]

    // MARK: 查询缓存
    //
    // 页面的 body 会反复调 `taskGroups` / `title(of:)` / `duration(of:)`。
    // SwiftData 每次 fetch 都要走一遍谓词求值 + 对象映射，一页几十条任务就是几十次查询；
    // 只要有任何 @Published 变化（今日时长、打卡、下载进度）整页就会重算一遍，
    // 主线程扛不住 —— 表现为"页面卡、输入法卡"。
    // 这里按「日期 + 数据版本」缓存快照，数据一变就整体作废、下次读重新算。
    private var taskGroupCache: [String: [TaskGroup]] = [:]
    private var trackInfoCache: [UUID: (title: String, duration: TimeInterval)] = [:]
    private var streakCache: Int?
    private var cancellables: Set<AnyCancellable> = []
    /// 本会话内已经"解码器验证通过"的文件名，避免每次播放都重新验一遍
    private var verifiedFiles: Set<String> = []
    /// 本会话内已经自动修过（删掉重下）的文件名，**每份最多一次**，防止死循环
    private var repairedFiles: Set<String> = []
    private let logger = Logger(subsystem: "com.anze.listening", category: "appstate")

    /// 本地音频缓存（下载 + 已下载管理）
    let cache = AudioCache.shared

    /// 底部导航：首页 / 资源 / 我的（计划与成绩不再占 Tab）
    enum Tab: Int, Identifiable {
        case home, resource, settings
        var id: Int { rawValue }
    }

    init() {
        if let raw = UserDefaults.standard.string(forKey: "playMode"),
           let mode = PlayMode(rawValue: raw) {
            playMode = mode
        }
        // auth / audio / preview / cache 都是嵌套的 ObservableObject。
        // 视图只 `@EnvironmentObject var app`，SwiftUI **不会**因为它们内部 @Published 变化而刷新，
        // 表现为"授权成功了但资源页还显示未连接"这类不同步。
        //
        // ⚠️ 但 `audio` 例外，**刻意不转发**：
        // AudioEngine 每 0.25 秒发布一次 `currentTime`（播放进度）。一旦把它的
        // objectWillChange 转给 AppState，就等于：**播放期间整个 App 每秒重算 4 轮 body**。
        // 而每个页面的 body 里还有几十次 SwiftData 查询（任务分组、曲名、时长……），
        // 结果是主线程被彻底压死 —— 页面滑不动、输入法打不出字、切页卡住，
        // 暂停（不再有 4Hz 的进度发布）立刻恢复。这就是「播放就卡死」的根因。
        //
        // 需要播放状态的视图（播放页、播放条、频谱动效）自己用 @ObservedObject 观察
        // `audio`，只让那一小块视图跟着进度刷新。
        //
        // auth / preview / cache 保留转发：它们的变更不是周期性的，
        // 且资源页的授权状态、下载进度确实需要全局知道。
        auth.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        preview.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        cache.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func configure(context: ModelContext) {
        self.context = context
        repairLegacyEbbinghaus()
        refreshTodayTasks()
        loadDailySeconds()
        migrateDownloadsIntoFolders()
        restoreLastSession()

        audio.onSleepTimerFired = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.audio.pause()
                if let id = self.currentTrackID { self.flushPlayEvent(trackID: id, completed: false) }
                self.toast("已到定时时间，暂停播放")
            }
        }
        audio.onNextTrack = { [weak self] in
            Task { @MainActor in self?.playNext() }
        }
        audio.onPreviousTrack = { [weak self] in
            Task { @MainActor in self?.playPrevious() }
        }
        // 冷启动恢复了"上次播放"的记录，但播放器里还没有音频。
        // 这时点悬浮窗/播放页的播放键，应该按记录把这首重新加载起来。
        audio.onRequestReload = { [weak self] in
            Task { @MainActor in
                guard let self, let id = self.currentTrackID else { return }
                await self.play(trackID: id,
                                queue: self.playQueue,
                                queueName: self.playQueueName,
                                openPlayer: false)
            }
        }
        // 每日限额的总闸：交给播放器自己守，因为能出声的入口不止 AppState 一个
        // （播放条按钮、锁屏遥控、打断结束、静音自愈、AB 复读都会直接 resume）。
        // 这些路径没有界面提示，孩子换个入口就能把额度"点回来"。
        audio.playbackAllowed = { [weak self] in
            !(self?.isDailyLimitReached ?? false)
        }
        audio.onPlaybackBlocked = { [weak self] in
            self?.showLimitNotice()
        }
        // 播放器报错：**每份文件最多自动修一次**（删掉重下），之后再失败就只提示。
        // 之所以敢自动修：下载路径已经保证"系统解码器能打开才落盘"，
        // 所以"验过还能失败"只可能是文件在磁盘上被破坏，重下这一次必然能好；
        // 而"每份最多一次"这条硬限制彻底堵死了旧版"删-下-删"的死循环。
        audio.onPlaybackError = { [weak self] message, fileSuspect in
            Task { @MainActor in
                guard let self else { return }
                guard fileSuspect, let id = self.currentTrackID else {
                    self.toast("播放失败：\(message)")
                    return
                }
                let key = self.track(byID: id)?.localFileName ?? ""
                if !key.isEmpty, !self.repairedFiles.contains(key) {
                    self.repairedFiles.insert(key)
                    self.verifiedFiles.remove((key as NSString).lastPathComponent)
                    self.toast("这份音频解不开，正在重新下载…")
                    await self.redownload(trackID: id)
                    return
                }
                self.toast("播放失败：\(message)")
            }
        }
    }

    /// 家长明确要求重新下载当前音频：删掉本地文件后重播。
    /// 只有这个入口会删缓存 —— 自动流程一律不删。
    func redownload(trackID: UUID) async {
        guard let track = self.track(byID: trackID) else { return }
        if let name = track.localFileName {
            cache.remove(fileName: name)
            track.localFileName = nil
            try? context?.save()
        }
        await play(trackID: trackID, queue: playQueue, queueName: playQueueName)
    }

    // MARK: - 基础查询

    func track(byID id: UUID) -> Track? {
        guard let context else { return nil }
        let d = FetchDescriptor<Track>(predicate: #Predicate { $0.id == id })
        return (try? context.fetch(d))?.first
    }

    func allTracks() -> [Track] {
        guard let context else { return [] }
        return (try? context.fetch(FetchDescriptor<Track>(sortBy: [SortDescriptor(\Track.addedAt, order: .reverse)]))) ?? []
    }

    private func title(of trackID: UUID) -> String {
        if let hit = trackInfoCache[trackID] { return hit.title }
        fillTrackCache(trackID)
        return trackInfoCache[trackID]?.title ?? "音频"
    }

    private func duration(of trackID: UUID) -> TimeInterval {
        if let hit = trackInfoCache[trackID] { return hit.duration }
        fillTrackCache(trackID)
        return trackInfoCache[trackID]?.duration ?? 0
    }

    /// 一次查询同时缓存曲名与时长 —— 两处都要用，不能各查一遍
    private func fillTrackCache(_ trackID: UUID) {
        let found = track(byID: trackID)
        trackInfoCache[trackID] = (found?.title ?? "音频", found?.duration ?? 0)
    }

    /// 任何写操作之后调用：查询缓存整体作废
    private func invalidateCaches() {
        taskGroupCache.removeAll(keepingCapacity: true)
        trackInfoCache.removeAll(keepingCapacity: true)
        streakCache = nil
    }

    /// 网盘文件转成 local Track（不下载也能加入听单/计划）
    @discardableResult
    func track(for file: NetdiskFile) -> Track {
        invalidateCaches()
        let remotePath = file.path
        if let context,
           let found = (try? context.fetch(FetchDescriptor<Track>(
               predicate: #Predicate { $0.remotePath == remotePath }
           )))?.first {
            if found.fsID == nil { found.fsID = file.id }
            if found.title != file.name { found.title = file.name }
            if found.fileSize != file.size { found.fileSize = file.size }
            try? context.save()
            return found
        }

        let album = ((file.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let track = Track(
            title: file.name,
            remotePath: file.path,
            fsID: file.id,
            duration: Double(file.blockDuration ?? 0),
            fileSize: file.size,
            album: album.isEmpty ? nil : album
        )
        context?.insert(track)
        try? context?.save()
        return track
    }

    private func settings() -> Settings? {
        guard let context else { return nil }
        return (try? context.fetch(FetchDescriptor<Settings>()))?.first
    }

    // MARK: - 听单（多个，与计划独立）

    /// 音频是否已下载到本地（可播放）。听单/计划只收已下载的音频。
    func isPlayable(_ trackID: UUID) -> Bool {
        guard let track = track(byID: trackID), let name = track.localFileName else { return false }
        return cache.cachedURL(fileName: name) != nil
    }

    /// 已下载列表（听单/计划的选曲来源）
    func downloadedTracks() -> [Track] {
        allTracks().filter { track in
            guard let name = track.localFileName else { return false }
            return cache.cachedURL(fileName: name) != nil
        }
    }

    func allPlaylists() -> [Playlist] {
        guard let context else { return [] }
        return (try? context.fetch(FetchDescriptor<Playlist>(sortBy: [SortDescriptor(\Playlist.createdAt, order: .forward)]))) ?? []
    }

    @discardableResult
    func createPlaylist(name: String = "我的听单") -> Playlist {
        let playlist = Playlist(name: name)
        context?.insert(playlist)
        try? context?.save()
        toast("已创建听单「\(name)」")
        return playlist
    }

    func deletePlaylist(_ playlist: Playlist) {
        guard let context else { return }
        context.delete(playlist)
        try? context.save()
        toast("听单已删除")
    }

    func renamePlaylist(_ playlist: Playlist, name: String) {
        playlist.name = name
        try? context?.save()
    }

    func playlistTracks(_ playlist: Playlist) -> [Track] {
        playlist.trackIDs.compactMap { track(byID: $0) }
    }

    func addToPlaylist(_ playlist: Playlist, trackIDs: [UUID]) {
        // 规则：只有已下载到本地的音频才能进听单
        let playable = trackIDs.filter { isPlayable($0) }
        guard !playable.isEmpty else {
            toast("只能加入已下载的音频，请先在资源页下载")
            return
        }
        var added = 0
        for id in playable where !playlist.trackIDs.contains(id) {
            playlist.trackIDs.append(id)
            added += 1
        }
        try? context?.save()
        toast(added > 0 ? "已加入「\(playlist.name)」\(added) 首" : "这些音频已经在听单里了")
    }

    func removeFromPlaylist(_ playlist: Playlist, trackID: UUID) {
        playlist.trackIDs.removeAll { $0 == trackID }
        try? context?.save()
    }

    func moveInPlaylist(_ playlist: Playlist, from offsets: IndexSet, to destination: Int) {
        playlist.trackIDs.move(fromOffsets: offsets, toOffset: destination)
        try? context?.save()
    }

    /// 音频是否已在任意听单（资源库防重复标识）
    func isTrackInAnyPlaylist(_ trackID: UUID) -> Bool {
        allPlaylists().contains { $0.trackIDs.contains(trackID) }
    }

    // MARK: - 计划（多个）

    func allPlans() -> [Plan] {
        guard let context else { return [] }
        return (try? context.fetch(FetchDescriptor<Plan>(sortBy: [SortDescriptor(\Plan.createdAt, order: .forward)]))) ?? []
    }

    func planTracks(_ plan: Plan) -> [Track] {
        plan.trackIDs.compactMap { track(byID: $0) }
    }

    /// 音频是否已在任意计划（资源库防重复标识）
    func isTrackInAnyPlan(_ trackID: UUID) -> Bool {
        allPlans().contains { $0.trackIDs.contains(trackID) }
    }

    /// 按设置排序的计划列表（首页今日任务用）
    func sortedPlans() -> [Plan] {
        let plans = allPlans()
        switch settings()?.todayPlanSort ?? .time {
        case .time: return plans
        case .name: return plans.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// 计划列表快照（计划页渲染用，含每日编排预览）
    func planSummaries() -> [PlanSummary] {
        sortedPlans().map { planSummary($0) }
    }

    func planSummary(id: UUID) -> PlanSummary? {
        guard let plan = allPlans().first(where: { $0.id == id }) else { return nil }
        return planSummary(plan)
    }

    private func planSummary(_ plan: Plan) -> PlanSummary {
        let trackSnaps = plan.trackIDs.map {
            PlanTrackSnapshot(id: $0, title: title(of: $0), duration: duration(of: $0),
                              isDownloaded: isPlayable($0))
        }
        return PlanSummary(
            id: plan.id,
            name: plan.name,
            mode: plan.mode,
            endRule: plan.endRule,
            startDate: DateUtil.startOfDay(plan.startDate),
            totalDays: max(plan.totalDays, 1),
            currentDay: PlanEngine.currentDayIndex(plan: plan),
            isPaused: plan.isPaused,
            useDay30: plan.useDay30,
            newPerDay: plan.newPerDay,
            tracks: trackSnaps,
            days: planDayPreviews(plan)
        )
    }

    /// 每日编排预览：艾宾浩斯按到期日分组，手动按 PlanDay 分组
    private func planDayPreviews(_ plan: Plan) -> [PlanDaySnapshot] {
        guard let context else { return [] }
        let today = DateUtil.startOfDay(Date())
        let pid = plan.id

        // 当天的任务记录（有就按它的 `order` 排 —— 家长长按拖动改的就是这个字段）
        var storedByKey: [String: [DailyTaskItem]] = [:]
        for task in allTaskItems() where task.planID == pid {
            storedByKey[task.dateKey, default: []].append(task)
        }
        let ordered: ([DailyTaskItem]) -> [DailyTaskItem] = { list in
            list.sorted { a, b in
                if a.isCarryOver != b.isCarryOver { return !a.isCarryOver }
                return a.order < b.order
            }
        }
        /// 已落库的任务 → 条目。**id 用任务自己的 UUID**，
        /// 这样拖动时身份稳定（用 "天-序号" 的话，一改顺序 id 就全变了）。
        let entryFromTask: (DailyTaskItem, Bool) -> PlanEntrySnapshot = { item, future in
            PlanEntrySnapshot(
                id: item.id.uuidString,
                title: self.title(of: item.trackID),
                isNew: item.isNew,
                stage: item.stage,
                status: item.status,
                isFuture: future
            )
        }

        if plan.mode == .ebbinghaus {
            let desc = FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid })
            let items = (try? context.fetch(desc)) ?? []
            var buckets: [String: [EbbinghausItem]] = [:]
            for item in items {
                buckets[DateUtil.key(item.dueDate), default: []].append(item)
            }
            let start = DateUtil.startOfDay(plan.startDate)
            return buckets.keys.compactMap { key -> PlanDaySnapshot? in
                guard let list = buckets[key], let first = list.first else { return nil }
                let dayIndex = DateUtil.daysBetween(start, first.dueDate) + 1
                let date = DateUtil.startOfDay(first.dueDate)
                let isFuture = date > today
                let stored = ordered(storedByKey[key] ?? [])
                let entries: [PlanEntrySnapshot]
                if stored.isEmpty {
                    entries = list.sorted { a, b in
                        if a.isNew != b.isNew { return !a.isNew }
                        return a.stageRaw < b.stageRaw
                    }.map { item in
                        PlanEntrySnapshot(
                            id: item.id.uuidString,
                            title: self.title(of: item.trackID),
                            isNew: item.isNew,
                            stage: item.stageRaw,
                            status: Self.taskStatus(from: item.status),
                            isFuture: isFuture
                        )
                    }
                } else {
                    entries = stored.map { entryFromTask($0, isFuture) }
                }
                return PlanDaySnapshot(dayIndex: dayIndex, date: date, entries: entries)
            }
            .sorted { $0.dayIndex < $1.dayIndex }
        }

        let dayDesc = FetchDescriptor<PlanDay>(predicate: #Predicate { $0.planID == pid })
        let days = ((try? context.fetch(dayDesc)) ?? []).sorted { $0.dayIndex < $1.dayIndex }
        return days.map { day in
            let date = DateUtil.dateForDay(day.dayIndex, startDate: plan.startDate)
            let isFuture = DateUtil.startOfDay(date) > today
            let stored = ordered(storedByKey[DateUtil.key(date)] ?? [])
            var entries: [PlanEntrySnapshot]
            if stored.isEmpty {
                entries = day.trackIDs.enumerated().map { idx, tid in
                    PlanEntrySnapshot(
                        id: "\(day.id.uuidString)-\(idx)",
                        title: self.title(of: tid),
                        isNew: true,
                        stage: 0,
                        status: .pending,
                        isFuture: isFuture
                    )
                }
            } else {
                // 有任务记录就以记录为准：顺序、状态都跟「今天要听」的拖动一致
                entries = stored.map { entryFromTask($0, isFuture) }
                // 编排里有、但还没生成任务记录的（极少见）按原顺序补在后面
                let covered = Set(stored.map { $0.trackID })
                entries += day.trackIDs.filter { !covered.contains($0) }.map { tid in
                    PlanEntrySnapshot(id: "\(day.id.uuidString)-\(tid.uuidString)",
                                      title: self.title(of: tid),
                                      isNew: true, stage: 0, status: .pending, isFuture: isFuture)
                }
            }
            return PlanDaySnapshot(dayIndex: day.dayIndex, date: DateUtil.startOfDay(date), entries: entries)
        }
    }

    /// 「今天要听」长按拖动之后保存新顺序。
    ///
    /// 只改 `DailyTaskItem.order`：首页分组、今日播放队列、计划页「今天要听」读的是同一个字段，
    /// 改一处三处都跟着变。手动编排的 `PlanDay.trackIDs` 不用动 ——
    /// 今天的任务记录已经生成，重新生成时才会读编排，而重排只发生在"今天"。
    func moveTodayTasks(planID: UUID, from source: Int, to destination: Int) {
        guard let context else { return }
        let key = DateUtil.key(Date())
        var items = taskItems(dateKey: key, planID: planID).sorted { a, b in
            if a.isCarryOver != b.isCarryOver { return !a.isCarryOver }
            return a.order < b.order
        }
        guard source >= 0, source < items.count else { return }
        let moved = items.remove(at: source)
        items.insert(moved, at: min(max(destination, 0), items.count))
        for (index, item) in items.enumerated() { item.order = index }
        try? context.save()
        invalidateCaches()
        taskOrderVersion += 1
    }

    private static func taskStatus(from status: ReviewStatus) -> TaskStatus {
        switch status {
        case .done, .mastered: return .done
        case .skipped: return .skipped
        case .pending: return .pending
        }
    }

    /// 删除计划：按 id 从数据库取，先把子表清干净再删主表；页面用的是快照，不会读到失效对象。
    func deletePlan(planID: UUID) {
        invalidateCaches()
        guard let context else { return }
        let pid = planID
        guard let plan = allPlans().first(where: { $0.id == pid }) else { return }
        let planName = plan.name

        let days = (try? context.fetch(FetchDescriptor<PlanDay>(predicate: #Predicate { $0.planID == pid }))) ?? []
        let items = (try? context.fetch(FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
        let taskItems = (try? context.fetch(FetchDescriptor<DailyTaskItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
        for day in days { context.delete(day) }
        for item in items { context.delete(item) }
        for task in taskItems { context.delete(task) }
        context.delete(plan)
        try? context.save()

        if playQueueName == planName { playQueueName = "" }
        rebuildDayMarks()
        toast("计划已删除")
    }

    func togglePlanPaused(planID: UUID) {
        invalidateCaches()
        guard let plan = allPlans().first(where: { $0.id == planID }) else { return }
        plan.isPaused.toggle()
        try? context?.save()
        refreshTodayTasks()
        toast(plan.isPaused ? "计划已暂停" : "计划已恢复")
    }

    func togglePlanPaused(_ plan: Plan) {
        togglePlanPaused(planID: plan.id)
    }

    // MARK: - 任务展开（按天）

    /// 兼容历史版本：旧逻辑把所有音频都排在第 1 天新听，
    /// 这里按「每天新学 N 首」重新分批，并保留已完成的复习状态。
    private func repairLegacyEbbinghaus() {
        guard let context else { return }
        for plan in allPlans() where plan.mode == .ebbinghaus {
            guard plan.trackIDs.count > max(plan.newPerDay, 1) else { continue }
            let pid = plan.id
            let old = (try? context.fetch(FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
            guard !old.isEmpty else { continue }
            let learnKeys = Set(old.map { DateUtil.key($0.learnDate) })
            // 已经有多个新听日 → 说明是新排期，不用修
            guard learnKeys.count <= 1 else { continue }

            var statusMap: [String: ReviewStatus] = [:]
            for item in old where item.status != .pending {
                statusMap["\(item.trackID.uuidString)-\(item.stageRaw)"] = item.status
            }
            for item in old { context.delete(item) }
            let tasks = (try? context.fetch(FetchDescriptor<DailyTaskItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
            for task in tasks where task.status == .pending { context.delete(task) }

            let rebuilt = PlanEngine.buildEbbinghausBatched(
                planID: pid,
                trackIDs: plan.trackIDs,
                startDate: DateUtil.startOfDay(plan.startDate),
                newPerDay: plan.newPerDay,
                useDay30: plan.useDay30
            )
            for item in rebuilt {
                if let st = statusMap["\(item.trackID.uuidString)-\(item.stageRaw)"], st != .pending {
                    item.status = st
                    item.completedAt = Date()
                }
                context.insert(item)
            }
            plan.totalDays = PlanEngine.ebbinghausTotalDays(trackCount: plan.trackIDs.count,
                                                           newPerDay: plan.newPerDay,
                                                           useDay30: plan.useDay30)
        }
        try? context.save()
    }

    private struct ScheduleEntry {
        let trackID: UUID
        let isNew: Bool
        let stage: Int
        let status: TaskStatus
    }

    /// 某个计划在某天的排期（不落库，用于日历/未来日期预览）
    private func scheduleEntries(plan: Plan, on date: Date) -> [ScheduleEntry] {
        guard let context else { return [] }
        let start = DateUtil.startOfDay(plan.startDate)
        let target = DateUtil.startOfDay(date)
        guard target >= start else { return [] }
        let pid = plan.id

        switch plan.mode {
        case .manual:
            let total = max(plan.totalDays, 1)
            let elapsed = DateUtil.daysBetween(start, target) + 1
            var index = elapsed
            switch plan.endRule {
            case .loop: index = ((elapsed - 1) % total) + 1
            case .holdOnLast: index = min(elapsed, total)
            case .nextPlan: index = elapsed
            }
            let dayIndex = index
            let desc = FetchDescriptor<PlanDay>(predicate: #Predicate { $0.planID == pid && $0.dayIndex == dayIndex })
            guard let day = (try? context.fetch(desc))?.first else { return [] }
            return day.trackIDs.map { ScheduleEntry(trackID: $0, isNew: true, stage: 0, status: .pending) }

        case .ebbinghaus:
            let key = DateUtil.key(target)
            let desc = FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid })
            let all = (try? context.fetch(desc)) ?? []
            return all.filter { DateUtil.key($0.dueDate) == key }
                .sorted { a, b in
                    if a.isNew != b.isNew { return !a.isNew }
                    return a.stageRaw < b.stageRaw
                }
                .map { ScheduleEntry(trackID: $0.trackID, isNew: $0.isNew, stage: $0.stageRaw,
                                     status: Self.taskStatus(from: $0.status)) }
        }
    }

    /// 每天首次进入时把各计划的今日任务展开成 DailyTaskItem，并把昨日未完成顺延过来。
    func refreshTodayTasks() {
        invalidateCaches()
        guard let context else { return }
        let today = Date()
        let todayKey = DateUtil.key(today)

        for plan in allPlans() where !plan.isPaused {
            generateTaskItems(plan: plan, date: today)
        }

        // 昨天未完成 → 今天补一条 carryOver（只补昨天，不再堆积更早的）
        let yesterdayKey = DateUtil.key(DateUtil.addingDays(-1, to: today))
        let yesterdayPending = allTaskItems().filter { $0.dateKey == yesterdayKey && $0.status == .pending }
        for old in yesterdayPending {
            let todayHasIt = taskItems(dateKey: todayKey, planID: old.planID).contains { $0.trackID == old.trackID }
            if !todayHasIt {
                let carry = DailyTaskItem(
                    dateKey: todayKey,
                    planID: old.planID,
                    trackID: old.trackID,
                    order: 1000,
                    isCarryOver: true,
                    isNew: old.isNew,
                    stage: old.stage
                )
                context.insert(carry)
            }
        }

        try? context.save()
        rebuildDayMarks()
    }

    private func generateTaskItems(plan: Plan, date: Date) {
        invalidateCaches()
        guard let context else { return }
        let key = DateUtil.key(date)
        if !taskItems(dateKey: key, planID: plan.id).isEmpty { return }
        let entries = scheduleEntries(plan: plan, on: date).filter { $0.status == .pending }
        for (index, entry) in entries.enumerated() {
            context.insert(DailyTaskItem(dateKey: key, planID: plan.id, trackID: entry.trackID,
                                         order: index, isNew: entry.isNew, stage: entry.stage))
        }
        try? context.save()
    }

    /// 某天的任务分组（快照）。有落库记录就按记录显示，没有就按排期预览。
    func taskGroups(on date: Date) -> [TaskGroup] {
        guard context != nil else { return [] }
        let key = DateUtil.key(date)
        // 首页一帧里会命中三四次（统计数字、队列、列表本身），必须命中缓存
        if let cached = taskGroupCache[key] { return cached }
        let stored = allTaskItems().filter { $0.dateKey == key }
        var result: [TaskGroup] = []

        for plan in sortedPlans() {
            let mine = stored.filter { $0.planID == plan.id }
            var items: [TaskItemSnapshot] = []

            if mine.isEmpty {
                guard !plan.isPaused else { continue }
                let scheduled = scheduleEntries(plan: plan, on: date)
                items = scheduled.enumerated().map { idx, entry in
                    TaskItemSnapshot(
                        id: "\(key)-\(plan.id.uuidString)-\(entry.trackID.uuidString)-\(idx)",
                        trackID: entry.trackID,
                        title: title(of: entry.trackID),
                        duration: duration(of: entry.trackID),
                        status: entry.status,
                        isNew: entry.isNew,
                        stage: entry.stage,
                        isCarryOver: false
                    )
                }
            } else {
                items = mine.sorted { a, b in
                    if a.isCarryOver != b.isCarryOver { return !a.isCarryOver }
                    return a.order < b.order
                }.map { item in
                    TaskItemSnapshot(
                        id: item.id.uuidString,
                        trackID: item.trackID,
                        title: title(of: item.trackID),
                        duration: duration(of: item.trackID),
                        status: item.status,
                        isNew: item.isNew,
                        stage: item.stage,
                        isCarryOver: item.isCarryOver
                    )
                }
            }

            guard !items.isEmpty else { continue }
            result.append(TaskGroup(
                planID: plan.id,
                planName: plan.name,
                modeName: plan.mode.displayName,
                dayIndex: PlanEngine.currentDayIndex(plan: plan, today: date),
                totalDays: max(plan.totalDays, 1),
                isPaused: plan.isPaused,
                items: items
            ))
        }
        taskGroupCache[key] = result
        return result
    }

    func todayTaskGroups() -> [TaskGroup] {
        taskGroups(on: Date())
    }

    func allTaskItems() -> [DailyTaskItem] {
        guard let context else { return [] }
        return (try? context.fetch(FetchDescriptor<DailyTaskItem>())) ?? []
    }

    func taskItems(dateKey: String, planID: UUID? = nil) -> [DailyTaskItem] {
        guard context != nil else { return [] }
        let all = allTaskItems().filter { $0.dateKey == dateKey }
        guard let planID else { return all }
        return all.filter { $0.planID == planID }
    }

    func todayTaskItems() -> [DailyTaskItem] {
        taskItems(dateKey: DateUtil.key(Date()))
    }

    /// 某天的播放队列（去重、保序）
    func queueIDs(on date: Date) -> [UUID] {
        var result: [UUID] = []
        for group in taskGroups(on: date) {
            for item in group.items where !result.contains(item.trackID) {
                if item.status == .skipped { continue }
                result.append(item.trackID)
            }
        }
        return result
    }

    func todayQueue() -> [UUID] { queueIDs(on: Date()) }

    // MARK: - 打卡（只允许今天及以前）

    private func canCheck(dateKey: String) -> Bool {
        dateKey <= DateUtil.key(Date())
    }

    /// 打勾 / 取消打勾。未来的日期一律不允许。
    func toggleDone(dateKey: String, planID: UUID, trackID: UUID) {
        invalidateCaches()
        guard let context else { return }
        guard canCheck(dateKey: dateKey) else {
            toast("还没到这一天，不能提前打卡")
            return
        }
        guard let date = DateUtil.date(fromKey: dateKey) else { return }
        generateTaskItems(planID: planID, date: date)

        let existing = taskItems(dateKey: dateKey, planID: planID).first { $0.trackID == trackID }
        if let item = existing {
            item.status = item.status == .done ? .pending : .done
            try? context.save()
            if item.status == .done { markEbbinghausDone(trackID: trackID) }
        } else {
            let item = DailyTaskItem(dateKey: dateKey, planID: planID, trackID: trackID, status: .done)
            context.insert(item)
            try? context.save()
            markEbbinghausDone(trackID: trackID)
        }
        rebuildDayMarks()
    }

    private func generateTaskItems(planID: UUID, date: Date) {
        guard let plan = allPlans().first(where: { $0.id == planID }) else { return }
        generateTaskItems(plan: plan, date: date)
    }

    func skipTask(dateKey: String, planID: UUID, trackID: UUID) {
        invalidateCaches()
        guard let context else { return }
        guard canCheck(dateKey: dateKey) else {
            toast("还没到这一天，不能请假")
            return
        }
        guard let date = DateUtil.date(fromKey: dateKey) else { return }
        generateTaskItems(planID: planID, date: date)
        if let item = taskItems(dateKey: dateKey, planID: planID).first(where: { $0.trackID == trackID }) {
            item.status = .skipped
        } else {
            context.insert(DailyTaskItem(dateKey: dateKey, planID: planID, trackID: trackID, status: .skipped))
        }
        try? context.save()
        rebuildDayMarks()
    }

    func completeAllTasks(dateKey: String) {
        guard canCheck(dateKey: dateKey) else {
            toast("还没到这一天，不能提前打卡")
            return
        }
        for group in taskGroups(on: DateUtil.date(fromKey: dateKey) ?? Date()) {
            for item in group.items where item.status == .pending {
                toggleDone(dateKey: dateKey, planID: group.planID, trackID: item.trackID)
            }
        }
        toast("已全部打卡")
    }

    func skipAllTasks(dateKey: String) {
        guard canCheck(dateKey: dateKey) else {
            toast("还没到这一天，不能请假")
            return
        }
        for group in taskGroups(on: DateUtil.date(fromKey: dateKey) ?? Date()) {
            for item in group.items where item.status == .pending {
                skipTask(dateKey: dateKey, planID: group.planID, trackID: item.trackID)
            }
        }
        toast("已全部请假")
    }

    // MARK: - 日历标记

    func dayMark(_ key: String) -> DayMark {
        dayMarks[key] ?? .none
    }

    private func rebuildDayMarks() {
        guard let context else { return }
        var marks: [String: DayMark] = [:]
        for task in allTaskItems() {
            let current = marks[task.dateKey] ?? .none
            if task.status == .pending {
                marks[task.dateKey] = .pending
            } else if current == .none {
                marks[task.dateKey] = .done
            }
        }
        // 未来日期：按艾宾浩斯到期日 / 手动计划日期范围预标记（只标 pending）
        for plan in allPlans() where !plan.isPaused {
            if plan.mode == .ebbinghaus {
                let pid = plan.id
                let items = (try? context.fetch(FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
                for item in items where item.status == .pending {
                    marks[DateUtil.key(item.dueDate)] = .pending
                }
            } else {
                let total = max(plan.totalDays, 1)
                for dayIndex in 1...min(total, 120) {
                    let date = DateUtil.dateForDay(dayIndex, startDate: plan.startDate)
                    let key = DateUtil.key(date)
                    if marks[key] == nil { marks[key] = .pending }
                }
            }
        }
        dayMarks = marks
    }

    // MARK: - 加入计划

    /// 把音频加入某个计划：艾宾浩斯按每天新学数量重新分批排期，手动加到当前第 N 天。
    func addToPlan(planID: UUID, trackIDs: [UUID]) {
        guard let plan = allPlans().first(where: { $0.id == planID }) else { return }
        addToPlan(plan, trackIDs: trackIDs)
    }

    func addToPlan(_ plan: Plan, trackIDs: [UUID]) {
        invalidateCaches()
        guard let context else { return }
        // 规则：只有已下载到本地的音频才能进计划
        let trackIDs = trackIDs.filter { isPlayable($0) }
        guard !trackIDs.isEmpty else {
            toast("只能加入已下载的音频，请先在资源页下载")
            return
        }
        if plan.mode == .ebbinghaus {
            // 重新生成整份排期，保证新加的音频按「每天新学 N 首」继续往后排
            let pid = plan.id
            let old = (try? context.fetch(FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
            for item in old { context.delete(item) }

            var ids = plan.trackIDs
            for id in trackIDs where !ids.contains(id) { ids.append(id) }
            plan.trackIDs = ids
            let items = PlanEngine.buildEbbinghausBatched(
                planID: pid,
                trackIDs: ids,
                startDate: plan.startDate,
                newPerDay: plan.newPerDay,
                useDay30: plan.useDay30
            )
            for item in items { context.insert(item) }
            plan.totalDays = PlanEngine.ebbinghausTotalDays(trackCount: ids.count,
                                                           newPerDay: plan.newPerDay,
                                                           useDay30: plan.useDay30)
        } else {
            let dayIndex = PlanEngine.currentDayIndex(plan: plan)
            let pid = plan.id
            let desc = FetchDescriptor<PlanDay>(predicate: #Predicate { $0.planID == pid && $0.dayIndex == dayIndex })
            let day = (try? context.fetch(desc))?.first ?? PlanDay(planID: pid, dayIndex: dayIndex)
            if (try? context.fetch(desc))?.first == nil { context.insert(day) }
            for id in trackIDs where !day.trackIDs.contains(id) { day.trackIDs.append(id) }
            var ids = plan.trackIDs
            for id in trackIDs where !ids.contains(id) { ids.append(id) }
            plan.trackIDs = ids
        }
        try? context.save()
        refreshTodayTasks()
        toast("已加入「\(plan.name)」")
    }

    func removeFromPlan(planID: UUID, trackID: UUID) {
        guard let plan = allPlans().first(where: { $0.id == planID }) else { return }
        removeFromPlan(plan, trackID: trackID)
    }

    func removeFromPlan(_ plan: Plan, trackID: UUID) {
        invalidateCaches()
        guard let context else { return }
        let pid = plan.id
        let tid = trackID
        let days = (try? context.fetch(FetchDescriptor<PlanDay>(predicate: #Predicate { $0.planID == pid }))) ?? []
        for day in days { day.trackIDs.removeAll { $0 == tid } }
        plan.trackIDs.removeAll { $0 == tid }
        let items = (try? context.fetch(FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid && $0.trackID == tid }))) ?? []
        for item in items { context.delete(item) }
        let tasks = (try? context.fetch(FetchDescriptor<DailyTaskItem>(predicate: #Predicate { $0.planID == pid && $0.trackID == tid }))) ?? []
        for task in tasks { context.delete(task) }
        if plan.mode == .ebbinghaus {
            plan.totalDays = PlanEngine.ebbinghausTotalDays(trackCount: plan.trackIDs.count,
                                                           newPerDay: plan.newPerDay,
                                                           useDay30: plan.useDay30)
        }
        try? context.save()
        refreshTodayTasks()
        toast("已从计划移除")
    }

    func moveInPlan(planID: UUID, trackID: UUID, direction: Int) {
        guard let plan = allPlans().first(where: { $0.id == planID }) else { return }
        moveInPlan(plan, trackID: trackID, direction: direction)
    }

    func moveInPlan(_ plan: Plan, trackID: UUID, direction: Int) {
        invalidateCaches()
        guard let index = plan.trackIDs.firstIndex(of: trackID) else { return }
        let target = index + direction
        guard target >= 0, target < plan.trackIDs.count else { return }
        plan.trackIDs.swapAt(index, target)
        try? context?.save()
    }

    /// 标记「今天（或逾期）的这条复习」完成——不会给未来日期打卡。
    func markEbbinghausDone(trackID: UUID) {
        invalidateCaches()
        guard let context else { return }
        let tid = trackID
        let todayEnd = Calendar.current.date(byAdding: .day, value: 1, to: DateUtil.startOfDay(Date())) ?? Date()
        let desc = FetchDescriptor<EbbinghausItem>(
            predicate: #Predicate { $0.trackID == tid && $0.statusRaw == "pending" && $0.dueDate < todayEnd },
            sortBy: [SortDescriptor(\EbbinghausItem.dueDate, order: .forward)]
        )
        guard let item = (try? context.fetch(desc))?.first else { return }
        item.status = .done
        item.completedAt = Date()
        try? context.save()
    }

    func markEbbinghausMastered(trackID: UUID) {
        invalidateCaches()
        guard let context else { return }
        let tid = trackID
        let items = (try? context.fetch(FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.trackID == tid }))) ?? []
        for item in items where item.status != .mastered {
            item.status = .mastered
            item.completedAt = Date()
        }
        try? context.save()
        toast("已标记为掌握，这首不再进入复习")
    }

    // MARK: - 每日时长

    func loadDailySeconds() {
        guard let context else { return }
        let dayStart = DateUtil.startOfDay(Date())
        let desc = FetchDescriptor<PlayEvent>(predicate: #Predicate { event in
            event.startAt >= dayStart
        })
        let events = (try? context.fetch(desc)) ?? []
        dailyListenedSeconds = events.reduce(0) { $0 + $1.playedDuration }
        if dailyListenedSeconds < dailyLimitSeconds() { limitHandled = false }
    }

    func dailyLimitSeconds() -> TimeInterval {
        TimeInterval(max(settings()?.dailyLimitMinutes ?? 20, 1) * 60)
    }

    func remainingSeconds() -> TimeInterval {
        max(dailyLimitSeconds() - dailyListenedSeconds, 0)
    }

    /// 今天的额度是不是已经用完了。
    /// 用完就**任何音频都不能再出声**（不只是不自动续播），
    /// 手动点播放、锁屏点播放、单曲循环重播都一律拦下并给出提示。
    var isDailyLimitReached: Bool {
        dailyListenedSeconds >= dailyLimitSeconds()
    }

    /// 限额提示的正文（只在这里拼一次，两个弹窗共用）
    var limitAlertMessage: String {
        let limit = Int(dailyLimitSeconds() / 60)
        return "今天已经听满 \(limit) 分钟，音频暂时不能播放啦，明天再来吧。\n如果是家长想继续听，可以在「我的 → 设置 → 每日听力上限」里调整时长。"
    }

    /// 弹出"今天听够了"的提示
    func showLimitNotice() {
        limitAlert = true
    }

    /// 开始播放前的统一判定：额度用完就弹提示并返回 false。
    ///
    /// 所有**起播**入口都要过这里（`play` / `restartCurrent`）。
    /// 暂停、拖进度条、切播放模式不拦 —— 那些都不出声，拦了只会让人以为 App 卡住。
    @discardableResult
    func checkPlaybackAllowed() -> Bool {
        if isDailyLimitReached {
            showLimitNotice()
            return false
        }
        return true
    }

    private func flushPlayEvent(trackID: UUID, completed: Bool) {
        invalidateCaches()
        guard let context else { return }
        let seconds = pendingSeconds[trackID] ?? 0
        guard seconds > 0 else { return }
        let event = PlayEvent(
            trackID: trackID,
            playedDuration: seconds,
            rate: audio.rate,
            abRepeatCount: audio.abRepeatCount,
            completed: completed
        )
        context.insert(event)
        pendingSeconds[trackID] = 0
        try? context.save()
    }

    /// 把旧版平铺在 Audio 根目录的文件，搬进对应的网盘文件夹。
    ///
    /// 只做"没目录的旧文件"：新下载已经直接落在子目录里（见 `AudioCache.relativePath`）。
    /// 搬不动就留着 —— 读缓存有平铺兜底，播放不受影响，下次启动再试。
    private func migrateDownloadsIntoFolders() {
        guard let context else { return }
        let tracks = (try? context.fetch(FetchDescriptor<Track>())) ?? []
        var moved = 0
        for track in tracks {
            guard let local = track.localFileName else { continue }
            let relative = AudioCache.relativeName(local)
            // 已经在子目录里 / 名字里没目录 → 不用搬
            guard !relative.contains("/") else { continue }
            guard let source = AudioCache.cachedFileURL(fileName: relative) else { continue }
            // 后缀必须跟着**磁盘上真实那份**走：网盘登记的是 mp3，实际下到的可能是 m4a
            let target = AudioCache.resolvedFileName(
                AudioCache.relativePath(forName: track.title, remotePath: track.remotePath),
                withExtension: source.pathExtension
            )
            guard target != relative else { continue }
            do {
                try AudioCache.ensureFolder(for: target)
                let destination = AudioCache.directory.appendingPathComponent(target)
                if FileManager.default.fileExists(atPath: destination.path) {
                    // 目标已经有一份了（重复下载过），旧的那份直接丢掉
                    try? FileManager.default.removeItem(at: source)
                } else {
                    try FileManager.default.moveItem(at: source, to: destination)
                }
                track.localFileName = "Audio/" + target
                moved += 1
            } catch {
                logger.error("本地文件归位失败：\(relative, privacy: .public)")
            }
        }
        if moved > 0 {
            try? context.save()
            invalidateCaches()
            verifiedFiles.removeAll()
            logger.info("已把 \(moved) 个本地文件归入网盘目录")
        }
    }

    // MARK: - 播放控制

    /// 播放 / 暂停的统一入口（播放条、播放页大键、播放列表行都走这里）。
    ///
    /// 和直接调 `audio.toggle()` 的区别：**开始播放**要先过每日限额，
    /// 被拦下时返回 false 且已经弹过提示 —— 调用方据此撤掉"乐观态"，
    /// 否则图标会停在暂停/播放的反面，看着像卡住了。
    /// 暂停永远放行，不受限额影响。
    @discardableResult
    func togglePlayback() -> Bool {
        if audio.status != .playing, !checkPlaybackAllowed() { return false }
        audio.toggle()
        return true
    }

    /// 播放一首音频：本地已有文件直接播，没有就先下载（带进度）再播。
    /// 不再让 AVPlayer 直连百度 dlink——302 + 鉴权 header 极易失败，表现为
    /// "The operation could not be completed"、时长 0:00、完全没声音。
    func play(track: Track, queue: [UUID]? = nil, queueName: String = "") async {
        await play(trackID: track.id, queue: queue, queueName: queueName)
    }

    func play(trackID: UUID, queue: [UUID]? = nil, queueName: String = "", allowFallback: Bool = true,
              openPlayer: Bool = true) async {
        guard let context else { return }
        // 每日额度用完：一首都不许起播（包括从首页/资源页/播放列表点进来的）。
        // 拦截放在最前面，连下载都不发起 —— 反正听不了，别白耗流量。
        guard checkPlaybackAllowed() else { return }
        // 同一首正在下载时重复点击，直接忽略，避免重复下载
        if preparing && currentTrackID == trackID { return }
        guard let track = self.track(byID: trackID) else {
            toast("这首音频已失效，请从资源库重新添加")
            return
        }
        if let oldID = currentTrackID, oldID != trackID {
            flushPlayEvent(trackID: oldID, completed: false)
        }

        let title = track.title

        let stateDesc = FetchDescriptor<PlaybackState>(predicate: #Predicate { $0.trackID == trackID })
        let saved = (try? context.fetch(stateDesc))?.first
        let resume = saved?.position ?? 0
        let savedRate = saved?.rate ?? 1.0

        currentTrackID = trackID
        // 队列不能是空的、也不能不包含当前这首：
        // 顺序/随机播放"放完接下一首"完全依赖它，一旦这里漏了，
        // 表现就是"放完一首就停住，按下一首也没反应"。
        var resolvedQueue = queue ?? queueIDs(on: Date())
        if resolvedQueue.isEmpty { resolvedQueue = [trackID] }
        if !resolvedQueue.contains(trackID) { resolvedQueue.insert(trackID, at: 0) }
        playQueue = resolvedQueue
        playQueueName = queueName
        rememberLastSession(trackID: trackID)
        lastProgress[trackID] = resume
        pendingSeconds[trackID] = 0
        audio.currentTrackTitle = title
        audio.errorMessage = ""
        audio.isLoading = true
        if openPlayer { showingPlayer = true }   // 立刻进播放页，任何情况下都有反馈
        preparing = true
        playFailure = ""
        downloadProgress = 0

        do {
            let url = try await localFileURL(trackID: trackID) { [weak self] value in
                self?.downloadProgress = value
            }
            preparing = false
            audio.play(
                fileURL: url,
                title: title,
                resumeAt: resume,
                rate: savedRate,
                a: saved?.aRatio,
                b: saved?.bRatio,
                progress: { [weak self] position in
                    Task { @MainActor in self?.saveProgress(trackID: trackID, position: position) }
                },
                completion: { [weak self] in
                    Task { @MainActor in self?.handleCompletion(trackID: trackID) }
                }
            )
            prefetchNext(after: trackID)
        } catch {
            preparing = false
            let message = Self.friendlyMessage(error)
            playFailure = message
            audio.errorMessage = message
            audio.isLoading = false
            audio.status = .stopped
            toast(message)
        }
    }

    /// 本地可播放文件：命中缓存**可直接用**；否则下载（进度 0...1）。
    ///
    /// 这里的"校验"分两层，缺一不可：
    /// 1. `cache.cachedURL` 只做同步初筛（存在、够大、是音频容器）——供列表 UI 用；
    /// 2. `verifyLocalFile` 让系统解码器真的打开一次，**只有它能判断"这份文件能不能播"**。
    ///    旧版跳过了第 2 层，于是"下完的残片"会被当成已下载，一点播放就是 -11800。
    ///
    /// 校验不过 = 磁盘上这份是坏文件（同一份只验一次，结果缓存在内存里）→ 删掉重下。
    /// 因为下载路径已经保证"能解码才落盘"，所以这个重下绝不会陷入死循环。
    func localFileURL(trackID: UUID, onProgress: ((Double) -> Void)? = nil) async throws -> URL {
        guard let track = self.track(byID: trackID) else {
            throw NetdiskError.api("音频记录不存在")
        }
        if let name = track.localFileName, let cached = cache.cachedURL(fileName: name) {
            if await verifyLocalFile(cached) { return cached }
            // 旧版本下载器留下的残片：文件头正常、大小也够，系统却解不开
            cache.remove(fileName: name)
            if let fresh = self.track(byID: trackID) {
                fresh.localFileName = nil
                try? context?.save()
            }
        }
        guard let fsID = track.fsID, !fsID.isEmpty else {
            throw NetdiskError.api("缺少网盘标识，请从资源库重新添加")
        }
        let fileName = AudioCache.relativePath(forName: track.title, remotePath: track.remotePath)
        downloadSources[fileName] = DownloadSource(name: (track.remotePath as NSString).lastPathComponent,
                                                   path: track.remotePath,
                                                   fsID: fsID,
                                                   size: track.fileSize)
        let netdisk = self.netdisk
        let cachedAudio = try await cache.ensureLocal(
            fileName: fileName,
            expectedSize: track.fileSize,
            remoteURL: { try await netdisk.downloadLink(fsID: fsID) },
            onProgress: onProgress
        )
        if let fresh = self.track(byID: trackID) {
            fresh.localFileName = "Audio/" + cachedAudio.fileName
            try? context?.save()
        }
        verifiedFiles.insert(cachedAudio.fileName)
        return cachedAudio.url
    }

    /// 资源库试听用：把网盘文件落到本地再播，行为和正式播放一致。
    func localFileURL(forFile file: NetdiskFile, onProgress: ((Double) -> Void)? = nil) async throws -> URL {
        let fileName = AudioCache.relativePath(forName: file.name, remotePath: file.path)
        downloadSources[fileName] = DownloadSource(name: file.name, path: file.path,
                                                   fsID: file.id, size: file.size)
        if let cached = cache.cachedURL(fileName: fileName) {
            if await verifyLocalFile(cached) { return cached }
            cache.remove(fileName: fileName)
        }
        let netdisk = self.netdisk
        let cachedAudio = try await cache.ensureLocal(
            fileName: fileName,
            expectedSize: file.size,
            remoteURL: { try await netdisk.downloadLink(fsID: file.id) },
            onProgress: onProgress
        )
        let track = self.track(for: file)
        track.localFileName = "Audio/" + cachedAudio.fileName
        try? context?.save()
        verifiedFiles.insert(cachedAudio.fileName)
        return cachedAudio.url
    }

    /// 让系统解码器真的打开一次；同一份文件一个会话只验一次。
    private func verifyLocalFile(_ url: URL) async -> Bool {
        // key 用相对路径：同名文件可能在不同网盘目录下（Unit 1/a.mp3 与 Unit 2/a.mp3）
        let key = AudioCache.relativeName(for: url)
        if verifiedFiles.contains(key) { return true }
        let verdict = await AudioFileInspector.canDecode(url)
        if verdict.ok {
            verifiedFiles.insert(key)
            return true
        }
        logger.error("本地文件解码校验失败：\(key, privacy: .public) / \(verdict.detail, privacy: .public)")
        return false
    }

    /// 某个网盘文件当前是否正在下载（读全局进度，和播放条共用同一个来源）
    func downloadProgress(forFile file: NetdiskFile) -> Double? {
        cache.progressValue(forFile: AudioCache.relativePath(forName: file.name, remotePath: file.path))
    }

    /// 后台预取下一首，熏听切歌不用等
    private func prefetchNext(after trackID: UUID) {
        guard let index = playQueue.firstIndex(of: trackID), index + 1 < playQueue.count else { return }
        let next = playQueue[index + 1]
        guard let track = self.track(byID: next) else { return }
        if let name = track.localFileName, cache.cachedURL(fileName: name) != nil {
            // 只有本会话已验证过能解码的文件才跳过预取；没验过的顺手验一遍
            if verifiedFiles.contains(AudioCache.relativeName(name)) { return }
            Task { @MainActor in _ = try? await self.localFileURL(trackID: next) }
            return
        }
        guard track.fsID?.isEmpty == false else { return }
        let nextName = AudioCache.relativePath(forName: track.title, remotePath: track.remotePath)
        guard !cache.isDownloadingFile(nextName) else { return }
        Task { @MainActor in _ = try? await self.localFileURL(trackID: next) }
    }

    /// 把底层错误翻成家长看得懂的中文
    static func friendlyMessage(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "网络未连接"
            case NSURLErrorTimedOut: return "下载超时，请检查网络后重试"
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost: return "连接网盘失败"
            default: return "网络错误（\(ns.code)）"
            }
        }
        return "播放失败：\(ns.localizedDescription)"
    }

    /// 从听单播放
    func playPlaylist(_ playlist: Playlist, startingAt track: Track? = nil) async {
        let list = playlistTracks(playlist)
        guard let first = track ?? list.first else {
            toast("这个听单还是空的")
            return
        }
        await play(track: first, queue: list.map { $0.id }, queueName: playlist.name)
    }

    /// 从某天任务播放
    func playDay(startingAt trackID: UUID? = nil, date: Date = Date(), queueName: String = "今日任务") async {
        let q = queueIDs(on: date)
        guard let firstID = trackID ?? q.first else {
            toast("这一天还没有音频，去资源库加几首吧")
            return
        }
        await play(trackID: firstID, queue: q, queueName: queueName)
    }

    func playToday(startingAt track: Track? = nil) async {
        await playDay(startingAt: track?.id, date: Date(), queueName: "今日任务")
    }

    /// auto = true 表示一首放完自动接下一首，不主动弹出播放页
    func playNext(auto: Bool = false) {
        guard let currentID = currentTrackID else { return }
        // 队列意外为空：当成"只有这一首"，从头再来一遍，别停在结尾让家长以为坏了
        guard !playQueue.isEmpty, let nextID = nextTrackID(wrapping: true) else {
            restartCurrent(openPlayer: !auto)
            return
        }

        // 兜底：队列只有一首（或随机抽回自己）时**从开头重播**。
        // 旧版这里走的是 play(trackID:) → 读到"上次停在结尾"的续播位置 →
        // 一开播就再次触发结束 → 无限闪烁，正是家长看到的现象。
        if nextID == currentID {
            restartCurrent(openPlayer: !auto)
            return
        }
        Task { @MainActor in
            await self.play(trackID: nextID, queue: playQueue, queueName: playQueueName, openPlayer: !auto)
        }
    }

    func playPrevious() {
        guard !playQueue.isEmpty else { return }
        guard let previousID = previousTrackID() else { return }
        if previousID == currentTrackID {
            restartCurrent(openPlayer: true)
            return
        }
        Task { @MainActor in
            await self.play(trackID: previousID, queue: playQueue, queueName: playQueueName)
        }
    }

    /// 切模式：一个按钮循环切换，立刻持久化，下次启动还是这个模式
    @discardableResult
    func cyclePlayMode() -> PlayMode {
        playMode = playMode.next
        UserDefaults.standard.set(playMode.rawValue, forKey: "playMode")
        return playMode
    }

    /// 队列里的下一首。`wrapping` = 到队尾后回到第一首（顺序播放/列表循环）。
    private func nextTrackID(wrapping: Bool) -> UUID? {
        guard let first = playQueue.first else { return nil }
        if playMode == .shuffle {
            // 随机不重复当前这首，避免"随机"变成一直重播同一首
            if let currentID = currentTrackID, playQueue.count > 1 {
                return playQueue.filter { $0 != currentID }.randomElement()
            }
            return first
        }
        guard let currentID = currentTrackID,
              let index = playQueue.firstIndex(of: currentID) else {
            return first
        }
        if index + 1 < playQueue.count { return playQueue[index + 1] }
        return wrapping ? first : nil
    }

    private func previousTrackID() -> UUID? {
        guard let first = playQueue.first else { return nil }
        if playMode == .shuffle {
            if let currentID = currentTrackID, playQueue.count > 1 {
                return playQueue.filter { $0 != currentID }.randomElement()
            }
            return first
        }
        guard let currentID = currentTrackID,
              let index = playQueue.firstIndex(of: currentID) else {
            return first
        }
        if index > 0 { return playQueue[index - 1] }
        return playQueue.last
    }

    /// 从头重播当前这首：**不重建 AVPlayer、不重新下载**，所以不会闪。
    private func restartCurrent(openPlayer: Bool) {
        guard let id = currentTrackID else { return }
        guard checkPlaybackAllowed() else { return }
        resetSavedPosition(trackID: id)
        audio.restartFromBeginning()
        preparing = false
        if openPlayer { showingPlayer = true }
        prefetchNext(after: id)
    }

    /// 把续播位置清成 0。一首放完之后必须清：
    /// 否则下次再点它（或队列回绕到它）会从结尾"续播"，一秒就结束。
    private func resetSavedPosition(trackID: UUID) {
        lastProgress[trackID] = 0
        pendingSeconds[trackID] = 0
        saveCache[trackID] = nil
        guard let context else { return }
        let desc = FetchDescriptor<PlaybackState>(predicate: #Predicate { $0.trackID == trackID })
        guard let state = (try? context.fetch(desc))?.first else { return }
        state.position = 0
        state.updatedAt = Date()
        try? context.save()
    }

    // MARK: - 上次播放的记忆（冷启动恢复）

    /// 记住"上次在听哪一首、队列是什么"。只存 id，曲名等信息启动时从库里取。
    ///
    /// 为什么需要：`currentTrackID` 是内存里的状态，重启就没了，
    /// 于是悬浮窗变成空白 —— 家长第二天打开 App 会以为"记录被清掉了"。
    private func rememberLastSession(trackID: UUID) {
        let defaults = UserDefaults.standard
        defaults.set(trackID.uuidString, forKey: Self.lastTrackKey)
        defaults.set(playQueue.map { $0.uuidString }, forKey: Self.lastQueueKey)
        defaults.set(playQueueName, forKey: Self.lastQueueNameKey)
    }

    private static let lastTrackKey = "player.lastTrackID"
    private static let lastQueueKey = "player.lastQueue"
    private static let lastQueueNameKey = "player.lastQueueName"

    /// 启动时把上次的记录摆回来（**不自动播放**，只让悬浮窗和播放页有内容可显示）。
    /// 真正出声要等用户点播放 —— 那条路走 `audio.onRequestReload`。
    private func restoreLastSession() {
        guard currentTrackID == nil else { return }
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: Self.lastTrackKey),
              let id = UUID(uuidString: raw),
              let track = track(byID: id) else { return }

        let queue = (defaults.array(forKey: Self.lastQueueKey) as? [String])?
            .compactMap { UUID(uuidString: $0) } ?? []
        let position = savedPosition(of: id)

        currentTrackID = id
        playQueue = queue.contains(id) && !queue.isEmpty ? queue : [id]
        // 队列名留空时播放条会显示"正在加载"（因为播放器其实还没加载），
        // 这里给一句符合实情的说明，避免看起来像卡住了。
        playQueueName = defaults.string(forKey: Self.lastQueueNameKey) ?? "上次收听"
        if playQueueName.isEmpty { playQueueName = "上次收听" }
        lastProgress[id] = position

        audio.currentTrackTitle = track.title
        audio.duration = track.duration
        audio.currentTime = position
        audio.status = .paused
        audio.isLoading = false
        audio.errorMessage = ""
    }

    /// 上次听到哪儿了（还没加载播放器，界面上先显示出来）
    private func savedPosition(of trackID: UUID) -> TimeInterval {
        guard let context else { return 0 }
        let desc = FetchDescriptor<PlaybackState>(predicate: #Predicate { $0.trackID == trackID })
        return (try? context.fetch(desc))?.first?.position ?? 0
    }

    // MARK: - 正在下载

    /// 当前正在下载的音频（文件名 + 进度），资源页「下载中」用。
    /// 进度只有一个来源（AudioCache），所以从播放条触发的下载这里也看得到。
    var activeDownloads: [DownloadProgressItem] {
        cache.downloading.map { name in
            DownloadProgressItem(name: name, progress: cache.progress[name] ?? 0)
        }
        .sorted { a, b in
            if a.folder != b.folder { return a.folder < b.folder }
            return a.name < b.name
        }
    }

    /// 已暂停的下载（保留断点，可以继续或彻底取消）
    var pausedDownloads: [DownloadProgressItem] {
        cache.paused.map { name, value in
            DownloadProgressItem(name: name, progress: value)
        }
        .sorted { a, b in
            if a.folder != b.folder { return a.folder < b.folder }
            return a.name < b.name
        }
    }

    /// 暂停一路下载（保留断点）
    func pauseDownload(_ item: DownloadProgressItem) {
        cache.pauseDownload(item.name)
    }

    /// 取消正在下载的一路（进度归零，不留断点）
    func cancelDownload(_ item: DownloadProgressItem) {
        cache.cancelDownload(item.name)
        downloadSources[item.name] = nil
        toast("已取消「\(item.title)」")
    }

    /// 彻底丢掉一条已暂停记录
    func discardPausedDownload(_ item: DownloadProgressItem) {
        cache.discardPaused(item.name)
        downloadSources[item.name] = nil
    }

    /// 继续一路已暂停的下载：有断点就接着下，没有就从头来
    func resumeDownload(_ item: DownloadProgressItem) async {
        guard let source = downloadSources[item.name] else {
            cache.discardPaused(item.name)
            toast("这条下载记录已过期，请重新点下载")
            return
        }
        let file = NetdiskFile(id: source.fsID, name: source.name, path: source.path,
                               isDir: false, size: source.size, blockDuration: nil)
        do {
            _ = try await localFileURL(forFile: file)
        } catch let error as AudioCacheError where error.isUserAction {
            // 又暂停/取消了，不算失败
        } catch {
            toast("继续下载失败：\(Self.friendlyMessage(error))")
        }
    }

    /// 递归收集一个网盘文件夹里的全部音频（含子目录）。
    ///
    /// 资源页的「下载文件夹」用它把目录展开成文件清单 ——
    /// 下载仍然按单文件走，进度、校验、重试、断点全部复用同一套，
    /// 不需要另造一套"文件夹下载器"。
    func audioFiles(inFolder path: String, depth: Int = 0) async -> [NetdiskFile] {
        guard depth < 6 else { return [] }   // 防御：网盘里出现环或超深目录时不要炸栈
        let items: [NetdiskFile]
        do {
            items = try await netdisk.list(path: path)
        } catch {
            items = netdisk.cachedList(for: path)
        }
        var result: [NetdiskFile] = []
        for item in items {
            if item.isDir {
                result += await audioFiles(inFolder: item.path, depth: depth + 1)
            } else {
                result.append(item)
            }
        }
        return result
    }

    /// 某首音频所属的网盘目录（「已下载」按文件夹分组用）。
    /// 用 remotePath 算而不是本地落盘路径：旧版平铺下载的文件也能归到正确分组。
    func folderLabel(for track: Track) -> String {
        var relative = track.remotePath
        if relative.hasPrefix(BaiduConfig.rootPath) {
            relative = String(relative.dropFirst(BaiduConfig.rootPath.count))
        }
        let dir = (relative as NSString).deletingLastPathComponent
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return dir.isEmpty ? "根目录" : dir
    }

    private func handleCompletion(trackID: UUID) {
        invalidateCaches()
        flushPlayEvent(trackID: trackID, completed: true)
        markEbbinghausDone(trackID: trackID)
        let key = DateUtil.key(Date())
        for item in taskItems(dateKey: key) where item.trackID == trackID && item.status == .pending {
            item.status = .done
        }
        try? context?.save()
        rebuildDayMarks()
        if dailyListenedSeconds >= dailyLimitSeconds() {
            limitHandled = true
            showLimitNotice()
            return
        }
        // 这一首已经完整听完：它的续播位置归零。
        // 不清的话，"单曲循环"和"队列只有一首"都会从结尾续播 → 立刻又触发结束 → 闪。
        resetSavedPosition(trackID: trackID)

        switch playMode {
        case .repeatOne:
            restartCurrent(openPlayer: false)
        case .sequential, .shuffle:
            playNext(auto: true)
        }
    }

    private func saveProgress(trackID: UUID, position: TimeInterval) {
        guard let context else { return }
        let now = Date()
        // 3 秒落一次盘就够（SwiftData 写一次要走 SQLite 事务 + WAL）。
        // 以前是 1 秒一次，等于边播边每秒做一次磁盘写，主线程会被拖出顿挫；
        // 进度本来就是"下次从哪儿接着听"，差几秒无所谓。
        if let last = saveCache[trackID], now.timeIntervalSince(last) < 3 { return }
        saveCache[trackID] = now

        if let previous = lastProgress[trackID] {
            let delta = position - previous
            if delta > 0, delta < 5 {
                dailyListenedSeconds += delta
                pendingSeconds[trackID, default: 0] += delta
            }
        }
        lastProgress[trackID] = position

        if dailyListenedSeconds >= dailyLimitSeconds(), !limitHandled {
            limitHandled = true
            flushPlayEvent(trackID: trackID, completed: false)
            audio.pause()
            // 用弹窗而不是 toast：这一个是"不能再听了"的硬性告知，
            // 一闪而过的小字最容易被孩子忽略，然后一直点播放以为是坏了。
            showLimitNotice()
        }

        let desc = FetchDescriptor<PlaybackState>(predicate: #Predicate { $0.trackID == trackID })
        let fetched = (try? context.fetch(desc))?.first
        let state = fetched ?? PlaybackState(trackID: trackID)
        if fetched == nil { context.insert(state) }
        state.position = position
        state.rate = audio.rate
        state.aRatio = audio.aRatio
        state.bRatio = audio.bRatio
        state.updatedAt = now
        try? context.save()
    }

    // MARK: - 下载管理

    func deleteDownload(_ track: Track) {
        invalidateCaches()
        guard let local = track.localFileName,
              let url = NetdiskService.localURL(fileName: local) else { return }
        try? FileManager.default.removeItem(at: url)
        // 空掉的网盘目录一起收掉，否则「已下载」里会剩一堆空文件夹
        let relative = AudioCache.relativeName(local)
        AudioCache.pruneEmptyFolders(under: (relative as NSString).deletingLastPathComponent)
        track.localFileName = nil
        try? context?.save()
        toast("已删除本地文件")
    }

    // MARK: - 成就

    /// 连续熏听天数（今天没听也算断，从昨天往回数）
    var listeningStreak: Int {
        if let streakCache { return streakCache }
        guard let context else { return 0 }
        let events = (try? context.fetch(FetchDescriptor<PlayEvent>())) ?? []
        guard !events.isEmpty else { return 0 }
        var keys = Set(events.map { DateUtil.key($0.startAt) })
        let todayKey = DateUtil.key(Date())
        var cursor = Date()
        if !keys.contains(todayKey) {
            cursor = DateUtil.addingDays(-1, to: cursor)
            keys.remove(todayKey)
        }
        var count = 0
        while keys.contains(DateUtil.key(cursor)) {
            count += 1
            cursor = DateUtil.addingDays(-1, to: cursor)
        }
        streakCache = count
        return count
    }

    // MARK: - 提示

    func toast(_ message: String) {
        toastMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toastMessage == message { toastMessage = nil }
        }
    }
}
