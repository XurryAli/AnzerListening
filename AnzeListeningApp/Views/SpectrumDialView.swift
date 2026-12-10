import SwiftUI

// MARK: - 播放页背景
//
// 网易云那种「封面放大 → 高斯模糊 → 压暗」的沉浸底，我们没有专辑封面，
// 于是用两层大半径径向光（暖橙 + 紫）压进深棕黑底色里。
//
// 刻意不用 `.blur()`：大半径高斯模糊每帧都要重采样，而播放页每帧都在动。
// 径向渐变本身就是柔和过渡，效果接近、开销几乎为零。
//
// 上一版这里还压了一层全屏 `.ultraThinMaterial`。已经拿掉：
// 那不是"静态的一层灰"，而是一个**每帧都要重新取样它下面所有内容**的实时模糊，
// 叠在一个 60fps 的动效底下，等于给每一帧加了一次全屏模糊 —— 播放页发卡
// 一多半是它造成的。视觉上它只有 0.10 的不透明度，去掉基本看不出来。

struct PlayerBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: "2C1D16"), Color(hex: "0F0B09")],
                           startPoint: .top, endPoint: .bottom)

            RadialGradient(colors: [Palette.primary.opacity(0.46), Palette.primary.opacity(0)],
                           center: UnitPoint(x: 0.5, y: 0.24),
                           startRadius: 0, endRadius: 380)

            RadialGradient(colors: [Palette.purple.opacity(0.34), Palette.purple.opacity(0)],
                           center: UnitPoint(x: 0.1, y: 0.78),
                           startRadius: 0, endRadius: 320)

            // 四周压暗，把视线收到中间的圆盘上
            RadialGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.46)],
                           center: .center, startRadius: 150, endRadius: 460)

            // 原来这里是一层 .ultraThinMaterial（全屏实时模糊）。
            // 换成一层几乎无感的纯色，观感一样，但不再每帧做一次模糊。
            Color.white.opacity(0.015)
        }
        .ignoresSafeArea()
    }
}

// MARK: - 环形频谱动效
//
// 形状参考网易云播放页：中间一个唱片圆盘，外圈一圈长短不一的细条。
// 长度**逐帧来自真实音频频谱**（SpectrumAnalyzer 里离线算好的数据），
// 不是正弦假波：低频在右侧冲起来、高频细碎地抖，跟着音乐走。
//
// ## 这一版为什么快
//
// 上一版"卡、不细滑"是三个原因叠在一起：
//   1. **帧率上限 30fps**：`TimelineView(.animation(minimumInterval: 1/30))`。
//      60Hz 屏幕上 30fps 就已经是"每两帧跳一次"，120Hz 上更明显。
//   2. **每帧 72 次绘制调用**：72 根条各自 `context.stroke`，每根一次状态切换。
//   3. **每帧重建一棵 SwiftUI 视图树**：圆盘渐变、高光、两道细纹、SF Symbol
//      全部塞在 TimelineView 里，每帧都要重新布局 + 重新栅格化一遍。
//      尤其是 SF Symbol 的矢量图标，每帧重画一次非常贵。
//
// 现在：
//   · 60fps（`1/60`），肉眼已经连续；
//   · 72 根条按亮度分成 5 档，同档合并成一条 Path —— 每帧只剩 5 次 stroke；
//   · 72 根条的朝向（sin/cos）在编译期算好存成常量，每帧不再做三角函数；
//   · 圆盘渐变 / 高光 / 细纹 / 条**全部在一次 Canvas 绘制里完成**，
//     不再经 SwiftUI 布局系统；
//   · SF Symbol 挪到 Canvas 外面，是静态图层，一次栅格化后不再变。
//   · 旋转仍然用**单调时钟**（只增不减），暂停时把角度结进 spinBase，
//     恢复时不跳；频谱取帧用平滑时钟，只在真的跳播时重新锚定。

struct SpectrumDialView: View {
    @ObservedObject var spectrum: SpectrumAnalyzer
    @ObservedObject var audio: AudioEngine
    var diameter: CGFloat
    var isPlaying: Bool

    // 显示时钟（频谱取帧用）
    @State private var clockDate = Date()
    @State private var clockTime: TimeInterval = 0
    /// 显示时钟的速率：正常时等于播放倍速，有小相位差时在 ±4% 内微调
    @State private var clockRate: Double = 1

    // 旋转时钟
    @State private var spinDate = Date()
    @State private var spinBase: Double = 0

    /// 外圈角速度（度/秒）。慢一点才像"转"，快了像风扇
    private let ringSpeed: Double = 5.5
    /// 中间圆盘的角速度：比外圈更慢，两者不完全同步才有层次
    private let diskSpeed: Double = 4.0

    // 常量表：72 根条的方向向量。
    // 原来每帧要算 72 次 sin/cos，现在只在类型加载时算一次。
    private static let barCount = 72
    private static let directions: [CGPoint] = (0..<72).map { index in
        let angle = Double(index) / 72.0 * 2 * .pi - .pi / 2
        return CGPoint(x: CGFloat(cos(angle)), y: CGFloat(sin(angle)))
    }

    private var coverRadius: CGFloat { diameter / 2 * 0.64 }

    var body: some View {
        ZStack {
            // 圆盘的落地阴影：**静态**放在 TimelineView 外面。
            // 放在里面每帧重算高斯模糊，是纯粹的浪费（而且必掉帧）。
            Circle()
                .fill(Color.black.opacity(0.42))
                .frame(width: coverRadius * 2, height: coverRadius * 2)
                .blur(radius: 22)
                .offset(y: 14)

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { context in
                let spin = spinBase + max(context.date.timeIntervalSince(spinDate), 0) * ringSpeed
                let shown = displayTime(at: context.date)

                Canvas { canvas, size in
                    paint(canvas, size: size,
                          levels: spectrum.levels(at: shown),
                          angle: spin,
                          ready: spectrum.isReady,
                          breath: shown)
                }
            }

            // 中间的波形图标：静态图层，不参与每帧重绘。
            Image(systemName: "waveform")
                .font(.system(size: coverRadius * 0.52, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.94))
        }
        .frame(width: diameter, height: diameter)
        .onChange(of: audio.currentTime) { _, value in
            resync(to: value)
        }
        .onChange(of: isPlaying) { _, playing in
            let now = Date()
            if playing {
                // 恢复播放：从冻结的角度接着转，时间从当前进度重新起算
                spinDate = now
                clockDate = now
                clockTime = audio.currentTime
                clockRate = Double(audio.rate)
            } else {
                // 暂停：把已转过的角度结进 spinBase，画面就停在这一格
                spinBase += max(now.timeIntervalSince(spinDate), 0) * ringSpeed
                spinDate = now
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isPlaying ? "正在播放，频波动效" : "已暂停")
    }

    // MARK: 显示时钟

    /// 画面当前显示的播放时刻（连续、单调）。
    private func displayTime(at date: Date) -> TimeInterval {
        // 暂停 / 拖进度时直接跟真实进度走：这时候没有"每帧推进"的需求，
        // 也就不会有锯齿波
        guard isPlaying else { return audio.currentTime }
        return clockTime + max(date.timeIntervalSince(clockDate), 0) * clockRate
    }

    /// 收到真实进度时校准。
    ///
    /// 关键点：**不要每次都重新锚定**。`currentTime` 本身是 0.25 秒粒度的，
    /// 每次都硬对齐就会得到一个锯齿波（每秒 4 次的回退），那就是抖动。
    /// 这里只在"真跳播"（偏差 > 0.28 秒）时硬对齐，其余情况用调速慢慢追。
    private func resync(to value: TimeInterval) {
        let now = Date()
        let shown = clockTime + max(now.timeIntervalSince(clockDate), 0) * clockRate
        let error = value - shown

        guard abs(error) > 0.28 else {
            // 相位差很小：不动锚点，只把速率调快/调慢一点点（最多 ±4%），
            // 几秒钟内自然对齐，画面上完全看不出来
            let base = max(Double(audio.rate), 0.1)
            clockRate = base + min(max(error / 1.2, -0.04), 0.04)
            return
        }

        // 真跳播：重新锚定，并把速率复位
        clockDate = now
        clockTime = value
        clockRate = Double(audio.rate)
    }

    // MARK: 一次画完整块动效

    /// 全部图元在一次 Canvas 里按顺序画完：
    /// 圆盘渐变 → 左上高光 → 两道唱片细纹 → 外圈 72 根条。
    private func paint(_ ctx: GraphicsContext, size: CGSize,
                       levels: [Float], angle: Double, ready: Bool, breath: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let outer = min(size.width, size.height) / 2
        guard outer > 2 else { return }

        let discRadius = outer * 0.64
        let discRect = CGRect(x: center.x - discRadius, y: center.y - discRadius,
                              width: discRadius * 2, height: discRadius * 2)
        let discPath = Path(ellipseIn: discRect)

        // ① 圆盘：主色↔紫色的角向渐变，随角度慢慢转。
        // 直接给 shading 一个起始角，不去改坐标系 —— 条的位置就不会被带着转。
        ctx.fill(discPath, with: .conicGradient(
            Gradient(colors: [Palette.primary, Palette.primary, Palette.purple, Palette.primary]),
            center: center,
            angle: .degrees(angle)))

        // ② 左上高光（只画在圆盘内，fill(path:) 自带裁剪）
        ctx.fill(discPath, with: .radialGradient(
            Gradient(colors: [Color.white.opacity(0.30), Color.white.opacity(0)]),
            center: CGPoint(x: discRect.minX + discRadius * 0.30,
                            y: discRect.minY + discRadius * 0.22),
            startRadius: 0,
            endRadius: discRadius))

        // ③ 两道唱片细纹
        let ring1 = discRadius - discRadius * 0.20
        let ring2 = discRadius - discRadius * 0.34
        ctx.stroke(Path(ellipseIn: CGRect(x: center.x - ring1, y: center.y - ring1,
                                          width: ring1 * 2, height: ring1 * 2)),
                   with: .color(Color.white.opacity(0.13)), lineWidth: 1)
        ctx.stroke(Path(ellipseIn: CGRect(x: center.x - ring2, y: center.y - ring2,
                                          width: ring2 * 2, height: ring2 * 2)),
                   with: .color(Color.white.opacity(0.09)), lineWidth: 1)

        // ④ 外圈竖条：按亮度分 5 档合批，每帧只有 5 次 stroke
        let baseRadius = outer * 0.655
        let lineWidth = max(1.6, outer * 0.013)
        let bucketCount = 5
        var paths = [Path](repeating: Path(), count: bucketCount)
        var levelSums = [Float](repeating: 0, count: bucketCount)
        var counts = [Int](repeating: 0, count: bucketCount)

        for index in 0..<Self.barCount {
            // 频谱还没算完（开头一两秒）时给一圈轻微起伏的短条，
            // 否则整圈只剩 0.042 的极短刺，看上去像"动效坏了"。
            let level: Float
            if ready {
                level = self.level(at: index, levels: levels)
            } else {
                level = Float(0.13 + 0.09 * sin(breath * 2.2 + Double(index) * 0.26))
            }

            let bucket = min(max(Int(level * Float(bucketCount - 1) + 0.5), 0), bucketCount - 1)
            let direction = Self.directions[index]
            let length = outer * (0.042 + 0.295 * CGFloat(level))
            let tip = baseRadius + length

            paths[bucket].move(to: CGPoint(x: center.x + baseRadius * direction.x,
                                           y: center.y + baseRadius * direction.y))
            paths[bucket].addLine(to: CGPoint(x: center.x + tip * direction.x,
                                              y: center.y + tip * direction.y))
            levelSums[bucket] += level
            counts[bucket] += 1
        }

        for bucket in 0..<bucketCount where counts[bucket] > 0 {
            let average = levelSums[bucket] / Float(counts[bucket])
            ctx.stroke(paths[bucket],
                       with: .color(Color.white.opacity(0.26 + 0.62 * Double(average))),
                       style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        }
    }

    /// 把 32 段频谱平滑铺到 72 根条上（线性插值，避免出现明显的"台阶"）
    private func level(at index: Int, levels: [Float]) -> Float {
        guard levels.count > 1 else { return levels.first ?? 0 }
        let position = Double(index) / Double(Self.barCount) * Double(levels.count - 1)
        let low = min(Int(position), levels.count - 1)
        let high = min(low + 1, levels.count - 1)
        let fraction = Float(position - Double(low))
        return levels[low] * (1 - fraction) + levels[high] * fraction
    }
}
