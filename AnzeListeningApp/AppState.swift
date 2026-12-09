import Foundation
import SwiftData
import SwiftUI
import Combine

/// 全局状态：把授权、网盘、播放器、当前计划串起来。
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

    private var context: ModelContext?
    private var cancellables = Set<AnyCancellable>()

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
                self?.audio.pause()
                self?.toast("已到定时时间，暂停播放")
            }
        }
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

    /// 今天的曲目（按 id 找 Track）
    func todayTracks() -> [Track] {
        guard let context else { return [] }
        return todayTrackIDs().compactMap { id in
            let d = FetchDescriptor<Track>(predicate: #Predicate { $0.id == id })
            return (try? context.fetch(d))?.first
        }
    }

    func track(byID id: UUID) -> Track? {
        guard let context else { return nil }
        let d = FetchDescriptor<Track>(predicate: #Predicate { $0.id == id })
        return (try? context.fetch(d))?.first
    }

    // MARK: - 每日时长

    func loadDailySeconds() {
        guard let context else { return }
        // #Predicate 不支持调用自定义函数，先算出今天的零点再捕获进闭包
        let dayStart = DateUtil.startOfDay(Date())
        let desc = FetchDescriptor<PlayEvent>(predicate: #Predicate { event in
            event.startAt >= dayStart
        })
        let events = (try? context.fetch(desc)) ?? []
        dailyListenedSeconds = events.reduce(0) { $0 + $1.playedDuration }
    }

    func dailyLimitSeconds() -> TimeInterval {
        guard let context else { return 20 * 60 }
        let s = (try? context.fetch(FetchDescriptor<Settings>()))?.first ?? Settings()
        return TimeInterval(s.dailyLimitMinutes * 60)
    }

    func remainingSeconds() -> TimeInterval {
        max(dailyLimitSeconds() - dailyListenedSeconds, 0)
    }

    func recordPlay(trackID: UUID, duration: TimeInterval, completed: Bool) {
        guard let context else { return }
        let event = PlayEvent(trackID: trackID, playedDuration: duration, completed: completed)
        context.insert(event)
        dailyListenedSeconds += duration
        try? context.save()
    }

    // MARK: - 播放控制

    func play(track: Track) {
        guard let local = track.localFileName,
              let url = NetdiskService.localURL(fileName: local) else {
            toast("这首歌还没下载，去资源库下载后再听")
            return
        }
        guard let context else { return }
        let trackID = track.id
        let stateDesc = FetchDescriptor<PlaybackState>(
            predicate: #Predicate { $0.trackID == trackID }
        )
        let saved = (try? context.fetch(stateDesc))?.first
        let resume = saved?.position ?? 0
        let savedRate = saved?.rate ?? 1.0

        audio.load(
            url: url,
            title: track.title,
            resumeAt: resume,
            rate: savedRate,
            a: saved?.aRatio,
            b: saved?.bRatio,
            progress: { [weak self] pos in
                Task { @MainActor in
                    self?.saveProgress(trackID: track.id, position: pos)
                }
            },
            completion: { [weak self] in
                Task { @MainActor in
                    self?.recordPlay(trackID: track.id, duration: track.duration, completed: true)
                    self?.toast("听完啦，继续下一首吧")
                }
            }
        )
        showingPlayer = true
        selectedTab = .player
    }

    func playToday() {
        guard let track = todayTracks().first else {
            toast("今天的听单还是空的，去资源库加几首吧")
            return
        }
        play(track: track)
    }

    private func saveProgress(trackID: UUID, position: TimeInterval) {
        guard let context else { return }
        // 每秒写一次即可（调用方已是 UI 刷新频率，这里再做节流）
        let now = Date()
        if let last = saveCache[trackID], now.timeIntervalSince(last) < 1 { return }
        saveCache[trackID] = now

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

    private var saveCache: [UUID: Date] = [:]

    // MARK: - 提示

    func toast(_ message: String) {
        toastMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toastMessage == message { toastMessage = nil }
        }
    }
}
