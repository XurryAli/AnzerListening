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
// 不是正弦假波：低频在左侧冲起来、高频细碎地抖，跟着音乐走。
//
// 时间推进：`currentTime` 每 0.25 秒才更新一次，直接用它会让动效变成 4fps。
// 所以这里记一个锚点（锚点时间 + 锚点时刻），用 TimelineView 的当前时刻
// 外推出连续的播放位置，每 0.25 秒被真实进度校准一次。视觉上是 30fps。

struct SpectrumDialView: View {
    @ObservedObject var spectrum: SpectrumAnalyzer
    @ObservedObject var audio: AudioEngine
    var diameter: CGFloat
    var isPlaying: Bool

    @State private var anchorDate = Date()
    @State private var anchorTime: TimeInterval = 0

    private let barCount = 72

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
            let drift = min(max(context.date.timeIntervalSince(anchorDate), 0), 0.6)
            let estimated = anchorTime + drift * Double(audio.rate)
            let levels = spectrum.levels(at: estimated)

            ZStack {
                barsLayer(levels: levels, spin: drift)
                diskLayer
            }
            .frame(width: diameter, height: diameter)
        }
        .frame(width: diameter, height: diameter)
        .onChange(of: audio.currentTime) { _, value in
            anchorDate = Date()
            anchorTime = value
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isPlaying ? "正在播放，频波动效" : "已暂停")
    }

    // MARK: 外圈竖条

    private func barsLayer(levels: [Float], spin: Double) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = min(size.width, size.height) / 2
            let base = outer * 0.655

            for index in 0..<barCount {
                let angle = (Double(index) / Double(barCount)) * 2 * .pi - .pi / 2
                // 频谱还没算完（开头一两秒）时给一圈轻微起伏的短条，
                // 否则整圈只剩 0.042 的极短刺，看上去像"动效坏了"。
                let level: Float
                if levels.isEmpty {
                    level = Float(0.13 + 0.09 * sin(spin * 2.2 + Double(index) * 0.26))
                } else {
                    level = self.level(at: index, levels: levels)
                }
                let length = outer * (0.042 + 0.295 * CGFloat(level))
                var path = Path()
                path.move(to: point(center, radius: base, angle: angle))
                path.addLine(to: point(center, radius: base + length, angle: angle))
                context.stroke(
                    path,
                    with: .color(.white.opacity(0.26 + 0.62 * Double(level))),
                    style: StrokeStyle(lineWidth: max(1.6, outer * 0.013), lineCap: .round)
                )
            }
        }
        // 缓慢自转：让静止的长条也有"活着"的感觉（网易云那圈光芒也在转）
        .rotationEffect(.degrees(spin * 4))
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

    private var diskLayer: some View {
        let radius = diameter / 2
        let coverRadius = radius * 0.64
        return ZStack {
            Circle()
                .fill(LinearGradient(colors: [Palette.primary, Palette.purple],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))

            // 左上角高光，让圆盘有实体感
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
        .shadow(color: Color.black.opacity(0.35), radius: 24, y: 12)
    }
}
