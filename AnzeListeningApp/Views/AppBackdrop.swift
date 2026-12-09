import SwiftUI

// MARK: - 全 App 共用背景
//
// 一张「绘本插画感」的风景背景：天空渐变 + 太阳（夜里是月亮）+ 云 + 三层圆头山丘 + 星点。
// 全部用矢量形状叠出来，而不是位图，原因有三个：
//   1. 位图要分 @2x/@3x、还要准备深色版，四套图很容易忘；
//   2. 矢量在 iPhone / iPad 任何尺寸都不糊，也不会被拉伸变形；
//   3. 深色模式只需换一套颜色，跟着系统 trait 自动切换。
// 所有页面（首页 / 听单 / 计划 / 播放 / 资源 / 我的 / 统计 / 设置）统一用
// `.appBackdrop()` 挂同一份背景，视觉上完全连续。
//
// 透明度整体压得很低：背景是「氛围」，不能让正文读起来费劲。

struct AppBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    private var isDark: Bool { scheme == .dark }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack(alignment: .top) {
                // ① 天空底色：浅色是暖奶油，深色是夜蓝近黑
                LinearGradient(
                    colors: isDark
                        ? [Color(hex: "14161B"), Color(hex: "161B23"), Color(hex: "101820")]
                        : [Color(hex: "FFFBF5"), Color(hex: "FFF7EA"), Color(hex: "FFF1DF")],
                    startPoint: .top, endPoint: .bottom
                )

                // ② 顶部两团柔光（浅色=阳光，深色=月光）
                RadialGradient(
                    colors: [isDark ? Color(hex: "2A3A52").opacity(0.55) : Palette.sunLight.opacity(0.95),
                             Color.clear],
                    center: .topLeading, startRadius: 8, endRadius: max(w * 0.95, 320)
                )
                .frame(height: h * 0.55)
                .offset(y: -h * 0.10)

                RadialGradient(
                    colors: [isDark ? Color(hex: "1E3230").opacity(0.60) : Palette.mintLight.opacity(0.90),
                             Color.clear],
                    center: .topTrailing, startRadius: 8, endRadius: max(w * 0.85, 300)
                )
                .frame(height: h * 0.52)
                .offset(y: -h * 0.08)

                // ③ 太阳 / 月亮
                sunOrMoon(width: w, height: h)

                // ④ 星星（只在深色出现）
                if isDark { stars(width: w, height: h) }

                // ⑤ 云朵
                cloudLayer(width: w, height: h)

                // ⑥ 底部三层圆头山丘
                hills(width: w, height: h)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: 太阳 / 月亮

    private func sunOrMoon(width w: CGFloat, height h: CGFloat) -> some View {
        let size = min(max(w * 0.20, 62), 108)
        return ZStack {
            Circle()
                .fill(RadialGradient(
                    colors: [isDark ? Color(hex: "FFF6D6").opacity(0.22) : Palette.sun.opacity(0.30),
                             Color.clear],
                    center: .center, startRadius: size * 0.30, endRadius: size * 1.35))
                .frame(width: size * 2.1, height: size * 2.1)

            if isDark {
                // 月亮：圆 + 咬掉一块（不用图片）
                Circle()
                    .fill(Color(hex: "FFF3D0").opacity(0.90))
                    .frame(width: size * 0.62, height: size * 0.62)
                    .overlay {
                        Circle()
                            .fill(Color(hex: "14161B"))
                            .frame(width: size * 0.58, height: size * 0.58)
                            .offset(x: -size * 0.20, y: -size * 0.05)
                    }
            } else {
                Circle()
                    .fill(Palette.sun.opacity(0.75))
                    .frame(width: size * 0.60, height: size * 0.60)
            }
        }
        // 光晕的中心放在顶部之外，太阳本体刚好落在标题栏右侧偏下一点
        .offset(x: w * 0.35, y: -size * 0.18)
    }

    // MARK: 星点

    private func stars(width w: CGFloat, height h: CGFloat) -> some View {
        // 固定分布，不用随机数 —— 每次重绘位置都一样，不会「一闪一闪」
        let seeds: [(CGFloat, CGFloat, CGFloat)] = [
            (0.10, 0.08, 2.0), (0.22, 0.15, 1.5), (0.34, 0.05, 1.0),
            (0.46, 0.12, 1.8), (0.58, 0.07, 1.2), (0.70, 0.16, 1.6),
            (0.82, 0.06, 1.0), (0.90, 0.13, 1.9), (0.16, 0.21, 1.0),
            (0.64, 0.22, 1.2), (0.28, 0.26, 1.1), (0.76, 0.27, 0.9)
        ]
        return ZStack {
            ForEach(Array(seeds.enumerated()), id: \.offset) { _, seed in
                Circle()
                    .fill(Color(hex: "E8F2FF").opacity(0.55))
                    .frame(width: seed.2 * 2, height: seed.2 * 2)
                    .position(x: w * seed.0, y: h * seed.1)
            }
        }
    }

    // MARK: 云

    private func cloudLayer(width w: CGFloat, height h: CGFloat) -> some View {
        ZStack {
            cloud(size: 58).position(x: w * 0.14, y: h * 0.115)
            cloud(size: 40).position(x: w * 0.86, y: h * 0.075)
            cloud(size: 30).position(x: w * 0.62, y: h * 0.165)
        }
        .opacity(isDark ? 0.35 : 1)
    }

    private func cloud(size s: CGFloat) -> some View {
        // 三个圆 + 一个胶囊拼出来的「一团云」，比单个胶囊更像云
        ZStack(alignment: .bottom) {
            Capsule()
                .fill(cloudColor)
                .frame(width: s * 1.9, height: s * 0.52)
            Circle()
                .fill(cloudColor)
                .frame(width: s * 0.68, height: s * 0.68)
                .offset(x: -s * 0.34, y: -s * 0.06)
            Circle()
                .fill(cloudColor)
                .frame(width: s * 0.86, height: s * 0.86)
                .offset(x: s * 0.12, y: -s * 0.18)
        }
        .blur(radius: 0.6)
    }

    private var cloudColor: Color {
        isDark ? Color(hex: "5C6B80").opacity(0.35) : Color.white.opacity(0.92)
    }

    // MARK: 山丘

    private func hills(width w: CGFloat, height h: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            // 远山：偏蓝，最淡
            Ellipse()
                .fill(isDark ? Color(hex: "22303F").opacity(0.85) : Palette.sky.opacity(0.10))
                .frame(width: w * 1.9, height: h * 0.34)
                .offset(y: h * 0.10)

            // 中山：薄荷绿
            Ellipse()
                .fill(isDark ? Color(hex: "1B2C2A").opacity(0.85) : Palette.mint.opacity(0.13))
                .frame(width: w * 1.7, height: h * 0.30)
                .offset(y: h * 0.055)

            // 近山：暖黄，压在最下面
            Ellipse()
                .fill(isDark ? Color(hex: "181C24") : Palette.sun.opacity(0.09))
                .frame(width: w * 2.1, height: h * 0.26)
                .offset(y: h * 0.045)
        }
        .frame(width: w, height: h, alignment: .bottom)
        .offset(y: h * 0.16)
        .blur(radius: 0.4)
    }
}

// MARK: - 统一入口

extension View {
    /// 全 App 共用背景。所有页面根视图都调用它，保证换页时背景不跳变。
    func appBackdrop() -> some View {
        background { AppBackdrop() }
    }
}
