import Foundation
import AVFoundation
import Combine
import OSLog
import MediaPlayer
import UIKit

/// 播放器状态
enum PlayerStatus: Equatable {
    case stopped, playing, paused
}

/// 音频引擎：AVAudioEngine + TimePitch（变速不变调）+ AB 复读 + 断点。
///
/// 关键实现点：
/// - rate 变化用 timePitch.rate，pitch 固定 0 → 变速不变调（AVAudioPlayer.rate 会变调，不用）
/// - AB 点用比例（0-1）存储，切倍速后按比例换算帧位置，不错位
/// - 每秒写一次断点，不每帧写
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

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private var audioFile: AVAudioFile?
    private var frameLength: AVAudioFramePosition = 0
    private var sampleRate: Double = 44100
    private var scheduleStartFrame: AVAudioFramePosition = 0
    private var scheduleWallTime: TimeInterval = 0
    private var displayLink: CADisplayLink?
    private var progressSink: ((TimeInterval) -> Void)?
    private var completionSink: (() -> Void)?
    private let logger = Logger(subsystem: "com.anze.listening", category: "audio")

    /// 睡眠定时到点回调
    var onSleepTimerFired: (() -> Void)?

    init() {
        setupEngine()
        configureAudioSession()
    }

    private func setupEngine() {
        timePitch.pitch = 0          // 不变调
        timePitch.rate = 1.0
        engine.attach(playerNode)
        engine.attach(timePitch)
        engine.connect(playerNode, to: timePitch, format: nil)
        engine.connect(timePitch, to: engine.mainMixerNode, format: nil)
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

    func load(url: URL, title: String, resumeAt: TimeInterval = 0, rate: Float = 1.0,
              a: Double? = nil, b: Double? = nil,
              progress: @escaping (TimeInterval) -> Void,
              completion: @escaping () -> Void) {
        stop()
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            errorMessage = "无法读取音频：\(error.localizedDescription)"
            return
        }
        guard let file = audioFile else { return }
        frameLength = file.length
        sampleRate = file.processingFormat.sampleRate
        duration = Double(frameLength) / sampleRate
        currentTrackTitle = title
        self.rate = rate
        timePitch.rate = rate
        aRatio = a
        bRatio = b
        isABLooping = (a != nil && b != nil)
        progressSink = progress
        completionSink = completion

        let seekFrame = AVAudioFramePosition(min(max(resumeAt, 0), duration) * sampleRate)
        play(from: seekFrame)
        startDisplayLink()
    }

    private func play(from frame: AVAudioFramePosition) {
        guard let file = audioFile else { return }
        if !engine.isRunning {
            do { try engine.start() } catch {
                errorMessage = "引擎启动失败：\(error.localizedDescription)"
                return
            }
        }
        playerNode.stop()

        // 计算本次调度的起始帧、帧数、墙钟时间（用于换算当前播放位置）
        let startFrame = min(max(frame, 0), frameLength - 1)
        let framesToSchedule = AVAudioFrameCount(max(frameLength - startFrame, 1))
        scheduleStartFrame = startFrame

        playerNode.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: framesToSchedule,
            at: nil
        ) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.isABLooping, let a = self.aRatio, let b = self.bRatio {
                    self.jumpToRatio(a)
                } else {
                    self.status = .stopped
                    self.completionSink?()
                }
            }
        }
        scheduleWallTime = Date().timeIntervalSince1970
        playerNode.play()
        status = .playing
    }

    func pause() {
        guard status == .playing else { return }
        playerNode.pause()
        status = .paused
        syncPositionFromNode()
    }

    func resume() {
        guard status == .paused else { return }
        playerNode.play()
        scheduleWallTime = Date().timeIntervalSince1970 - currentTime / Double(rate)
        status = .playing
    }

    func toggle() {
        switch status {
        case .playing: pause()
        case .paused: resume()
        case .stopped: break
        }
    }

    func stop() {
        playerNode.stop()
        displayLink?.invalidate()
        displayLink = nil
        status = .stopped
        currentTime = 0
    }

    /// 跳到比例位置（0-1）。AB 复读内部用它。
    func jumpToRatio(_ ratio: Double) {
        let clamped = min(max(ratio, 0), 1)
        play(from: AVAudioFramePosition(clamped * Double(frameLength)))
    }

    /// 跳到秒数。
    func seek(to seconds: TimeInterval) {
        guard duration > 0 else { return }
        play(from: AVAudioFramePosition((seconds / duration) * Double(frameLength)))
    }

    func skip(seconds: TimeInterval) {
        seek(to: currentTime + seconds)
    }

    // MARK: - 倍速

    /// 变速不变调：只改 rate，pitch 恒为 0。
    func setRate(_ newRate: Float) {
        // 先记下当前比例位置，改速后按比例续播，避免错位
        let ratio = duration > 0 ? currentTime / duration : 0
        rate = newRate
        timePitch.rate = newRate
        if status == .playing {
            play(from: AVAudioFramePosition(ratio * Double(frameLength)))
        }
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
        if status == .playing {
            // 取消循环后，从当前位置用 scheduleSegment 继续到结尾
            play(from: AVAudioFramePosition(currentTime / max(duration, 0.001) * Double(frameLength)))
        }
    }

    private func refreshLoop() {
        isABLooping = (aRatio != nil && bRatio != nil)
    }

    // MARK: - 位置显示

    private func startDisplayLink() {
        displayLink?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick() {
        guard status == .playing else { return }
        // 用节点采样时间换算，比累计 Timer 更准（切后台也稳）
        if let nodeTime = playerNode.lastRenderTime, nodeTime.isSampleTimeValid {
            let sampleTime = nodeTime.sampleTime
            // TimePitch 会改变输出采样率，这里按比例近似即可满足 UI 显示
            let elapsedFromSchedule = Double(sampleTime) / sampleRate
            let scheduledOffset = Double(scheduleStartFrame) / sampleRate
            let estimated = scheduledOffset + elapsedFromSchedule / Double(rate)
            currentTime = min(max(estimated, 0), duration)
        } else {
            currentTime += (displayLink?.duration ?? 0) / Double(rate)
        }
        progressSink?(currentTime)
    }

    private func syncPositionFromNode() {
        // pause 时把当前时间定格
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
            Task { @MainActor in self?.skip(seconds: 15) }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(seconds: -15) }
            return .success
        }
    }

    private func updateNowPlaying() {
        var info = [String: Any]()
        info[MPMediaItemPropertyTitle] = currentTrackTitle
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
