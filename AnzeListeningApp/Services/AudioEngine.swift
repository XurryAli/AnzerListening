import Foundation
import AVFoundation
import OSLog
import MediaPlayer

enum PlayerStatus: Equatable {
    case stopped, playing, paused
}

/// 基于 AVPlayer 的在线/本地统一播放器。
/// - 在线播放：优先直接播 302 解析后的 CDN 直链；不行再走 StreamResourceLoader 注入 header
/// - 变速不变调：playerItem.audioTimePitchAlgorithm = .timeDomain
/// - AB 复读：用比例存点，播放过程中自动跳回 A
/// - 后台/锁屏：MPRemoteCommandCenter + NowPlayingInfo
@MainActor
final class AudioEngine: ObservableObject {
    @Published var status: PlayerStatus = .stopped
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var rate: Float = 1.0
    @Published var aRatio: Double?
    @Published var bRatio: Double?
    @Published var isABLooping = false
    @Published var currentTrackTitle = ""
    @Published var errorMessage = ""
    @Published var abRepeatCount = 0
    /// 正在缓冲 / 准备中（播放页据此显示「正在连接音频…」）
    @Published var isLoading = false

    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var timeObserver: Any?
    private var durationObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    private var progressSink: ((TimeInterval) -> Void)?
    private var completionSink: (() -> Void)?
    private var pendingResume: TimeInterval?
    private var didApplyResume = false

    private let logger = Logger(subsystem: "com.anze.listening", category: "audio")

    /// 根据 URL 类型创建可播放的 Asset：
    /// - 本地 file:// 直接播放
    /// - 网络地址走 StreamResourceLoader 注入百度 dlink 必需的 header
    static func makeAsset(for url: URL) -> AVURLAsset {
        if url.isFileURL { return AVURLAsset(url: url) }
        let headers = [
            "User-Agent": "pan.baidu.com",
            "Referer": "https://pan.baidu.com/"
        ]
        return StreamResourceLoader.asset(realURL: url, headers: headers)
    }

    /// 睡眠定时到点回调
    var onSleepTimerFired: (() -> Void)?
    /// 锁屏/耳机上的上一首、下一首
    var onNextTrack: (() -> Void)?
    var onPreviousTrack: (() -> Void)?
    var onPlaybackError: ((String) -> Void)?

    init() {
        configureAudioSession()
        setupRemoteCommands()
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            logger.error("音频会话配置失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 加载与播放

    func load(
        url: URL,
        title: String,
        resumeAt: TimeInterval = 0,
        rate: Float = 1.0,
        a: Double? = nil,
        b: Double? = nil,
        autoplay: Bool = true,
        progress: @escaping (TimeInterval) -> Void,
        completion: @escaping () -> Void
    ) {
        stop()

        let asset = Self.makeAsset(for: url)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain

        playerItem = item
        player = AVPlayer(playerItem: item)

        currentTrackTitle = title
        self.rate = rate
        player?.rate = rate
        aRatio = a
        bRatio = b
        isABLooping = (a != nil && b != nil)
        progressSink = progress
        completionSink = completion
        pendingResume = resumeAt > 0 ? resumeAt : nil
        didApplyResume = resumeAt <= 0
        duration = 0
        currentTime = 0
        errorMessage = ""
        isLoading = true

        durationObservation = item.observe(\.duration, options: [.initial]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                let seconds = observed.duration.seconds
                if observed.duration.isValid, seconds.isFinite, seconds > 0 {
                    self.duration = seconds
                    self.applyPendingResume()
                }
                self.updateNowPlaying()
            }
        }

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                guard observed.status == .failed else { return }
                let message = observed.error?.localizedDescription ?? "音频无法加载"
                self.errorMessage = message
                self.status = .stopped
                self.isLoading = false
                self.onPlaybackError?(message)
            }
        }

        timeObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                self?.tick(time: time)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleEnd()
            }
        }

        if autoplay {
            player?.play()
            status = .playing
            isLoading = false
        } else {
            status = .paused
        }
        updateNowPlaying()
    }

    /// 加载并等待 AVPlayer 真正「可以播」——这样上层才知道该不该兜底下载。
    /// 返回 false 表示这段时间内没能就绪（网络 / 403 / 格式不支持等）。
    @discardableResult
    func loadAndWait(
        url: URL,
        title: String,
        resumeAt: TimeInterval = 0,
        rate: Float = 1.0,
        a: Double? = nil,
        b: Double? = nil,
        progress: @escaping (TimeInterval) -> Void,
        completion: @escaping () -> Void
    ) async -> Bool {
        load(url: url, title: title, resumeAt: resumeAt, rate: rate, a: a, b: b,
             autoplay: false, progress: progress, completion: completion)

        // 最多等 12 秒（本地文件几乎立刻 ready，网络流一般 1-3 秒）
        for _ in 0..<48 {
            if let item = playerItem {
                if item.status == .readyToPlay {
                    isLoading = false
                    status = .playing
                    player?.play()
                    updateNowPlaying()
                    return true
                }
                if item.status == .failed {
                    isLoading = false
                    return false
                }
            } else {
                isLoading = false
                return false
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        isLoading = false
        return false
    }

    private func applyPendingResume() {
        guard !didApplyResume, let target = pendingResume, duration > 0 else { return }
        didApplyResume = true
        pendingResume = nil
        seek(to: min(max(target, 0), duration))
    }

    private func tick(time: CMTime) {
        guard status == .playing else { return }
        let raw = time.seconds
        guard raw.isFinite else { return }
        currentTime = min(max(raw, 0), duration > 0 ? duration : raw)

        if isABLooping, let a = aRatio, let b = bRatio, b > a, duration > 0 {
            let bSeconds = b * duration
            if currentTime >= bSeconds - 0.08 {
                abRepeatCount += 1
                seek(to: a * duration)
            }
        }

        progressSink?(currentTime)
        updateNowPlaying()
    }

    private func handleEnd() {
        if isABLooping, let a = aRatio, duration > 0 {
            abRepeatCount += 1
            seek(to: a * duration)
            player?.play()
            status = .playing
            return
        }
        status = .stopped
        completionSink?()
    }

    // MARK: - 基础控制

    func pause() {
        guard status == .playing else { return }
        player?.pause()
        status = .paused
        updateNowPlaying()
    }

    func resume() {
        guard status == .paused, player != nil else { return }
        player?.play()
        status = .playing
        updateNowPlaying()
    }

    func toggle() {
        switch status {
        case .playing: pause()
        case .paused: resume()
        case .stopped:
            // 缓冲中点暂停：取消加载
            if isLoading { isLoading = false }
        }
    }

    func stop() {
        if let observer = timeObserver, let player { player.removeTimeObserver(observer) }
        timeObserver = nil
        durationObservation = nil
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil

        player?.pause()
        player = nil
        playerItem = nil
        status = .stopped
        currentTime = 0
        duration = 0
        isABLooping = false
        abRepeatCount = 0
        pendingResume = nil
        didApplyResume = false
        progressSink = nil
        completionSink = nil
        isLoading = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// 跳到秒数
    func seek(to seconds: TimeInterval) {
        guard let player, duration > 0 else { return }
        let clamped = min(max(seconds, 0), duration)
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
        updateNowPlaying()
    }

    func skip(seconds: TimeInterval) {
        seek(to: currentTime + seconds)
    }

    /// 跳到比例位置（0-1）
    func jumpToRatio(_ ratio: Double) {
        guard duration > 0 else { return }
        seek(to: min(max(ratio, 0), 1) * duration)
    }

    // MARK: - 倍速（变速不变调）

    func setRate(_ newRate: Float) {
        rate = newRate
        if player?.timeControlStatus == .playing { player?.rate = newRate }
        updateNowPlaying()
    }

    // MARK: - AB 复读

    func setA() {
        aRatio = duration > 0 ? currentTime / duration : 0
        if let b = bRatio, let a = aRatio, b <= a { bRatio = nil }
        refreshLoop()
    }

    func setB() {
        bRatio = duration > 0 ? currentTime / duration : 1
        if let a = aRatio, let b = bRatio, b <= a { aRatio = nil }
        refreshLoop()
    }

    func clearAB() {
        aRatio = nil
        bRatio = nil
        isABLooping = false
    }

    private func refreshLoop() {
        isABLooping = (aRatio != nil && bRatio != nil)
    }

    // MARK: - 锁屏 / 后台控制

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onNextTrack?() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPreviousTrack?() }
            return .success
        }
        center.seekForwardCommand.addTarget { [weak self] event in
            let delta = (event as? MPSeekCommandEvent)?.type == .beginSeeking ? 15.0 : 0
            Task { @MainActor in self?.skip(seconds: delta) }
            return .success
        }
        center.seekBackwardCommand.addTarget { [weak self] event in
            let delta = (event as? MPSeekCommandEvent)?.type == .beginSeeking ? -15.0 : 0
            Task { @MainActor in self?.skip(seconds: delta) }
            return .success
        }
    }

    private func updateNowPlaying() {
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: currentTrackTitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: Double(rate)
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
