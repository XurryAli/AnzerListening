import Foundation
import SwiftData
import SwiftUI

/// 今日任务分组（首页「今天任务」按计划展示）
struct TaskGroup: Identifiable {
    let plan: Plan
    let items: [DailyTaskItem]
    var id: UUID { plan.id }
    var audioCount: Int { items.count }
    var totalDuration: TimeInterval { items.reduce(0) { $0 + (trackDuration($1.trackID)) } }
    var doneCount: Int { items.filter { $0.status == .done }.count }
    var trackDuration: (UUID) -> TimeInterval = { _ in 0 }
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
    @Published var showingPlayer = false
    @Published var currentTrackID: UUID?
    @Published var playQueue: [UUID] = []
    @Published var playQueueName: String = ""
    @Published var parentalGatePassed = false
    @Published var dailyListenedSeconds: TimeInterval = 0
    @Published var toastMessage: String?

    private var context: ModelContext?
    private var saveCache: [UUID: Date] = [:]
    private var lastProgress: [UUID: TimeInterval] = [:]
    private var pendingSeconds: [UUID: TimeInterval] = [:]
    private var limitHandled = false

    /// 播放 tab 已移除：首页 / 计划 / 资源 / 成绩 / 我的
    enum Tab: Int, Identifiable {
        case home, plan, resource, stats, settings
        var id: Int { rawValue }
    }

    func configure(context: ModelContext) {
        self.context = context
        refreshTodayTasks()
        loadDailySeconds()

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
        audio.onPlaybackError = { [weak self] message in
            Task { @MainActor in
                guard let self, let id = self.currentTrackID, let track = self.track(byID: id) else { return }
                if track.localFileName != nil {
                    self.toast("播放失败：\(message)")
                    return
                }
                self.toast("在线播放失败，正在尝试下载本地播放…")
                Task { await self.downloadAndPlay(track: track) }
            }
        }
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

    /// 网盘文件转成 local Track（不下载也能加入听单/计划）
    @discardableResult
    func track(for file: NetdiskFile) -> Track {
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
        var added = 0
        for id in trackIDs where !playlist.trackIDs.contains(id) {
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

    func deletePlan(_ plan: Plan) {
        guard let context else { return }
        let pid = plan.id
        let days = (try? context.fetch(FetchDescriptor<PlanDay>(predicate: #Predicate { $0.planID == pid }))) ?? []
        let items = (try? context.fetch(FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
        let taskItems = (try? context.fetch(FetchDescriptor<DailyTaskItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
        for day in days { context.delete(day) }
        for item in items { context.delete(item) }
        for task in taskItems { context.delete(task) }
        context.delete(plan)
        try? context.save()
        toast("计划已删除")
    }

    func togglePlanPaused(_ plan: Plan) {
        plan.isPaused.toggle()
        try? context?.save()
        toast(plan.isPaused ? "计划已暂停" : "计划已恢复")
    }

    // MARK: - 每日任务展开与昨日顺延

    /// 每天首次进入时把各计划的今日任务展开成 DailyTaskItem，并把昨日未完成顺延过来。
    func refreshTodayTasks() {
        guard let context else { return }
        let today = Date()
        let todayKey = DateUtil.key(today)

        // 第一步：为每个未暂停的计划生成今日任务（若今日尚未生成）
        for plan in allPlans() where !plan.isPaused {
            let already = taskItems(dateKey: todayKey, planID: plan.id)
            if !already.isEmpty { continue }

            var entries: [(UUID, Bool, Int)] = [] // trackID, isNew, stage
            switch plan.mode {
            case .manual:
                let dayIndex = PlanEngine.currentDayIndex(plan: plan, today: today)
                let pid = plan.id
                let desc = FetchDescriptor<PlanDay>(
                    predicate: #Predicate { $0.planID == pid && $0.dayIndex == dayIndex }
                )
                if let day = (try? context.fetch(desc))?.first {
                    entries = day.trackIDs.map { ($0, true, 0) }
                }
            case .ebbinghaus:
                let due = PlanEngine.itemsDue(on: today, planID: plan.id, context: context)
                entries = due.map { ($0.trackID, $0.isNew, $0.stageRaw) }
            }

            for (index, entry) in entries.enumerated() {
                let item = DailyTaskItem(
                    dateKey: todayKey,
                    planID: plan.id,
                    trackID: entry.0,
                    order: index,
                    isNew: entry.1,
                    stage: entry.2
                )
                context.insert(item)
            }
        }

        // 第二步：昨日未完成顺延——历史 pending 且今日未安排同一首的，补一条 carryOver
        let overdue = allTaskItems().filter { $0.dateKey != todayKey && $0.status == .pending }
        for old in overdue {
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
    }

    func allTaskItems() -> [DailyTaskItem] {
        guard let context else { return [] }
        return (try? context.fetch(FetchDescriptor<DailyTaskItem>())) ?? []
    }

    func taskItems(dateKey: String, planID: UUID? = nil) -> [DailyTaskItem] {
        guard self.context != nil else { return [] }
        let all = allTaskItems().filter { $0.dateKey == dateKey }
        guard let planID else { return all }
        return all.filter { $0.planID == planID }
    }

    /// 今日全部任务项（含昨日顺延）
    func todayTaskItems() -> [DailyTaskItem] {
        taskItems(dateKey: DateUtil.key(Date()))
    }

    /// 今日任务按计划分组（首页「今天任务」）
    func todayTaskGroups() -> [TaskGroup] {
        let items = todayTaskItems()
        return sortedPlans().compactMap { plan in
            let groupItems = items.filter { $0.planID == plan.id }
                .sorted { a, b in
                    if a.isCarryOver != b.isCarryOver { return !a.isCarryOver }
                    return a.order < b.order
                }
            guard !groupItems.isEmpty else { return nil }
            var group = TaskGroup(plan: plan, items: groupItems)
            group.trackDuration = { [weak self] tid in self?.track(byID: tid)?.duration ?? 0 }
            return group
        }
    }

    /// 今日任务对应的播放队列（去重、保序）
    func todayQueue() -> [UUID] {
        var result: [UUID] = []
        for item in todayTaskItems().sorted(by: { $0.order < $1.order }) where !result.contains(item.trackID) {
            result.append(item.trackID)
        }
        return result
    }

    func completeTask(_ item: DailyTaskItem) {
        item.status = .done
        try? context?.save()
        // 艾宾浩斯同步完成
        let tid = item.trackID
        let pending = (try? context?.fetch(FetchDescriptor<EbbinghausItem>(
            predicate: #Predicate { $0.trackID == tid && $0.statusRaw == "pending" },
            sortBy: [SortDescriptor(\EbbinghausItem.stageRaw, order: .forward)]
        ))) ?? []
        if let eb = pending.first {
            eb.status = .done
            eb.completedAt = Date()
            try? context?.save()
        }
    }

    func skipTask(_ item: DailyTaskItem) {
        item.status = .skipped
        try? context?.save()
        toast("已请假")
    }

    func completeAllTasks(planID: UUID? = nil) {
        for item in todayTaskItems() where item.status == .pending {
            if let planID, item.planID != planID { continue }
            completeTask(item)
        }
        toast("已完成今日任务")
    }

    func skipAllTasks(planID: UUID? = nil) {
        for item in todayTaskItems() where item.status == .pending {
            if let planID, item.planID != planID { continue }
            item.status = .skipped
        }
        try? context?.save()
        toast("已全部请假")
    }

    // MARK: - 加入任务（计划 / 听单）

    /// 把音频加入某个计划： Ebbinhaus 生成排期，manual 加到当前第 N 天。
    func addToPlan(_ plan: Plan, trackIDs: [UUID]) {
        guard let context else { return }
        if plan.mode == .ebbinghaus {
            let items = PlanEngine.buildEbbinghaus(
                planID: plan.id,
                trackIDs: trackIDs,
                learnDate: Date(),
                useDay30: plan.useDay30
            )
            for item in items { context.insert(item) }
        } else {
            let dayIndex = PlanEngine.currentDayIndex(plan: plan)
            let pid = plan.id
            let desc = FetchDescriptor<PlanDay>(predicate: #Predicate { $0.planID == pid && $0.dayIndex == dayIndex })
            let day = (try? context.fetch(desc))?.first ?? PlanDay(planID: pid, dayIndex: dayIndex)
            if (try? context.fetch(desc))?.first == nil { context.insert(day) }
            for id in trackIDs where !day.trackIDs.contains(id) { day.trackIDs.append(id) }
        }
        var ids = plan.trackIDs
        for id in trackIDs where !ids.contains(id) { ids.append(id) }
        plan.trackIDs = ids
        try? context.save()
        refreshTodayTasks()
        toast("已加入「\(plan.name)」")
    }

    func removeFromPlan(_ plan: Plan, trackID: UUID) {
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
        try? context.save()
        toast("已从计划移除")
    }

    func moveInPlan(_ plan: Plan, trackID: UUID, direction: Int) {
        guard let index = plan.trackIDs.firstIndex(of: trackID) else { return }
        let target = index + direction
        guard target >= 0, target < plan.trackIDs.count else { return }
        plan.trackIDs.swapAt(index, target)
        try? context?.save()
    }

    func markEbbinghausDone(trackID: UUID) {
        guard let context else { return }
        let tid = trackID
        let desc = FetchDescriptor<EbbinghausItem>(
            predicate: #Predicate { $0.trackID == tid && $0.statusRaw == "pending" },
            sortBy: [SortDescriptor(\EbbinghausItem.stageRaw, order: .forward)]
        )
        guard let item = (try? context.fetch(desc))?.first else { return }
        item.status = .done
        item.completedAt = Date()
        try? context.save()
        for task in todayTaskItems() where task.trackID == tid && task.status == .pending {
            task.status = .done
        }
        try? context.save()
    }

    func markEbbinghausMastered(trackID: UUID) {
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

    private func flushPlayEvent(trackID: UUID, completed: Bool) {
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

    // MARK: - 播放控制

    /// 正式播放。queue 为播放队列（trackID 数组），queueName 显示来源。
    func play(track: Track, queue: [UUID]? = nil, queueName: String = "") async {
        guard let context else { return }
        if let oldID = currentTrackID, oldID != track.id {
            flushPlayEvent(trackID: oldID, completed: false)
        }

        let url: URL
        if let local = track.localFileName,
           let localURL = NetdiskService.localURL(fileName: local),
           FileManager.default.fileExists(atPath: localURL.path) {
            url = localURL
        } else if let fsID = track.fsID, !fsID.isEmpty {
            do {
                url = try await netdisk.downloadLink(fsID: fsID)
            } catch {
                toast("在线播放失败：\(error.localizedDescription)")
                return
            }
        } else {
            toast("请先从资源库添加这首音频")
            return
        }

        let trackID = track.id
        let stateDesc = FetchDescriptor<PlaybackState>(predicate: #Predicate { $0.trackID == trackID })
        let saved = (try? context.fetch(stateDesc))?.first
        let resume = saved?.position ?? 0
        let savedRate = saved?.rate ?? 1.0

        currentTrackID = trackID
        playQueue = queue ?? todayQueue()
        playQueueName = queueName
        lastProgress[trackID] = resume
        pendingSeconds[trackID] = 0

        audio.load(
            url: url,
            title: track.title,
            resumeAt: resume,
            rate: savedRate,
            a: saved?.aRatio,
            b: saved?.bRatio,
            progress: { [weak self] position in
                Task { @MainActor in
                    self?.saveProgress(trackID: trackID, position: position)
                }
            },
            completion: { [weak self] in
                Task { @MainActor in
                    self?.handleCompletion(trackID: trackID)
                }
            }
        )
        showingPlayer = true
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

    /// 从今日任务播放
    func playToday(startingAt track: Track? = nil) async {
        let queue = todayQueue()
        guard let firstID = track?.id ?? queue.first,
              let first = self.track(byID: firstID) else {
            toast("今天的听单还是空的，去资源库加几首吧")
            return
        }
        await play(track: first, queue: queue, queueName: "今日任务")
    }

    /// 在线播放失败后的兜底：先把当前曲目下载到本地，再重新加载播放。
    private func downloadAndPlay(track: Track) async {
        guard let fsID = track.fsID, !fsID.isEmpty else {
            toast("这首音频缺少下载标识，请从资源库重新添加")
            return
        }
        let file = NetdiskFile(
            id: fsID,
            name: track.title,
            path: track.remotePath,
            isDir: false,
            size: track.fileSize,
            blockDuration: Int(track.duration)
        )
        do {
            let name = try await netdisk.downloadToLocal(file: file)
            track.localFileName = name
            try? context?.save()
            await play(track: track, queue: playQueue, queueName: playQueueName)
            toast("已改为本地播放")
        } catch {
            toast("下载失败：\(error.localizedDescription)")
        }
    }

    func playNext() {
        guard !playQueue.isEmpty else { return }
        if let currentTrackID,
           let index = playQueue.firstIndex(where: { $0 == currentTrackID }),
           index + 1 < playQueue.count,
           let next = track(byID: playQueue[index + 1]) {
            Task { @MainActor in await self.play(track: next, queue: playQueue, queueName: playQueueName) }
        } else if let firstID = playQueue.first, let first = track(byID: firstID) {
            Task { @MainActor in await self.play(track: first, queue: playQueue, queueName: playQueueName) }
        }
    }

    func playPrevious() {
        guard !playQueue.isEmpty else { return }
        if let currentTrackID,
           let index = playQueue.firstIndex(where: { $0 == currentTrackID }),
           index > 0,
           let prev = track(byID: playQueue[index - 1]) {
            Task { @MainActor in await self.play(track: prev, queue: playQueue, queueName: playQueueName) }
        } else if let firstID = playQueue.first, let first = track(byID: firstID) {
            Task { @MainActor in await self.play(track: first, queue: playQueue, queueName: playQueueName) }
        }
    }

    private func handleCompletion(trackID: UUID) {
        flushPlayEvent(trackID: trackID, completed: true)
        markEbbinghausDone(trackID: trackID)
        for task in todayTaskItems() where task.trackID == trackID && task.status == .pending {
            task.status = .done
        }
        try? context?.save()
        if dailyListenedSeconds >= dailyLimitSeconds() {
            limitHandled = true
            toast("今天的英语时间完成啦，明天见")
            return
        }
        playNext()
    }

    private func saveProgress(trackID: UUID, position: TimeInterval) {
        guard let context else { return }
        let now = Date()
        if let last = saveCache[trackID], now.timeIntervalSince(last) < 1 { return }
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
            toast("今天的英语时间完成啦，明天见")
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
        guard let local = track.localFileName,
              let url = NetdiskService.localURL(fileName: local) else { return }
        try? FileManager.default.removeItem(at: url)
        track.localFileName = nil
        try? context?.save()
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
