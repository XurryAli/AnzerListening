import SwiftUI
import QuartzCore

// MARK: - 播放页背景
//
// 网易云那种「封面放大 → 高斯模糊 → 压暗」的沉浸底，我们没有专辑封面，
// 于是用两层大半径径向光（暖橙 + 紫）压进深棕黑底色里。
//
// 刻意不用 `.blur()`：大半径高斯模糊每帧都要重采样，而播放页每帧都在动。
// 径向渐变本身就是柔和过渡，效果接近、开销几乎为零。
//
// 另外这里曾经压过一层全屏 `.ultraThinMaterial`，已经拿掉：
// 那不是"静态的一层灰"，而是一个**每帧重新取样下方所有内容**的实时模糊，
// 叠在一个高帧率动效底下，等于给每一帧再加一次全屏模糊。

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
// ## 技术路径
//
// 前两版都是「SwiftUI 每帧重算 + Canvas 重画」：提到 60fps、72 次绘制调用合并成
// 5 次、视图树收进一层 —— 依然卡。这条路本身就有天花板：
// `TimelineView` 每帧要走一遍 SwiftUI 更新 → 求值 → Core Graphics 重栅格化，
// 而主线程同一时刻还在处理播放进度回传、列表、滚动，一忙就掉帧。
//
// 现在换成**显卡画**：整块动效由一段片元着色器按像素算出来，
// MTKView 自带 CADisplayLink，按屏幕刷新率（ProMotion 120Hz）驱动。
// SwiftUI 完全不参与每帧 —— 每帧只填 82 个 float 的 uniform、编一次 draw call，
// 主线程几乎没有工作量，所以不会因为别处忙而被拖慢。
//
// 频谱数据本身只有 21.5 帧/秒，所以相邻两帧 A、B 一起送进 GPU 按比例插值：
// 数据仍是 21.5Hz，画面却是 120Hz，条形变化连续、没有台阶。
//
// 万一拿不到 Metal 管线（极少数设备/系统情况），自动退回下面那套 Canvas 实现，
// 只是没那么快，但不会白屏。

struct SpectrumDialView: View {
    @ObservedObject var spectrum: SpectrumAnalyzer
    @ObservedObject var audio: AudioEngine
    var diameter: CGFloat
    var isPlaying: Bool

    /// 两条时钟（旋转 / 显示进度）。放在普通对象里，改它不会触发视图更新。
    @State private var timeline = DialTimeline()

    private var coverRadius: CGFloat { diameter / 2 * 0.64 }

    var body: some View {
        ZStack {
            // 圆盘的落地阴影：静态层，一次栅格化后不再变
            Circle()
                .fill(Color.black.opacity(0.42))
                .frame(width: coverRadius * 2, height: coverRadius * 2)
                .blur(radius: 22)
                .offset(y: 14)

            if DialPipeline.isReady {
                DialMetalRepresentable(timeline: timeline, analyzer: spectrum, isPlaying: isPlaying)
                    .frame(width: diameter, height: diameter)
                    .allowsHitTesting(false)
            } else {
                fallbackCanvas
            }

            // 中间的波形图标：静态图层，不参与每帧重绘
            Image(systemName: "waveform")
                .font(.system(size: coverRadius * 0.52, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.94))
        }
        .frame(width: diameter, height: diameter)
        // 打开播放页时可能已经在播了：先把时钟锚到当前进度，
        // 否则第一帧会从 0 秒开始取频谱（画面会"错位"一下）
        .onAppear {
            let now = CACurrentMediaTime()
            timeline.restartSpin(at: now)
            timeline.anchorClock(to: audio.currentTime,
                                 rate: max(Double(audio.rate), 0.1), at: now)
        }
        .onChange(of: audio.currentTime) { _, value in
            resync(to: value)
        }
        .onChange(of: isPlaying) { _, playing in
            let now = CACurrentMediaTime()
            if playing {
                // 恢复播放：从定格的角度接着转，进度从当前值重新起算
                timeline.restartSpin(at: now)
                timeline.anchorClock(to: audio.currentTime,
                                     rate: max(Double(audio.rate), 0.1), at: now)
            } else {
                // 暂停：把已转过的角度结进 spinBase，画面就停在这一格
                timeline.freezeSpin(at: now)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isPlaying ? "正在播放，频波动效" : "已暂停")
    }

    // MARK: - 显示时钟校准
    //
    // 关键点：**不要每次都重新锚定**。`currentTime` 本身是 0.25 秒粒度的，
    // 每次都硬对齐就会得到一个锯齿波（每秒 4 次的回退），那就是抖动。
    // 这里只在"真跳播"（偏差 > 0.28 秒）时硬对齐，其余情况用调速慢慢追。

    private func resync(to value: TimeInterval) {
        let now = CACurrentMediaTime()
        let shown = timeline.time(at: now)
        let error = value - shown

        guard abs(error) > 0.28 else {
            let base = max(Double(audio.rate), 0.1)
            timeline.setRate(base + min(max(error / 1.2, -0.04), 0.04), at: now)
            return
        }
        timeline.anchorClock(to: value, rate: max(Double(audio.rate), 0.1), at: now)
    }

    // MARK: - 兜底：Canvas 60fps
    //
    // 只有拿不到 Metal 管线时才会走到这里，视觉与着色器那套保持一致。

    private var fallbackCanvas: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { _ in
            let now = CACurrentMediaTime()
            let spin = timeline.angle(at: now)
            let shown = timeline.time(at: now)

            Canvas { canvas, size in
                paint(canvas, size: size,
                      levels: spectrum.levels(at: shown),
                      angle: spin,
                      ready: spectrum.isReady,
                      breath: shown)
            }
        }
    }

    // 常量表：72 根条的方向向量（只在类型加载时算一次）
    private static let barCount = 72
    private static let directions: [CGPoint] = (0..<72).map { index in
        let angle = Double(index) / 72.0 * 2 * .pi - .pi / 2
        return CGPoint(x: CGFloat(cos(angle)), y: CGFloat(sin(angle)))
    }

    /// 全部图元一次画完：圆盘渐变 → 左上高光 → 两道细纹 → 72 根条（按亮度分 5 档合批）
    private func paint(_ ctx: GraphicsContext, size: CGSize,
                       levels: [Float], angle: Double, ready: Bool, breath: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let outer = min(size.width, size.height) / 2
        guard outer > 2 else { return }

        let discRadius = outer * 0.64
        let discRect = CGRect(x: center.x - discRadius, y: center.y - discRadius,
                              width: discRadius * 2, height: discRadius * 2)
        let discPath = Path(ellipseIn: discRect)

        // ① 圆盘：主色↔紫色的角向渐变，随角度慢慢转
        ctx.fill(discPath, with: .conicGradient(
            Gradient(colors: [Palette.primary, Palette.primary, Palette.purple, Palette.primary]),
            center: center,
            angle: .degrees(angle)))

        // ② 左上高光（只画在圆盘内，fill(path:) 自带裁剪）
        ctx.fill(discPath, with: .radialGradient(
            Gradient(colors: [Color.white.opacity(0.30), Color.white.opacity(0)]),
            center: CGPoint(x: discRect.minX + discRect.width * 0.30,
                            y: discRect.minY + discRect.height * 0.22),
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

        // ④ 外圈竖条
        let baseRadius = outer * 0.655
        let lineWidth = max(1.6, outer * 0.013)
        let bucketCount = 5
        var paths = [Path](repeating: Path(), count: bucketCount)
        var levelSums = [Float](repeating: 0, count: bucketCount)
        var counts = [Int](repeating: 0, count: bucketCount)

        for index in 0..<Self.barCount {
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
