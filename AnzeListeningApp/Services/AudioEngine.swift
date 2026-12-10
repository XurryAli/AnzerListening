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
    /// 睡眠定时剩余秒数；nil = 没开定时。播放页按钮用它显示倒计时
    @Published var sleepRemaining: TimeInterval?
    /// 本次设定的是多少分钟（界面上标"进行中"用）
    @Published var sleepPlannedMinutes: Int?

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
    /// 这一首的"已播完"是否已经上报过 —— 通知与看门狗都会走到 handleEnd，
    /// 必须只认第一次，否则一次播放结束会触发两次"下一首"。
    private var endReported = false
    /// 冷启动恢复了"上次播放"的记录，但播放器里还没有任何 item。
    /// 这时按播放键不该静默什么都不发生，而是请上层按记录重新起播。
    var onRequestReload: (() -> Void)?

    /// 上层注入的"现在允许出声吗"（每日聆听限额在这里守门）。
    ///
    /// 为什么放在引擎里、而不是只在 `AppState.play` 里拦：
    /// 能让声音起来的入口不止一个 ——
    /// 播放条/播放页的按钮走 `toggle()`、锁屏遥控走 `resume()`、
    /// 打断结束和静音自愈也会自己 `resume()`、AB 复读走 `handleEnd()`。
    /// 只要漏掉任何一处，额度用完的孩子换个入口就能接着听，
    /// 而且那几条路径都没有界面提示。把判定放在唯一的出口最稳。
    var playbackAllowed: (@MainActor () -> Bool)?
    /// 被拦下时通知上层（引擎自己不知道该怎么向用户解释）
    var onPlaybackBlocked: (@MainActor () -> Void)?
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
    private var mediaLostObserver: NSObjectProtocol?
    private var silenceHintObserver: NSObjectProtocol?

    // MARK: 静音自愈
    //
    // "进度在走、就是没声音"和"rate 掉到 0"是两件不同的事：
    // 后一种 `reassertPlaying()` 能救，前一种 rate 一直是 1 —— 光看 rate **永远发现不了**。
    // 这种状态的物理原因只有一个：音频会话被别的 App 抢走（或被系统静音），
    // AVPlayer 依旧按音频时钟往前走，只是渲染不出来了。
    // 所以判定依据换成"会话是否还归我们"：
    //   · `isOtherAudioPlaying` = 别的 App 正在播主音频 → 我们的声音一定被掐了
    //   · 进度连续两次检查没有前进 → 管线卡住
    // 命中后逐级修复（重新激活 → 就地 seek 重挂 → 重建 AVPlayer），
    // 修不好就**主动暂停**并提示，绝不让它继续"假装在播"。
    private var lastGuardPosition: TimeInterval = -1
    private var frozenGuardHits = 0
    /// 连续处在"静音"状态的次数，用来决定修复到哪一级
    private var silentHits = 0
    /// 当前文件被"重建播放器"的次数上限
    private var rebuildCount = 0

    // MARK: 拖动进度条
    //
    // 「拖进度条闪烁」两个来源，都在这里解决：
    // 1. 拖动时如果只靠视图里的临时状态（dragRatio）显示，这个状态一旦短暂丢失一帧，
    //    界面就退回真实播放位置 —— 表现为整根进度条"闪回"一下再弹回来。
    //    所以拖动期间让 `currentTime` 本身就等于手指位置（previewSeek），
    //    任何回退路径拿到的都是同一个值。
    // 2. `AVPlayer.seek` 是异步的，周期观察者可能还会送来**seek 之前**的旧时间，
    //    松手后进度条就会先回跳再前进。用 seekTarget 在 0.7 秒窗口内把旧值丢掉。
    private var isPreviewing = false
    private var previewAt: Date?
    private var seekTarget: TimeInterval?
    private var seekIssuedAt: Date?

    // MARK: 睡眠定时
    private var sleepDeadline: Date?
    private var sleepTicker: Timer?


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
        let player = AVPlayer(playerItem: item)
        // ⚠️ 必须是 true（默认值）。
        // 旧版为了"快点出声"关了它，恰恰是「进度在走、就是没声音」的头号嫌疑：
        // 关掉之后播放器不会等数据/渲染就绪，只要音频时钟还在跑，它就照常推进进度，
        // 而渲染这一头可能是空的 —— 表现为秒数在跳、耳朵里没声。
        // 本地文件本来就能瞬间就绪，等它一下没有任何代价。
        player.automaticallyWaitsToMinimizeStalling = true
        // 关键：告诉系统「这是纯音频，切到后台 / 锁屏后继续播」。
        // 默认 `.automatic` 在某些机型上会判定为"可视"内容而在后台暂停。
        if #available(iOS 15.0, *) {
            player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        }

        playerItem = item
        self.player = player
        currentURL = fileURL
        fileInfo = AudioFileInspector.summaryLine(for: fileURL)
        // 频谱分析放后台线程跑，播放不等它
        spectrum.load(url: fileURL)

        currentTrackTitle = title
        stallRecoveryCount = 0
        rebuildCount = 0
        silentHits = 0
        frozenGuardHits = 0
        lastGuardPosition = -1
        self.rate = rate
        aRatio = a
        bRatio = b
        isABLooping = (a != nil && b != nil)
        progressSink = progress
        completionSink = completion
        endReported = false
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
            // 回调本来就在主线程上（queue: .main），用 assumeIsolated 直接同步处理：
            // 以前套一层 `Task { @MainActor }`，等于每秒额外排 4 个任务，
            // 播放时主线程上堆的全是这种小任务，滚动和输入都被拖慢。
            MainActor.assumeIsolated { self?.tick(time: time) }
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
        // 拖动进度条期间，真实播放位置每秒还会跳 4 次。
        // 一律忽略，否则界面就在"手指位置"和"真实播放点"之间来回闪。
        guard !isPreviewing else { return }
        let raw = time.seconds
        guard raw.isFinite, raw >= 0 else { return }
        // seek 刚发出时，观察者送来的可能还是跳转前的位置：直接丢掉，
        // 否则松手瞬间进度条会先"回跳"一下再跳到目标位置（录屏里那次闪烁）。
        if let target = seekTarget {
            let age = Date().timeIntervalSince(seekIssuedAt ?? .distantPast)
            if abs(raw - target) > 0.4, age < 0.7 { return }
            seekTarget = nil
        }
        currentTime = min(max(raw, 0), duration > 0 ? duration : raw)

        if isABLooping, let a = aRatio, let b = bRatio, b > a, duration > 0 {
            if currentTime >= b * duration - 0.08 {
                abRepeatCount += 1
                seek(to: a * duration)
                player?.play()
            }
        }

        progressSink?(currentTime)
        syncNowPlaying()

        // 兜底：系统通知偶尔会漏（播放器被自愈逻辑重建过、item 被替换、
        // 通知在后台被合并……），漏掉一次就表现为"放完一首停在那里，不接下一首"。
        // 进程里进度是准的，只要走到尾部就自己判一次结束。
        // 拖动进度条期间 currentTime 是手指位置，不算"播放到了结尾"，必须排除。
        if status == .playing, !isPreviewing, duration > 0, !endReported,
           currentTime >= duration - 0.18 {
            handleEnd()
        }
    }

    /// 一首放完了（系统通知与本类里的看门狗都会走到这里）。
    func handleEnd() {
        if isABLooping, let a = aRatio, duration > 0 {
            // 复读循环也是"再放一次"，同样要过限额门
            guard checkPlaybackAllowed() else {
                status = .paused
                return
            }
            abRepeatCount += 1
            seek(to: a * duration)
            player?.play()
            status = .playing
            return
        }
        // 通知与看门狗可能同一首各来一次，只认第一次，
        // 否则"顺序播放"会一口气跳两首。
        guard !endReported else { return }
        endReported = true
        status = .stopped
        isLoading = false
        completionSink?()
    }

    /// 当前音频的频谱数据（离线 FFT，按播放进度取帧）。
    /// 播放页的环形动效直接读它 —— 不侵入 AVPlayer 管线，也就不会影响后台播放。
    let spectrum = SpectrumAnalyzer()

    // MARK: - 控制

    func pause() {
        guard status == .playing else { return }
        isPreviewing = false
        seekTarget = nil
        player?.pause()
        status = .paused
        stopSessionGuard()
        updateNowPlaying()
    }

    /// 每日限额的统一出口：允许就返回 true，不允许就通知上层弹提示。
    ///
    /// 只拦"开始出声"，**不拦暂停** —— 额度用完的那一刻我们要主动停，
    /// 如果连 pause 都被拦，用户会被困在一个停不下来的播放里。
    @discardableResult
    private func checkPlaybackAllowed() -> Bool {
        if playbackAllowed?() ?? true { return true }
        onPlaybackBlocked?()
        return false
    }

    func resume() {
        guard checkPlaybackAllowed() else { return }
        // 冷启动恢复的记录：播放器里还没有音频。
        // 直接 return 会让家长"点了播放却没反应"，所以交给上层重新起播。
        guard player != nil else {
            onRequestReload?()
            return
        }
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
        cancelSleepTimer()
        spectrum.reset()
        currentTrackTitle = ""
        errorMessage = ""
    }

    /// 从头重播当前这份文件。
    ///
    /// 只有一个音频的队列（以及"单曲循环"）放完之后走这里：
    /// 复用同一个 AVPlayerItem 只做 seek(0)，不重建播放器、不触发重新下载，
    /// 所以既不会闪，也不会出现"到了结尾又立刻结束"的高频抖动。
    func restartFromBeginning() {
        // 重播同样要过限额门（单曲循环、队列只有一首时"下一首"就是重播）
        guard checkPlaybackAllowed() else { return }
        guard let player else { return }
        errorMessage = ""
        isLoading = false
        currentTime = 0
        // 重新起播 = 这一首的"已结束"标记要清掉，否则看门狗会认为它永远不会结束
        endReported = false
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
        isPreviewing = false
        seekTarget = nil
        seekIssuedAt = nil
        if !keepStatus { status = .stopped }
        currentTime = 0
        duration = 0
        isABLooping = false
        abRepeatCount = 0
        pendingResume = nil
        didApplyResume = false
        progressSink = nil
        completionSink = nil
        endReported = false
        isLoading = false
        silentHits = 0
        frozenGuardHits = 0
        lastGuardPosition = -1
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func seek(to seconds: TimeInterval) {
        guard let player else { return }
        let upper = duration > 0 ? duration : seconds
        let clamped = min(max(seconds, 0), upper)
        seekTarget = clamped
        seekIssuedAt = Date()
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
        updateNowPlaying()
    }

    /// 拖动进度条时的"预览定位"：只改显示时间，不动播放器。
    /// 拖动过程中每秒 30 次真 seek 会让音频卡成幻灯片，所以真正跳转留到松手时；
    /// 这里只是让 currentTime 跟住手指，界面任何回退路径都不会闪回真实播放点。
    func previewSeek(to seconds: TimeInterval) {
        let upper = duration > 0 ? duration : seconds
        let clamped = min(max(seconds, 0), upper)
        isPreviewing = true
        previewAt = Date()
        currentTime = clamped
    }

    func endPreviewSeek() {
        isPreviewing = false
        previewAt = nil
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

    // MARK: - 睡眠定时
    //
    // 旧版是 `Task.sleep` 直接挂一个一次性任务：既不记状态、也没有倒计时，
    // 所以按钮永远是"定时 / 到时暂停"，设完看不出任何变化，重复设置还会叠出多个计时器。
    // 现在改成"截止时间 + 每秒结算"：只保留一个计时器，按钮显示剩余时间，可随时取消。

    /// 单位：分钟。0 或负数 = 取消
    func startSleepTimer(minutes: Int) {
        guard minutes > 0 else { cancelSleepTimer(); return }
        sleepDeadline = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepRemaining = TimeInterval(minutes * 60)
        sleepPlannedMinutes = minutes
        startSleepTicker()
    }

    func cancelSleepTimer() {
        sleepTicker?.invalidate()
        sleepTicker = nil
        sleepDeadline = nil
        sleepRemaining = nil
        sleepPlannedMinutes = nil
    }

    /// 按钮上显示的倒计时文本，例如 "28:40"；没开定时返回 nil
    var sleepCountdownText: String? {
        guard let remaining = sleepRemaining else { return nil }
        let total = max(Int(remaining.rounded(.up)), 0)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func startSleepTicker() {
        sleepTicker?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickSleep() }
        }
        timer.tolerance = 0.1
        // .common：否则滚动列表 / 拖动浮窗时倒计时会停住不跳
        RunLoop.main.add(timer, forMode: .common)
        sleepTicker = timer
    }

    /// 用"截止时间 - 现在"结算，而不是自减计数：
    /// App 进后台被系统挂起时计时器会被节流，自减会越走越慢甚至漏掉整段，
    /// 按绝对时间算永远准。
    private func tickSleep() {
        guard let deadline = sleepDeadline else { return }
        let left = deadline.timeIntervalSinceNow
        if left <= 0 {
            cancelSleepTimer()
            if status == .playing { pause() }
            onSleepTimerFired?()
        } else {
            sleepRemaining = left
        }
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
                self.rebuildAudioPipeline(reason: "媒体服务重置")
                self.logger.info("媒体服务已重置，重新拉起会话")
            }
        }

        // 媒体服务"丢失"（还没到重置）：会话已经没了，先激活，重置通知来了再重建
        mediaLostObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereLostNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.activateSession()
                self.silentHits = 99   // 下个守护周期直接走"重建"
                self.logger.info("媒体服务已丢失，准备重建播放管线")
            }
        }

        // 「次级音频被静音」提示：**这正是"进度在走却没声音"最常见的来源** ——
        // 另一个 App（或系统提示音）开始播放主音频时，系统会把我们降为次级并静音，
        // 但 AVPlayer 不会暂停，时间照样往前走。
        // 系统明确告诉我们"你被静音了"，那就立刻把主音频抢回来。
        silenceHintObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt,
                      let type = AVAudioSession.SilenceSecondaryAudioHintType(rawValue: raw) else { return }
                switch type {
                case .begin:
                    guard self.status == .playing, !self.isInterrupted else { return }
                    self.logger.info("次级音频被静音，尝试夺回主音频")
                    self.silentHits = max(self.silentHits, 1)
                    self.repairNow()
                case .end:
                    guard self.status == .playing else { return }
                    self.activateSession()
                    self.reassertPlaying()
                @unknown default:
                    break
                }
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

    /// 激活音频会话。
    /// `AVAudioSession` 没有 `isActive` 属性，只能直接 `setActive(true)`：
    /// 会话已经是激活态时这一步是幂等的空操作，不会打断其他 App。
    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback {
            try? session.setCategory(.playback, mode: .default, options: [])
        }
        do {
            try session.setActive(true)
        } catch {
            logger.error("激活音频会话失败：\(error.localizedDescription)")
        }
    }

    /// 状态是"在播"但播放器其实停住了（rate == 0）→ 重新 play 一次。
    /// 系统在后台暂停过播放器后不一定会自己恢复，必须由我们推一把。
    /// 注意：**rate 已经是 1 也要推**。静音那种情况 rate 是 1，但调用一次 play()
    /// 会让播放器重新向音频设备要一次渲染回调，是成本最低、最有效的第一步。
    private func reassertPlaying() {
        guard status == .playing, !isInterrupted, let player else { return }
        if player.rate != rate { player.rate = rate }
        player.play()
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

    // MARK: session 守护 / 静音自愈

    /// 播放期间每 1.5 秒自检一次。这是"放着放着突然没声音、进度还在走"的兜底。
    ///
    /// 旧版只看 `player.rate == 0`，可那种静音状态下 rate 一直是 1，所以**一次都没触发过**。
    /// 现在按"会话归属 + 进度是否真的在前进"判断，命中就逐级修复。
    private func startSessionGuard() {
        sessionGuard?.invalidate()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.guardTick() }
        }
        timer.tolerance = 0.5
        // 加进 `.common`：默认模式下滚动列表时定时器会停摆，
        // 而"边听边翻页"正是最需要守护的时候。
        RunLoop.main.add(timer, forMode: .common)
        sessionGuard = timer
    }

    private func stopSessionGuard() {
        sessionGuard?.invalidate()
        sessionGuard = nil
    }

    /// 一次自检：判断"在播但没声/没动"，决定要不要修。
    private func guardTick() {
        guard status == .playing, !isInterrupted, let player else {
            lastGuardPosition = currentTime
            frozenGuardHits = 0
            silentHits = 0
            return
        }
        // 拖动进度条期间 currentTime 由手指决定（可能长时间不变甚至倒退），
        // 不能当成"管线卡住"，否则守护会反复 seek 把音频打断。
        // 另外做一道保险：手势如果被系统取消、没走到 onEnded，2 秒后自动解除预览，
        // 否则进度条会永远停在手指位置、守护也会一直空转。
        if isPreviewing {
            if Date().timeIntervalSince(previewAt ?? .distantPast) > 2.0 { endPreviewSeek() }
            lastGuardPosition = currentTime
            frozenGuardHits = 0
            return
        }

        let session = AVAudioSession.sharedInstance()
        // ① 会话被别的 App 抢走：我们的声音一定没了
        let preempted = session.isOtherAudioPlaying || session.secondaryAudioShouldBeSilencedHint
        // ② 进度没前进：管线卡住（rate 可能还是 1）
        let advanced = currentTime - lastGuardPosition
        let frozen = player.rate == 0 || (advanced < 0.02 && currentTime > 0.2)
        lastGuardPosition = currentTime

        if frozen { frozenGuardHits += 1 } else { frozenGuardHits = 0 }

        if preempted || frozenGuardHits >= 2 {
            silentHits += 1
            logger.info("检测到播放异常（抢会话=\(preempted) 卡住=\(self.frozenGuardHits)），第 \(self.silentHits) 次修复")
            if silentHits > 6 {
                // 反复修不好：与其让它"假装在播"，不如停下来明确告诉家长
                let message = "播放被其他应用占用，已暂停。点播放继续收听"
                pauseSilently()
                errorMessage = message
                onPlaybackError?(message, false)
                silentHits = 0
                return
            }
            repairNow()
        } else {
            silentHits = 0
            // 一切正常，但仍保证会话处于激活态（切后台回来这类场景）
            if session.category != .playback { activateSession() }
        }
    }

    /// 逐级修复：第 1 级推一把播放器，第 2 级就地 seek 重挂，第 3 级重建 AVPlayer。
    private func repairNow() {
        guard status == .playing, !isInterrupted else { return }
        activateSession()

        if silentHits <= 1 {
            // 1 级：重新 play + 用音量开关把渲染单元拽一下（不改听感，因为随即恢复）
            reassertPlaying()
            return
        }
        if silentHits == 2 {
            // 2 级：回到当前进度重新起播 —— 解码器和音频渲染都会重新接上
            reseekCurrent()
            return
        }
        // 3 级及以上：整个 AVPlayer 重建（复用同一个 item，不重新解码整份文件）
        rebuildAudioPipeline(reason: "会话反复失效")
    }

    /// 就地重挂：seek 到当前位置再播。比重建播放器轻，能解决大部分"静音但进度在走"。
    private func reseekCurrent() {
        guard let player else { return }
        let target = max(currentTime, 0)
        player.pause()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player, self.status == .playing else { return }
                self.activateSession()
                player.isMuted = false
                player.rate = self.rate
                player.play()
                self.logger.info("播放管线已就地重挂")
            }
        }
    }

    /// 终极修复：换一个新的 AVPlayer 挂同一个 item，从当前进度接着播。
    /// 复用 item 是为了不重新打开文件；换 player 是为了让音频渲染管线彻底重建。
    private func rebuildAudioPipeline(reason: String) {
        guard let item = playerItem, status == .playing else { return }
        rebuildCount += 1
        guard rebuildCount <= 4 else {
            let message = "音频输出异常，已暂停。请点播放重试"
            pauseSilently()
            errorMessage = message
            onPlaybackError?(message, false)
            return
        }
        let position = max(currentTime, 0)
        if let observer = timeObserver, let old = player {
            old.removeTimeObserver(observer)
            old.pause()
        }
        timeObserver = nil

        activateSession()
        let fresh = AVPlayer(playerItem: item)
        fresh.automaticallyWaitsToMinimizeStalling = true
        if #available(iOS 15.0, *) {
            fresh.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        }
        player = fresh
        timeObserver = fresh.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time: time) }
        }
        fresh.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                   toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in
                fresh.rate = self.rate
                fresh.play()
            }
        }
        logger.info("播放管线已重建（\(reason)，第 \(self.rebuildCount) 次）")
    }

    /// 停止播放但不触发 completion（自愈失败时用）
    private func pauseSilently() {
        player?.pause()
        status = .paused
        stopSessionGuard()
        updateNowPlaying()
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

    /// 锁屏信息节流：系统会按 rate 自己外推播放进度，不需要我们每 0.25 秒汇报一次。
    /// 每次写 `nowPlayingInfo` 都是一次跨进程 IPC，4Hz 写会实实在在拖慢主线程。
    private var lastNowPlayingSync = Date.distantPast

    private func syncNowPlaying() {
        guard Date().timeIntervalSince(lastNowPlayingSync) >= 5 else { return }
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        lastNowPlayingSync = Date()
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
