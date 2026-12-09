import Foundation
import AVFoundation
import OSLog
import MediaPlayer
import UIKit

enum PlayerStatus: Equatable {
    case stopped, playing, paused
}

/// 统一播放器：**只播本地文件**。
///
/// 网盘音频统一由 `AudioCache` 先下载到 Documents/Audio 再播放（file://），
/// 这样可以彻底绕开百度 dlink 的 302 + 鉴权导致的各种「加载失败」。
/// 播放器自身只负责：加载、就绪、变速不变调、AB 复读、锁屏控制、睡眠定时。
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
    /// 当前音频文件的一行体检结论（大小 · 真实格式 · 文件头），失败卡片上展示
    @Published var fileInfo = ""
    @Published var abRepeatCount = 0
    /// 正在准备（取地址 / 下载 / 缓冲）
    @Published var isLoading = false

    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var timeObserver: Any?
    private var durationObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?

    private var progressSink: ((TimeInterval) -> Void)?
    private var completionSink: (() -> Void)?
    private var pendingResume: TimeInterval?
    private var didApplyResume = false
    private var currentURL: URL?
    private var loadGuard: Task<Void, Never>?

    // MARK: 后台 / 会话守护
    //
    // 三个现象都指向同一件事：**音频会话被别人抢走或失效，但 AVPlayer 还在往前走**。
    // 1. 锁屏 / 切到别的 App → 没有声音（App 被挂起，会话失效）；
    // 2. 放着放着突然没声音、进度还在走，过一会儿又有声音；
    // 3. 从别的 App 切回来没有声音。
    // 所以除了让 Info.plist 带 `UIBackgroundModes = audio`，
    // 这里还要主动盯住会话：一旦发现「在播但会话不是激活状态」就重新激活。
    private var sessionGuard: Timer?
    /// 打断进行中（来电、语音助手等），此时不要去抢会话
    private var isInterrupted = false
    /// 被打断前是否在播 —— 打断结束后据此决定要不要自动接上
    private var wasPlayingBeforeInterruption = false
    /// 同一份文件的"中断恢复"次数，超过 3 次就认定文件有问题，交给用户决定重下
    private var stallRecoveryCount = 0
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var mediaResetObserver: NSObjectProtocol?

    private let logger = Logger(subsystem: "com.anze.listening", category: "audio")

    var onSleepTimerFired: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onPreviousTrack: (() -> Void)?
    /// 播放出错回调。第二个参数 `fileSuspect` 表示"本地文件本身可疑"，
    /// 只有 AVFoundation 明确解码失败才为 true；加载超时**不算**文件坏了，
    /// 否则会把一个刚下好的好文件删掉，陷入"删了重下、下完再删"的死循环。
    var onPlaybackError: ((String, Bool) -> Void)?

    init() {
        configureAudioSession()
        setupRemoteCommands()
        observeInterruptions()
        observeAppLifecycle()
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            // `.playback` 而不是默认的 `.soloAmbient`：
            // 后者在锁屏 / 静音开关下会被系统掐掉声音，正是"锁屏就没声"的根因。
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            logger.error("音频会话配置失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 加载与播放

    /// 播放本地文件。`resumeAt` 为上次进度（秒）。
    func play(
        fileURL: URL,
        title: String,
        resumeAt: TimeInterval = 0,
        rate: Float = 1.0,
        a: Double? = nil,
        b: Double? = nil,
        progress: @escaping (TimeInterval) -> Void,
        completion: @escaping () -> Void
    ) {
        teardown(keepStatus: false)

        activateSession()

        let item = AVPlayerItem(url: fileURL)
        item.audioTimePitchAlgorithm = .timeDomain
        item.canPlayFastForward = true
        item.canPlaySlowForward = true
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        // 关键：告诉系统「这是纯音频，切到后台 / 锁屏后继续播」。
        // 默认 `.automatic` 在某些机型上会判定为"可视"内容而在后台暂停。
        if #available(iOS 15.0, *) {
            player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        }

        playerItem = item
        self.player = player
        currentURL = fileURL
        fileInfo = AudioFileInspector.summaryLine(for: fileURL)

        currentTrackTitle = title
        stallRecoveryCount = 0
        self.rate = rate
        aRatio = a
        bRatio = b
        isABLooping = (a != nil && b != nil)
        progressSink = progress
        completionSink = completion
        pendingResume = resumeAt > 2 ? resumeAt : nil
        didApplyResume = (resumeAt <= 2)
        duration = 0
        currentTime = 0
        errorMessage = ""
        isLoading = true
        status = .playing

        durationObservation = item.observe(\.duration, options: [.initial, .new]) { [weak self] observed, _ in
            let seconds = observed.duration.seconds
            guard seconds.isFinite, seconds > 0 else { return }
            Task { @MainActor in
                guard let self else { return }
                self.duration = seconds
                self.applyPendingResume()
                self.updateNowPlaying()
            }
        }

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.loadGuard?.cancel()
                    self.isLoading = false
                    self.applyPendingResume()
                    self.player?.rate = self.rate
                    self.player?.play()
                    self.status = .playing
                    self.updateNowPlaying()
                case .failed:
                    let message = Self.describe(error: observed.error)
                    self.errorMessage = message
                    self.isLoading = false
                    self.status = .stopped
                    self.onPlaybackError?(message, true)
                default:
                    break
                }
            }
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in self?.tick(time: time) }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleEnd() }
        }

        // 播到一半解码器崩了（个别 mp3 的中段有坏帧）：此时进度会停住或虚走、
        // 但没有声音。就地回到当前位置重新起播，不要弹错误、不要删文件。
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.recoverFromStall() }
        }

        player.play()
        updateNowPlaying()
        startSessionGuard()

        // 本地文件一般 0.2 秒内就绪；15 秒还没就绪就当作加载超时。
        // 注意：**超时不代表文件坏了**，不能据此删缓存 —— 以前就是这么把好文件删掉的。
        loadGuard?.cancel()
        loadGuard = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self, self.isLoading else { return }
            self.isLoading = false
            self.status = .stopped
            self.errorMessage = "音频加载超时，请点「重新加载」再试一次"
            self.onPlaybackError?(self.errorMessage, false)
        }
    }

    /// 把 AVFoundation 的错误翻成人话，避免出现 "The operation could not be completed"
    static func describe(error: Error?) -> String {
        guard let error else { return "音频打不开，请重试" }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "网络未连接"
            case NSURLErrorTimedOut: return "连接超时，请检查网络"
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost: return "服务器连接失败"
            default: return "网络错误（\(ns.code)）"
            }
        }
        if ns.domain == AVFoundationErrorDomain {
            // 只报 -11800 看不出问题，把底层链上的错误码一起带上：
            // OSStatus -12746 = 格式不支持（WMA/APE 这类），-39 = 文件尾损坏，
            // -12839 / -12847 之类才真的是容器结构坏。
            var codes = ["AV-\(ns.code)"]
            var current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            var depth = 0
            while let inner = current, depth < 3 {
                let label = inner.domain == NSOSStatusErrorDomain
                    ? "OSStatus"
                    : String(inner.domain.prefix(10))
                codes.append("\(label)-\(inner.code)")
                current = inner.userInfo[NSUnderlyingErrorKey] as? NSError
                depth += 1
            }
            return "音频解码失败（\(codes.joined(separator: " / "))）"
        }
        return ns.localizedDescription
    }

    private func applyPendingResume() {
        guard !didApplyResume, let target = pendingResume, duration > 1 else { return }
        didApplyResume = true
        pendingResume = nil
        let clamped = min(max(target, 0), max(duration - 2, 0))
        seek(to: clamped)
    }

    private func tick(time: CMTime) {
        guard status == .playing else { return }
        let raw = time.seconds
        guard raw.isFinite, raw >= 0 else { return }
        currentTime = min(max(raw, 0), duration > 0 ? duration : raw)

        if isABLooping, let a = aRatio, let b = bRatio, b > a, duration > 0 {
            if currentTime >= b * duration - 0.08 {
                abRepeatCount += 1
                seek(to: a * duration)
                player?.play()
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
        isLoading = false
        completionSink?()
    }

    // MARK: - 控制

    func pause() {
        guard status == .playing else { return }
        player?.pause()
        status = .paused
        stopSessionGuard()
        updateNowPlaying()
    }

    func resume() {
        guard player != nil else { return }
        if status == .paused || status == .stopped {
            // 已经播到结尾再点播放，必须先回开头：
            // 否则一 play 就立刻再次触发"播完"，界面表现为疯狂闪烁。
            if duration > 0, currentTime >= duration - 0.6 {
                restartFromBeginning()
                return
            }
            activateSession()
            player?.rate = rate
            player?.play()
            status = .playing
            startSessionGuard()
            updateNowPlaying()
        }
    }

    func toggle() {
        switch status {
        case .playing: pause()
        case .paused, .stopped: resume()
        }
    }

    func stop() {
        teardown(keepStatus: false)
        currentTrackTitle = ""
        errorMessage = ""
    }

    /// 从头重播当前这份文件。
    ///
    /// 只有一个音频的队列（以及"单曲循环"）放完之后走这里：
    /// 复用同一个 AVPlayerItem 只做 seek(0)，不重建播放器、不触发重新下载，
    /// 所以既不会闪，也不会出现"到了结尾又立刻结束"的高频抖动。
    func restartFromBeginning() {
        guard let player else { return }
        errorMessage = ""
        isLoading = false
        currentTime = 0
        player.pause()
        player.seek(to: CMTime(seconds: 0, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.activateSession()
                player.rate = self.rate
                player.play()
                self.status = .playing
                self.startSessionGuard()
                self.updateNowPlaying()
            }
        }
    }

    private func teardown(keepStatus: Bool) {
        loadGuard?.cancel()
        loadGuard = nil
        stopSessionGuard()
        if let observer = timeObserver, let player { player.removeTimeObserver(observer) }
        timeObserver = nil
        durationObservation = nil
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = nil

        player?.pause()
        player = nil
        playerItem = nil
        currentURL = nil
        if !keepStatus { status = .stopped }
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

    func seek(to seconds: TimeInterval) {
        guard let player else { return }
        let upper = duration > 0 ? duration : seconds
        let clamped = min(max(seconds, 0), upper)
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
        updateNowPlaying()
    }

    func skip(seconds: TimeInterval) {
        seek(to: currentTime + seconds)
    }

    func jumpToRatio(_ ratio: Double) {
        guard duration > 0 else { return }
        seek(to: min(max(ratio, 0), 1) * duration)
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        if status == .playing { player?.rate = newRate }
        updateNowPlaying()
    }

    // MARK: - AB 复读

    func setA() {
        aRatio = duration > 0 ? currentTime / duration : 0
        if let b = bRatio, let a = aRatio, b <= a { bRatio = nil }
        isABLooping = (aRatio != nil && bRatio != nil)
    }

    func setB() {
        bRatio = duration > 0 ? currentTime / duration : 1
        if let a = aRatio, let b = bRatio, b <= a { aRatio = nil }
        isABLooping = (aRatio != nil && bRatio != nil)
    }

    func clearAB() {
        aRatio = nil
        bRatio = nil
        isABLooping = false
    }

    // MARK: - 打断 / 拔耳机 / 会话守护

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                switch type {
                case .began:
                    // 记下"被打断前在播"，结束时不依赖 shouldResume ——
                    // 很多场景（比如另一个 App 短暂占用）系统根本不带这个标志，
                    // 旧代码只看 shouldResume，于是打断结束后就一直静音。
                    self.wasPlayingBeforeInterruption = (self.status == .playing)
                    self.isInterrupted = true
                    self.pause()
                case .ended:
                    self.isInterrupted = false
                    self.activateSession()
                    if self.wasPlayingBeforeInterruption {
                        self.wasPlayingBeforeInterruption = false
                        self.resume()
                    }
                @unknown default:
                    break
                }
            }
        }

        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
                if reason == .oldDeviceUnavailable {
                    // 拔耳机：按 HIG 暂停
                    self.pause()
                    return
                }
                // 换了输出设备 / 会话配置变化后，旧会话常常已经"半失效"：
                // 声音没了，但播放器还在跑 —— 正是"进度在走却没声音"。
                self.activateSession()
                self.reassertPlaying()
            }
        }

        // 媒体服务被系统重置（后台被回收、长时间播放后偶发）：
        // 会话和播放器都要重新拉起，否则就是永久静音。
        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.configureAudioSession()
                self.reassertPlaying()
                self.logger.info("媒体服务已重置，重新拉起会话")
            }
        }
    }

    /// 进前台 / 退后台都确认一次会话，保证切 App 回来立刻有声
    private func observeAppLifecycle() {
        let names: [Notification.Name] = [
            UIApplication.didBecomeActiveNotification,
            UIApplication.willEnterForegroundNotification,
            UIApplication.didEnterBackgroundNotification
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.activateSession()
                    self.reassertPlaying()
                }
            }
            lifecycleObservers.append(token)
        }
    }

    /// 激活音频会话；会话已经是对的就不重复调用（`setActive` 有开销，也会打断其他音频）
    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback {
            try? session.setCategory(.playback, mode: .default, options: [])
        }
        if !session.isActive {
            do {
                try session.setActive(true)
            } catch {
                logger.error("激活音频会话失败：\(error.localizedDescription)")
            }
        }
    }

    /// 状态是"在播"但播放器其实停住了（rate == 0）→ 重新 play 一次。
    /// `automaticallyWaitsToMinimizeStalling = false` 时，系统在后台暂停过播放器
    /// 不会再自动恢复，必须由我们推一把。
    private func reassertPlaying() {
        guard status == .playing, !isInterrupted, let player else { return }
        if player.rate == 0 {
            player.rate = rate
            player.play()
        }
    }

    /// 中途解码失败 / 卡住时的就地恢复：回到当前进度再起播一次。
    /// 只在**同一份文件**上重试，最多 3 次，不会陷入"删了重下"的老坑。
    private func recoverFromStall() {
        guard let player, let item = playerItem, status == .playing else { return }
        guard item.status != .failed else {
            let message = Self.describe(error: item.error)
            errorMessage = message
            status = .stopped
            onPlaybackError?(message, true)
            return
        }
        stallRecoveryCount += 1
        guard stallRecoveryCount <= 3 else {
            let message = "音频播放中断（这条音频中段可能损坏），建议点「重新下载」"
            errorMessage = message
            status = .stopped
            onPlaybackError?(message, true)
            return
        }
        activateSession()
        let target = max(currentTime, 0)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                player.rate = self.rate
                player.play()
                self.status = .playing
                self.startSessionGuard()
                self.logger.info("播放中断已就地恢复（第 \(self.stallRecoveryCount) 次）")
            }
        }
    }

    // MARK: session 守护定时器

    /// 播放期间每 2.5 秒自检一次会话是否还活着。
    /// 这是"放着放着突然没声音、过一会儿又有声音"的兜底：
    /// 那种情况不会发打断通知（对方只是短暂占用），但会话已经不在播放态了。
    private func startSessionGuard() {
        sessionGuard?.invalidate()
        let timer = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard self.status == .playing, !self.isInterrupted else { return }
                self.activateSession()
                self.reassertPlaying()
            }
        }
        timer.tolerance = 1.0
        // 加进 `.common`：默认模式下滚动列表时定时器会停摆，
        // 而"边听边翻页"正是最需要守护的时候。
        RunLoop.main.add(timer, forMode: .common)
        sessionGuard = timer
    }

    private func stopSessionGuard() {
        sessionGuard?.invalidate()
        sessionGuard = nil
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
        // 锁屏上的 ±15 秒：系统要的是 skip 命令（seek 命令是给拖拽进度条用的，
        // 而且 beginSeeking / endSeeking 会各回调一次，旧写法会跳两次）
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(seconds: 15) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(seconds: -15) }
            return .success
        }
        // 不支持快进/快退（会显示成一排点点），明确关掉
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentTrackTitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: status == .playing ? Double(rate) : 0
        ]
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
