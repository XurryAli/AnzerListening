import SwiftUI

// MARK: - 播放页背景
//
// 网易云那种「封面放大 → 高斯模糊 → 压暗」的沉浸底，我们没有专辑封面，
// 于是用两层大半径径向光（暖橙 + 紫）压进深棕黑底色里，再罩一层极淡的
// 系统材质 —— 深浅色模式下都能保证上面的白字可读。
//
// 刻意不用 `.blur()`：大半径高斯模糊每帧都要重采样，而播放页每帧都在动。
// 径向渐变本身就是柔和过渡，效果接近、开销几乎为零。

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

            // 一层很淡的系统材质：跟系统"毛玻璃"同一套质感，深色下也不发灰
            Rectangle().fill(.ultraThinMaterial).opacity(0.10)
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
// ## 为什么会有"抖动"，这一版怎么解掉
//
// 上一版所有动画都挂在 `drift = now - anchorDate` 上，而 `anchorDate` 每收到一次
// 真实进度（`currentTime` 每秒只更新 4 次）就被重置成 0：
//   · 外圈旋转用 `spin * 4°` → 每 0.25 秒**硬回退** 1 度再往前走，4Hz 的抖动；
//   · 频谱取帧用的时间也在同一瞬间往回跳，整圈亮度跟着抖。
// 两处叠在一起，肉眼就是"圆盘在抖"。
//
// 现在：
//   · 旋转用**单调时钟**（spinBase + 经过秒数 × 角速度），只增不减，
//     暂停时把角度冻结在 spinBase 里，恢复时不跳；
//   · 频谱取帧改用**平滑时钟**：只在真的跳播（seek / 切歌 / A-B 回跳）时才重新锚定，
//     平时的相位差用 ±4% 的调速慢慢吃掉，绝不回退；
//   · 角度直接画进 Canvas（不再用 rotationEffect），没有变换插值。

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

    private let barCount = 72
    /// 外圈角速度（度/秒）。慢一点才像"转"，快了像风扇
    private let ringSpeed: Double = 5.5
    /// 中间圆盘的角速度：比外圈更慢，两者不完全同步才有层次
    private let diskSpeed: Double = 4.0

    private var coverRadius: CGFloat { diameter / 2 * 0.64 }

    var body: some View {
        ZStack {
            // 圆盘的落地阴影：**静态**放在 TimelineView 外面。
            // 放在里面每帧重算高斯模糊，30fps 下是纯粹的浪费（还可能掉帧）。
            Circle()
                .fill(Color.black.opacity(0.42))
                .frame(width: coverRadius * 2, height: coverRadius * 2)
                .blur(radius: 22)
                .offset(y: 14)

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
                let spin = spinBase + max(context.date.timeIntervalSince(spinDate), 0) * ringSpeed
                let shown = displayTime(at: context.date)
                let levels = spectrum.levels(at: shown)

                ZStack {
                    barsLayer(levels: levels, angle: spin, breath: shown)
                    diskLayer(angle: spin * (diskSpeed / ringSpeed))
                }
                .frame(width: diameter, height: diameter)
            }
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

    // MARK: 外圈竖条

    private func barsLayer(levels: [Float], angle: Double, breath: Double) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = min(size.width, size.height) / 2
            let base = outer * 0.655
            let sweep = angle * .pi / 180
            let ready = spectrum.isReady

            for index in 0..<barCount {
                let position = Double(index) / Double(barCount)
                let direction = position * 2 * .pi - .pi / 2 + sweep
                // 频谱还没算完（开头一两秒）时给一圈轻微起伏的短条，
                // 否则整圈只剩 0.042 的极短刺，看上去像"动效坏了"。
                let level: Float
                if ready {
                    level = self.level(at: index, levels: levels)
                } else {
                    level = Float(0.13 + 0.09 * sin(breath * 2.2 + Double(index) * 0.26))
                }
                let length = outer * (0.042 + 0.295 * CGFloat(level))
                var path = Path()
                path.move(to: point(center, radius: base, angle: direction))
                path.addLine(to: point(center, radius: base + length, angle: direction))
                context.stroke(
                    path,
                    with: .color(.white.opacity(0.26 + 0.62 * Double(level))),
                    style: StrokeStyle(lineWidth: max(1.6, outer * 0.013), lineCap: .round)
                )
            }
        }
    }

    /// 把 32 段频谱平滑铺到 72 根条上（线性插值，避免出现明显的"台阶"）
    private func level(at index: Int, levels: [Float]) -> Float {
        guard levels.count > 1 else { return levels.first ?? 0 }
        let position = Double(index) / Double(barCount) * Double(levels.count - 1)
        let low = min(Int(position), levels.count - 1)
        let high = min(low + 1, levels.count - 1)
        let fraction = Float(position - Double(low))
        return levels[low] * (1 - fraction) + levels[high] * fraction
    }

    private func point(_ center: CGPoint, radius: CGFloat, angle: Double) -> CGPoint {
        CGPoint(x: center.x + radius * CGFloat(cos(angle)),
                y: center.y + radius * CGFloat(sin(angle)))
    }

    // MARK: 中间唱片圆盘

    /// 圆盘**缓慢自转**：转的是角向渐变（主色 ↔ 紫色）。
    /// 只转渐变、不转整体 —— 中间的波形图标必须保持正的，整个圆一转字就歪了。
    private func diskLayer(angle: Double) -> some View {
        ZStack {
            Circle()
                .fill(AngularGradient(
                    gradient: Gradient(colors: [Palette.primary,
                                                Palette.primary,
                                                Palette.purple,
                                                Palette.primary]),
                    center: .center
                ))
                .rotationEffect(.degrees(angle))

            // 左上角高光，让圆盘有实体感（静态）
            Circle()
                .fill(RadialGradient(colors: [Color.white.opacity(0.30), Color.white.opacity(0)],
                                     center: UnitPoint(x: 0.30, y: 0.22),
                                     startRadius: 0, endRadius: coverRadius))

            // 两道唱片细纹
            Circle().stroke(Color.white.opacity(0.13), lineWidth: 1)
                .padding(coverRadius * 0.20)
            Circle().stroke(Color.white.opacity(0.09), lineWidth: 1)
                .padding(coverRadius * 0.34)

            Image(systemName: "waveform")
                .font(.system(size: coverRadius * 0.52, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.94))
        }
        .frame(width: coverRadius * 2, height: coverRadius * 2)
        .overlay(Circle().stroke(Color.white.opacity(0.20), lineWidth: 1))
    }
}
