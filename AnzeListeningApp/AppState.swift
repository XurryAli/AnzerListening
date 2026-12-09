import Foundation
import SwiftData
import SwiftUI

/// 全局状态：把授权、网盘、播放器、听单和计划串起来。
@MainActor
final class AppState: ObservableObject {
    let auth = BaiduAuth()
    lazy var netdisk: NetdiskService = NetdiskService(auth: auth)
    let audio = AudioEngine()

    @Published var selectedTab: Tab = .home
    @Published var activePlan: Plan?
    @Published var todayPlan: DailyPlan?
    @Published var parentalGatePassed = false
    @Published var dailyListenedSeconds: TimeInterval = 0
    @Published var toastMessage: String?
    @Published var showingPlayer = false
    @Published var currentTrackID: UUID?

    private var context: ModelContext?
    private var saveCache: [UUID: Date] = [:]
    private var lastProgress: [UUID: TimeInterval] = [:]
    private var pendingSeconds: [UUID: TimeInterval] = [:]
    private var limitHandled = false

    enum Tab: Int, Identifiable {
        case home, player, plan, resource, stats, settings
        var id: Int { rawValue }
    }

    func configure(context: ModelContext) {
        self.context = context
        refreshPlan()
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

    // MARK: - 计划

    func refreshPlan() {
        guard let context else { return }
        let desc = FetchDescriptor<Plan>(predicate: #Predicate { $0.isPaused == false })
        let plans = (try? context.fetch(desc)) ?? []
        activePlan = plans.first
        todayPlan = PlanEngine.ensureTodayPlan(today: Date(), activePlan: activePlan, context: context)
    }

    func todayTrackIDs() -> [UUID] {
        guard let todayPlan else { return [] }
        var ids = todayPlan.trackIDs
        for temp in todayPlan.temporaryTrackIDs where !ids.contains(temp) {
            ids.append(temp)
        }
        return ids
    }

    func todayTracks() -> [Track] {
        todayTrackIDs().compactMap { track(byID: $0) }
    }

    // MARK: - 听单编辑

    func addToToday(trackIDs: [UUID]) {
        guard let todayPlan else { return }
        let existing = todayTrackIDs()
        var added = 0
        for id in trackIDs where !existing.contains(id) {
            if !todayPlan.temporaryTrackIDs.contains(id) {
                todayPlan.temporaryTrackIDs.append(id)
            }
            added += 1
        }
        try? context?.save()
        toast(added > 0 ? "已加入今日听单 \(added) 首" : "这些音频已经在听单里了")
    }

    func setTodayTrackIDs(_ ids: [UUID]) {
        guard let todayPlan else { return }
        let temporary = Set(todayPlan.temporaryTrackIDs)
        todayPlan.trackIDs = ids
        todayPlan.temporaryTrackIDs = ids.filter { temporary.contains($0) }
        try? context?.save()
    }

    func moveTodayTrack(from offsets: IndexSet, to destination: Int) {
        var ids = todayTrackIDs()
        ids.move(fromOffsets: offsets, toOffset: destination)
        setTodayTrackIDs(ids)
    }

    func removeFromToday(trackID: UUID) {
        guard let todayPlan else { return }
        todayPlan.trackIDs.removeAll { $0 == trackID }
        todayPlan.temporaryTrackIDs.removeAll { $0 == trackID }
        if currentTrackID == trackID { audio.stop(); currentTrackID = nil }
        try? context?.save()
    }

    func clearToday() {
        guard let todayPlan else { return }
        audio.stop()
        currentTrackID = nil
        todayPlan.trackIDs = []
        todayPlan.temporaryTrackIDs = []
        try? context?.save()
        toast("今日听单已清空")
    }

    // MARK: - 加入计划

    func addToPlan(trackIDs: [UUID]) {
        guard let context else { return }
        let plan: Plan
        if let existing = activePlan {
            plan = existing
        } else {
            plan = Plan(name: "我的熏听计划", mode: .manual, totalDays: 14, endRule: .loop)
            context.insert(plan)
            activePlan = plan
        }

        if plan.mode == .ebbinghaus {
            let items = PlanEngine.buildEbbinghaus(
                planID: plan.id,
                trackIDs: trackIDs,
                learnDate: Date(),
                useDay30: plan.useDay30
            )
            for item in items { context.insert(item) }
            var ids = plan.trackIDs
            for id in trackIDs where !ids.contains(id) { ids.append(id) }
            plan.trackIDs = ids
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
        refreshPlan()
        toast("已加入「\(plan.name)」第 \(PlanEngine.currentDayIndex(plan: plan)) 天")
    }

    func deletePlan() {
        guard let context, let plan = activePlan else { return }
        let pid = plan.id
        let days = (try? context.fetch(FetchDescriptor<PlanDay>(predicate: #Predicate { $0.planID == pid }))) ?? []
        let items = (try? context.fetch(FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
        for day in days { context.delete(day) }
        for item in items { context.delete(item) }
        context.delete(plan)
        activePlan = nil
        try? context.save()
        refreshPlan()
        toast("计划已删除，今日听单已转为手动听单")
    }

    /// 从当前计划中移除一首音频（同时从今日听单移除），供计划页“增删音乐”使用。
    func removeFromPlan(trackID: UUID) {
        guard let context, let plan = activePlan else { return }
        let pid = plan.id
        let tid = trackID

        let dayDesc = FetchDescriptor<PlanDay>(predicate: #Predicate { $0.planID == pid })
        let days = (try? context.fetch(dayDesc)) ?? []
        for day in days { day.trackIDs.removeAll { $0 == tid } }

        plan.trackIDs.removeAll { $0 == tid }

        let itemDesc = FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.planID == pid && $0.trackID == tid })
        let items = (try? context.fetch(itemDesc)) ?? []
        for item in items { context.delete(item) }

        removeFromToday(trackID: tid)
        try? context.save()
        refreshPlan()
        toast("已从计划移除")
    }

    func togglePlanPaused() {
        guard let plan = activePlan else { return }
        plan.isPaused.toggle()
        try? context?.save()
        refreshPlan()
        toast(plan.isPaused ? "计划已暂停" : "计划已恢复")
    }

    // MARK: - 艾宾浩斯完成状态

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
        refreshPlan()
    }

    func markEbbinghausMastered(trackID: UUID) {
        guard let context else { return }
        let tid = trackID
        let desc = FetchDescriptor<EbbinghausItem>(predicate: #Predicate { $0.trackID == tid })
        let items = (try? context.fetch(desc)) ?? []
        for item in items where item.status != .mastered {
            item.status = .mastered
            item.completedAt = Date()
        }
        try? context.save()
        refreshPlan()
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
        guard let context else { return 20 * 60 }
        let s = (try? context.fetch(FetchDescriptor<Settings>()))?.first ?? Settings()
        return TimeInterval(max(s.dailyLimitMinutes, 1) * 60)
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

    func play(track: Track) async {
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
        selectedTab = .player
    }

    func playToday() async {
        guard let track = todayTracks().first else {
            toast("今天的听单还是空的，去资源库加几首吧")
            return
        }
        await play(track: track)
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
            await play(track: track)
            toast("已改为本地播放")
        } catch {
            toast("下载失败：\(error.localizedDescription)")
        }
    }

    func playNext() {
        let list = todayTracks()
        guard !list.isEmpty else { return }
        if let currentTrackID,
           let index = list.firstIndex(where: { $0.id == currentTrackID }),
           index + 1 < list.count {
            Task { @MainActor in await self.play(track: list[index + 1]) }
        } else if let first = list.first {
            Task { @MainActor in await self.play(track: first) }
        }
    }

    func playPrevious() {
        let list = todayTracks()
        guard !list.isEmpty else { return }
        if let currentTrackID,
           let index = list.firstIndex(where: { $0.id == currentTrackID }),
           index > 0 {
            Task { @MainActor in await self.play(track: list[index - 1]) }
        } else if let first = list.first {
            Task { @MainActor in await self.play(track: first) }
        }
    }

    private func handleCompletion(trackID: UUID) {
        flushPlayEvent(trackID: trackID, completed: true)
        markEbbinghausDone(trackID: trackID)
        if dailyListenedSeconds >= dailyLimitSeconds() {
            limitHandled = true
            toast("今天的英语时间完成啦，明天见")
            return
        }
        toast("听完啦，继续下一首吧")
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
        toast("已删除本地下载")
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
