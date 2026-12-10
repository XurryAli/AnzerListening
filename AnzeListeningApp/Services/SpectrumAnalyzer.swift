import AVFoundation
import Accelerate
import Combine

/// 音频频谱分析器。
///
/// 思路：**离线分析 + 按播放进度取帧**。
///
/// 为什么不去监听 AVPlayer 的实时音频流（MTAudioProcessingTap）：
/// 那条路要在音频渲染线程里做 FFT、再跨线程发布，代码复杂、真机行为还受
/// 解码格式影响；一旦出问题就是"有声无动效"或者直接静音。
/// 而这个 App 播的都是本地文件，完全可以一次读完走 FFT，把每秒 ≈10.7 帧的
/// 频段能量存下来。之后视图按播放时间查表 —— 时间对齐是精确的，AB 复读、
/// 倍速、拖动进度都会自然跟得上，而且对播放管线零侵入。
///
/// 三个性能要点（上一版播放时会拖慢整机，都在这两点上）：
/// 1. **帧表不走 `@Published`**：几万行的嵌套数组一旦发布，所有观察者都要重算一轮 body；
///    动效那边是直接按帧读的，根本不需要"通知"。
/// 2. 分析任务跑在 `.background` 优先级，并且**可取消**：换歌时旧任务必须马上退场，
///    否则连点几首就是几个 FFT 循环同时抢 CPU。
/// 3. 每 128 帧让出一次执行权（`Task.yield`），长文件的解码不会把几个核吃满。
@MainActor
final class SpectrumAnalyzer: ObservableObject {

    static let bandCount = 32
    static let emptyLevels = [Float](repeating: 0, count: bandCount)

    /// 每帧一组的频段能量，值域 0…1。**刻意不是 @Published**（见类注释）
    private(set) var frames: [[Float]] = []
    /// 分析完成（用来区分"还在算"和"这首真的没有频谱"）
    @Published private(set) var isReady = false

    /// 相邻两帧的时间间隔（秒）
    private(set) var frameStep: Double = 4096.0 / 44100.0

    private var loadTask: Task<Void, Never>?
    private var loadedURL: URL?

    /// 换歌时调用。同一个 URL 不重复分析。
    func load(url: URL) {
        if loadedURL == url { return }
        loadedURL = url
        loadTask?.cancel()
        frames = []
        isReady = false

        loadTask = Task.detached(priority: .background) { [weak self] in
            let result = await SpectrumAnalyzer.analyze(url: url)
            guard !Task.isCancelled, let result else { return }
            await self?.apply(result)
        }
    }

    private func apply(_ result: (frames: [[Float]], step: Double)) {
        frames = result.frames
        frameStep = result.step
        isReady = !result.frames.isEmpty
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        loadedURL = nil
        frames = []
        isReady = false
    }

    /// 取某一播放时刻的频段能量。超出范围就夹到首尾帧。
    func levels(at time: TimeInterval) -> [Float] {
        guard !frames.isEmpty else { return Self.emptyLevels }
        guard time.isFinite, time > 0 else { return frames[0] }
        let index = Int(time / frameStep)
        return frames[min(max(index, 0), frames.count - 1)]
    }

    // MARK: - 分析

    /// 4096 点 FFT / 4096 跳（顶部窗口 2048），44.1kHz 下约 10.7 帧/秒。
    /// 帧率再高对肉眼没用（GPU 会在相邻两帧之间插值），内存和 CPU 却会翻倍。
    nonisolated static func analyze(url: URL) async -> (frames: [[Float]], step: Double)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 1000 else { return nil }

        let bands = 32
        let fftSize = 2048
        let hop = 4096
        let binCount = fftSize / 2
        let binHz = sampleRate / Double(fftSize)

        // 只分析前 30 分钟：一小时的文件也没人会在播放页盯频谱，
        // 但分析它要吃掉几百 MB 内存、并让设备热起来。
        let maxSeconds: Double = 1800
        let totalFrames = Int(min(Double(file.length), maxSeconds * sampleRate))

        // 对数频段：低频窄、高频宽，符合听感，也让条形不会全挤在低频。
        let fMin = max(50.0, binHz * 2)
        let fMax = min(14000.0, sampleRate / 2 - binHz)
        guard fMax > fMin else { return nil }

        var ranges: [(Int, Int)] = []
        ranges.reserveCapacity(bands)
        for i in 0..<bands {
            let lo = fMin * pow(fMax / fMin, Double(i) / Double(bands))
            let hi = fMin * pow(fMax / fMin, Double(i + 1) / Double(bands))
            var l = max(Int(lo / binHz), 1)
            var h = max(Int(hi / binHz), l)
            l = min(l, binCount - 1)
            h = min(max(h, l), binCount - 1)
            ranges.append((l, h))
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(hop)) else { return nil }

        var window = [Float](repeating: 1, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let log2n = vDSP_Length(log2(Double(fftSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        var raw: [[Float]] = []
        raw.reserveCapacity(totalFrames / hop + 2)

        var real = [Float](repeating: 0, count: binCount)
        var imag = [Float](repeating: 0, count: binCount)
        var windowed = [Float](repeating: 0, count: fftSize)
        var mags = [Float](repeating: 0, count: binCount)

        var processed = 0
        var iterations = 0
        while processed < totalFrames {
            // 换歌了就别再算：每一步都查一次取消，长时间解码不会白烧 CPU
            if Task.isCancelled { return nil }
            iterations += 1
            // 每 128 帧让出一次执行权，避免长时间占满后台核心
            if iterations % 128 == 0 { await Task.yield() }

            let want = AVAudioFrameCount(min(hop, totalFrames - processed))
            buffer.frameLength = 0
            do { try file.read(into: buffer, frameCount: want) } catch { break }
            let got = Int(buffer.frameLength)
            if got <= 0 { break }
            guard let channels = buffer.floatChannelData else { break }
            let channelCount = Int(format.channelCount)
            // 顶部 2048 个采样做一帧；不足一帧的部分补零，避免末尾爆音
            let usable = min(got, fftSize)

            for i in 0..<fftSize { windowed[i] = 0 }
            for i in 0..<usable {
                var sum: Float = 0
                for c in 0..<channelCount { sum += channels[c][i] }
                windowed[i] = (sum / Float(channelCount)) * window[i]
            }

            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    windowed.withUnsafeBufferPointer { wp in
                        wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: binCount) { cp in
                            vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(binCount))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(binCount))
                }
            }

            var row = [Float](repeating: 0, count: bands)
            for b in 0..<bands {
                let (l, h) = ranges[b]
                var peak: Float = 0
                if l <= h {
                    for k in l...h where mags[k] > peak { peak = mags[k] }
                }
                row[b] = peak
            }
            raw.append(row)

            processed += got
            if got < hop { break }
        }

        guard !raw.isEmpty else { return nil }
        if Task.isCancelled { return nil }

        // 归一化基准取 99 分位而不是最大值：偶尔一声爆音不会把整首的动效压平。
        // 抽样（每 4 帧取一帧）就够估分位，没必要把上百万个浮点数全排序一遍。
        var pool: [Float] = []
        pool.reserveCapacity(raw.count / 4 * bands + bands)
        for (index, row) in raw.enumerated() where index % 4 == 0 {
            pool.append(contentsOf: row)
        }
        pool.sort()
        let reference = max(pool[min(pool.count - 1, Int(Double(pool.count) * 0.99))], 1e-6)

        // 快升慢降：条形冲上去要快、落下来要缓，这是"跳动感"的关键，
        // 否则每帧数值独立，看上去就是一片乱闪。
        var smoothed = [Float](repeating: 0, count: bands)
        var out: [[Float]] = []
        out.reserveCapacity(raw.count)
        for row in raw {
            var level = [Float](repeating: 0, count: bands)
            for b in 0..<bands {
                let normalized = min(max(row[b] / reference, 0), 1)
                let shaped = pow(normalized, 0.62)
                let previous = smoothed[b]
                let value = shaped >= previous ? shaped : previous * 0.76 + shaped * 0.24
                smoothed[b] = value
                level[b] = value
            }
            out.append(level)
        }

        return (out, Double(hop) / sampleRate)
    }
}
