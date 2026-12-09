import Foundation
import AVFoundation
import OSLog

/// 资源库「点听预览」播放器：与核心 AudioEngine 完全独立。
/// 只做播放/暂停，不写播放记录、不进听单/计划队列、不显示锁屏信息。
@MainActor
final class PreviewPlayer: ObservableObject {
    @Published var isPlaying = false
    @Published var playingID: String?
    @Published var errorMessage = ""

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

    /// 切换播放：同一 id 再次点击则暂停；不同 id 则切换。
    func toggle(id: String, url: URL) async {
        if playingID == id && isPlaying {
            pause()
            return
        }
        await play(id: id, url: url)
    }

    func play(id: String, url: URL) async {
        cleanup()

        let asset: AVURLAsset
        if url.isFileURL {
            asset = AVURLAsset(url: url)
        } else {
            let headers = ["User-Agent": "pan.baidu.com", "Referer": "https://pan.baidu.com/"]
            asset = StreamResourceLoader.asset(realURL: url, headers: headers)
        }
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain

        player = AVPlayer(playerItem: item)
        playingID = id
        isPlaying = true
        errorMessage = ""

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                if observed.status == .failed {
                    self.errorMessage = observed.error?.localizedDescription ?? "预览失败"
                    self.isPlaying = false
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

        player?.play()
    }

    func pause() {
        player?.pause()
        isPlaying = false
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
