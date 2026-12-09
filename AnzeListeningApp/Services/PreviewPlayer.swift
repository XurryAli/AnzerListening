import Foundation
import AVFoundation
import OSLog

/// 资源库「试听」播放器：与核心 AudioEngine 完全独立。
/// 只播本地缓存文件（由 AppState.localFileURL(forFile:) 先落盘），
/// 不写播放记录、不进队列、不占锁屏。
@MainActor
final class PreviewPlayer: ObservableObject {
    @Published var isPlaying = false
    @Published var playingID: String?
    @Published var errorMessage = ""
    /// 正在准备（下载）中的文件 id
    @Published var preparingID: String?
    @Published var progress: Double = 0

    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private let logger = Logger(subsystem: "com.anze.listening", category: "preview")

    init() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            logger.error("预览音频会话配置失败：\(error.localizedDescription)")
        }
    }

    func toggle(id: String, url: URL) {
        if playingID == id && isPlaying {
            pause()
            return
        }
        play(id: id, url: url)
    }

    func play(id: String, url: URL) {
        cleanup()
        preparingID = nil
        errorMessage = ""
        guard url.isFileURL else {
            errorMessage = "只能试听已缓存的音频"
            return
        }

        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        let player = AVPlayer(playerItem: item)
        self.player = player
        playingID = id

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isPlaying = true
                    player.play()
                case .failed:
                    self.errorMessage = AudioEngine.describe(error: observed.error)
                    self.isPlaying = false
                default:
                    break
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.playingID = nil
            }
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func resume() {
        guard player != nil else { return }
        player?.play()
        isPlaying = true
    }

    func stop() {
        cleanup()
        playingID = nil
        isPlaying = false
    }

    private func cleanup() {
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        player = nil
    }
}
