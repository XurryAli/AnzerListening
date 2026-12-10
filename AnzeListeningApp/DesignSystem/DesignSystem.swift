import SwiftUI
import UIKit

// MARK: - 色板（与 UI 设计方案一一对应 · 浅色/深色双套）
//
// 全部用 `Color(light:dark:)` 生成**系统动态色**：
// 交给 UIKit 的 trait 决定当前用哪一套，SwiftUI 在系统切换深色时自动重绘，
// 不需要在每个页面里读 `colorScheme` 再手动挑颜色 —— 也就不可能漏掉某个角落。
//
// 深色不是"把浅色调暗"：背景走暖调近黑（#14161B），卡片提亮一档（#1F242C）形成层次，
// 强调色整体提亮 8~15% 并降低饱和度，避免在暗背景上刺眼。

enum Palette {
    /// 页面底色：浅色纯白 / 深色纯黑（跟随系统自动切）
    static let appBg        = Color(light: "FFFFFF", dark: "000000")
    static let surface      = Color(light: "FFFFFF", dark: "1F242C")  // 卡片
    /// 卡片内部的凹陷区（输入框、未选中的分段、空状态块）。
    /// 页面是纯白，卡片也是纯白，这种地方必须比卡片略灰一档才有"凹陷"的层次。
    static let field        = Color(light: "F4F5F8", dark: "171A1F")
    static let surfaceSoft  = Color(light: "F7F8FA", dark: "262C35")  // 次级卡片
    static let primary      = Color(light: "FF6B4A", dark: "FF7C5C")  // 珊瑚橙 · 主操作
    static let primaryDark  = Color(light: "DC4A2C", dark: "FFA78F")
    static let primaryLight = Color(light: "FFE8E1", dark: "3A2621")
    static let mint         = Color(light: "3EC9B8", dark: "48D8C5")  // 薄荷绿 · 复习/完成
    static let mintDark     = Color(light: "0B8074", dark: "6FE2D1")
    static let mintLight    = Color(light: "E2F8F4", dark: "16302D")
    static let sky          = Color(light: "5AA9E6", dark: "6FB9F1")  // 天空蓝 · 资源
    static let skyDark      = Color(light: "2A73AD", dark: "A8D4FA")
    static let skyLight     = Color(light: "E5F2FD", dark: "182838")
    static let sun          = Color(light: "FFC93C", dark: "FFD35E")  // 阳光黄 · 进度
    static let sunLight     = Color(light: "FFF4D6", dark: "352C15")
    static let purple       = Color(light: "A78BFA", dark: "B49BFF")  // 薰衣草紫 · 统计/家长
    static let purpleLight  = Color(light: "F0EBFF", dark: "26203D")
    static let text         = Color(light: "1B1D21", dark: "F1F4F8")
    static let textSub      = Color(light: "737B87", dark: "9AA7B6")
    static let line         = Color(light: "E9EBEF", dark: "2E3541")
    /// 图标底板：听单页统一用的浅蓝（#E7F1FB），深色下压成暗蓝，保证图标仍然是亮的
    static let iconTile     = Color(light: "E7F1FB", dark: "1B2A3A")

    /// 阴影：浅色用黑、深色几乎不可见（改用描边提层次）
    static let shadow       = Color(light: "2C3E50", dark: "000000")
    /// 卡片描边：页面与卡片现在都是纯白，靠这道 8% 的黑边勾出轮廓（深色下是 8% 白）
    /// 注意 `Color(hex:)` 对 8 位十六进制按 **AARRGGBB** 解析，所以 8% 黑是 `14000000`
    static let hairline     = Color(light: "14000000", dark: "14FFFFFF")
}

// MARK: - 尺寸常量

enum Metrics {
    static let radiusCard: CGFloat = 20
    static let radiusInner: CGFloat = 14
    static let radiusPill: CGFloat = 999
    static let gap: CGFloat = 12
    static let gapSmall: CGFloat = 8
    static let padCard: CGFloat = 16
    static let minTap: CGFloat = 44          // Apple HIG 最小点击区
    static let heroPlay: CGFloat = 84        // 首页大播放键
    static let playerPlay: CGFloat = 78      // 播放页主播放键
    static let iconSlot: CGFloat = 34        // 图标容器固定尺寸，防挤占

    /// 内容最大宽度：iPhone 全宽；iPad 上限制，避免文字被拉散。
    static func contentWidth(isPad: Bool) -> CGFloat? { isPad ? 720 : nil }
}

// MARK: - Color hex 初始化

extension Color {
    init(hex: String) {
        let raw = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: raw).scanHexInt64(&value)
        let a, r, g, b: UInt64
        switch raw.count {
        case 3:
            a = 255
            r = ((value >> 8) & 0xF) * 17
            g = ((value >> 4) & 0xF) * 17
            b = (value & 0xF) * 17
        case 6:
            a = 255
            r = (value >> 16) & 0xFF
            g = (value >> 8) & 0xFF
            b = value & 0xFF
        case 8:
            a = (value >> 24) & 0xFF
            r = (value >> 16) & 0xFF
            g = (value >> 8) & 0xFF
            b = value & 0xFF
        default:
            a = 255; r = 0; g = 0; b = 0
        }
        self.init(.sRGB,
                  red: Double(r) / 255,
                  green: Double(g) / 255,
                  blue: Double(b) / 255,
                  opacity: Double(a) / 255)
    }

    /// 浅色/深色双套：随系统外观自动切换
    init(light: String, dark: String) {
        self.init(uiColor: UIColor { trait in
            UIColor(hex: trait.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: String) {
        let raw = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: raw).scanHexInt64(&value)
        let a, r, g, b: UInt64
        switch raw.count {
        case 3:
            a = 255
            r = ((value >> 8) & 0xF) * 17
            g = ((value >> 4) & 0xF) * 17
            b = (value & 0xF) * 17
        case 6:
            a = 255
            r = (value >> 16) & 0xFF
            g = (value >> 8) & 0xFF
            b = value & 0xFF
        case 8:
            a = (value >> 24) & 0xFF
            r = (value >> 16) & 0xFF
            g = (value >> 8) & 0xFF
            b = value & 0xFF
        default:
            a = 255; r = 0; g = 0; b = 0
        }
        self.init(red: CGFloat(r) / 255,
                  green: CGFloat(g) / 255,
                  blue: CGFloat(b) / 255,
                  alpha: CGFloat(a) / 255)
    }
}

// MARK: - 防挤占文本
//
// 关键：所有可能过长的文字统一走这里。
// - lineLimit 限制行数
// - minimumScaleFactor 允许字号温和缩小而不是挤压换行
// - truncationMode 保证尾部省略
// - 数字用 monospacedDigit 防止跳动

struct FitText: View {
    let text: String
    var font: Font = .system(size: 14, weight: .regular)
    var color: Color = Palette.text
    var lines: Int = 1
    var minScale: CGFloat = 0.85
    var alignment: TextAlignment = .leading
    var monospaced: Bool = false

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(lines)
            .minimumScaleFactor(minScale)
            .truncationMode(.tail)
            .multilineTextAlignment(alignment)
            .if(monospaced) { $0.monospacedDigit() }
    }
}

// MARK: - 图标容器
//
// 全部使用 SF Symbols：系统内置矢量、天然扁平、无需打包任何图片资源。
// 固定 frame 防止图标被相邻文字挤压变形。

struct IconSlot: View {
    let symbol: String
    var size: CGFloat = 18
    var slot: CGFloat = Metrics.iconSlot
    var foreground: Color = Palette.text
    var background: Color = Palette.skyLight
    var weight: Font.Weight = .medium

    /// 显式 init：参数顺序与调用方一致（symbol → foreground → background → size → slot → weight）
    init(symbol: String,
         foreground: Color = Palette.text,
         background: Color = Palette.skyLight,
         size: CGFloat = 18,
         slot: CGFloat = Metrics.iconSlot,
         weight: Font.Weight = .medium) {
        self.symbol = symbol
        self.size = size
        self.slot = slot
        self.foreground = foreground
        self.background = background
        self.weight = weight
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(background)
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(foreground)
                .imageScale(.medium)
        }
        .frame(width: slot, height: slot)
        .fixedSize()                      // 关键：不允许被压缩
        .accessibilityHidden(true)
    }
}

/// 无底色的纯图标（用于 Tab / 工具条），同样固定尺寸。
struct BareIcon: View {
    let symbol: String
    var size: CGFloat = 22
    var color: Color = Palette.text
    var weight: Font.Weight = .medium

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(color)
            .imageScale(.medium)
            .frame(width: max(size + 6, 28), height: max(size + 6, 28)) // 固定占位，防挤占
            .fixedSize()
            .accessibilityHidden(true)
    }
}

// MARK: - 播放 / 暂停图标（零残影）
//
// 「点了播放/暂停会有一帧残影，很卡」的根因不是性能，是**隐式动画**：
// 旧写法是 `if 正在播 { pause } else { play }`，两个分支会真的插拔视图，
// 而 ButtonStyle 里的 `.animation(_:value: isPressed)` 恰好在同一拍把
// 这个事务标成"要动画" —— 于是旧图标淡出、新图标淡入，中间那一帧就是残影。
//
// 现在：两个字形**始终都在**视图树里，只切 opacity；并用 transaction
// 把这一支的动画彻底关掉。没有插拔、没有淡入淡出，切换就是干净的一帧。

struct PlayPauseGlyph: View {
    var isPlaying: Bool
    var size: CGFloat = 18
    var weight: Font.Weight = .semibold
    var color: Color = Palette.text

    /// 两个字形用**完全相同**的固定画框：切换时 ZStack 的尺寸一点都不变，
    /// 连布局都不需要重算 —— 也就没有任何可以被插值的属性。
    private var box: CGFloat { size * 1.8 }

    var body: some View {
        ZStack {
            glyph("play.fill", visible: !isPlaying)
            glyph("pause.fill", visible: isPlaying)
        }
        // disablesAnimations 会把这一支从任何外层动画里摘出来：
        // 即便外面正好有一个动画事务（按钮按下态、系统附属槽的布局动画），
        // 这里的 opacity 也是瞬时生效，绝不会出现两个字形同帧叠影。
        .transaction { $0.disablesAnimations = true }
        .accessibilityHidden(true)
    }

    private func glyph(_ name: String, visible: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(color)
            .frame(width: box, height: box)
            .opacity(visible ? 1 : 0)
    }
}

// MARK: - 卡片容器

struct Card<Content: View>: View {
    var padding: CGFloat = Metrics.padCard
    var background: Color = Palette.surface
    var radius: CGFloat = Metrics.radiusCard
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Palette.hairline, lineWidth: 1)
            )
            .shadow(color: Palette.shadow.opacity(0.05), radius: 10, x: 0, y: 3)
    }
}

// MARK: - 统一卡片外观
//
// 全 App 的卡片只走这一个修饰器，保证圆角、描边、阴影一致：
// 浅色模式靠极淡阴影浮起，深色模式阴影几乎看不见，改由 1pt 高光描边勾轮廓。

extension View {
    func cardSurface(radius: CGFloat = Metrics.radiusCard,
                     fill: Color = Palette.surface,
                     shadow: Bool = true) -> some View {
        self
            .background(fill)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Palette.hairline, lineWidth: 1)
            )
            .shadow(color: Palette.shadow.opacity(shadow ? 0.05 : 0), radius: 10, x: 0, y: 4)
    }
}

// MARK: - 状态标签胶囊（新听 / 复习 / 已下载）

enum TagKind {
    case new, review, done, download

    var text: String {
        switch self {
        case .new: return "新听"
        case .review: return "复习"
        case .done: return "已听完"
        case .download: return "已下载"
        }
    }
    var symbol: String {
        switch self {
        case .new: return "sparkles"
        case .review: return "arrow.triangle.2.circlepath"
        case .done: return "checkmark"
        case .download: return "arrow.down.circle.fill"
        }
    }
    var fg: Color {
        switch self {
        case .new: return Palette.primaryDark
        case .review: return Palette.mintDark
        case .done: return Palette.mintDark
        case .download: return Palette.mintDark
        }
    }
    var bg: Color {
        switch self {
        case .new: return Palette.primaryLight
        case .review, .done, .download: return Palette.mintLight
        }
    }
}

struct StateTag: View {
    let kind: TagKind
    var suffix: String = ""

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: kind.symbol)
                .font(.system(size: 9, weight: .bold))
            FitText(text: kind.text + suffix, font: .system(size: 10, weight: .bold),
                    color: kind.fg, lines: 1, minScale: 0.9)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(kind.bg)
        .clipShape(Capsule())
        .fixedSize(horizontal: true, vertical: false) // 标签不被压缩
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 主操作按钮

struct PrimaryButton: View {
    let title: String
    var symbol: String? = nil
    var color: Color = Palette.primary
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .semibold))
                }
                FitText(text: title, font: .system(size: 15, weight: .bold),
                        color: .white, lines: 1, minScale: 0.9)
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.minTap)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusInner, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 行内操作按钮（统一尺寸）
//
// 首页「开始听 / 播放」、听单页「播放全部 / 添加音频 / 排序」全部走这一个组件：
// 固定 30pt 高、11.5pt 字、10.5pt 图标，视觉重量一致 —— 家长反馈过
// “按钮大小不一、看着乱”，所以尺寸不交给调用方各自决定。

struct ActionPill: View {
    enum Style {
        case filled   // 实心主色 + 白字（列表里的主操作：「播放」「开始听」）
        case tinted   // 浅底 + 主色字（次要操作）
        case plain    // 无底 + 主色字（听单卡片里那一排，不再压色块）
    }

    let title: String
    var symbol: String? = nil
    var style: Style = .filled
    var enabled: Bool = true
    var action: () -> Void

    private var foreground: Color {
        switch style {
        case .filled: return .white
        case .tinted, .plain: return Palette.primary
        }
    }

    private var background: Color {
        switch style {
        case .filled: return Palette.primary
        case .tinted: return Palette.primaryLight
        case .plain:  return .clear
        }
    }

    private var minWidth: CGFloat? {
        style == .plain ? nil : 76
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(foreground)
                }
                FitText(text: title, font: .system(size: 11.5, weight: .bold),
                        color: foreground, lines: 1, minScale: 0.88, alignment: .center)
            }
            .padding(.horizontal, style == .plain ? 0 : 13)
            .frame(minWidth: minWidth, minHeight: 30)
            .background(background)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(style == .tinted ? Palette.primary.opacity(0.35) : .clear,
                                      lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
    }
}

// MARK: - View 条件修饰辅助

extension View {
    @ViewBuilder
    func `if`<Transform: View>(_ condition: Bool, transform: (Self) -> Transform) -> some View {
        if condition { transform(self) } else { self }
    }

    /// 长内容统一加 ScrollView，避免文字被强行压缩到一屏。
    func scrollable() -> some View {
        ScrollView(.vertical, showsIndicators: false) { self }
    }

    /// 恢复系统「左滑返回」手势。
    /// 自定义导航按钮 / 隐藏返回键时，系统会顺手把 interactivePopGestureRecognizer 关掉，
    /// 这里把它重新打开，并清掉 delegate（否则手势在根视图也会误触发）。
    func enableSwipeBack() -> some View {
        background(SwipeBackEnabler())
    }
}

struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        DispatchQueue.main.async {
            guard let nav = uiViewController.navigationController else { return }
            nav.interactivePopGestureRecognizer?.isEnabled = true
            nav.interactivePopGestureRecognizer?.delegate = nil
        }
    }
}

// MARK: - 扁平化「成就」图标
//
// 不用 SF Symbol（"trophy.fill" 在 20pt 下细节糊，"chart.bar" 语义又不对），
// 也不打包图片：用 24×24 设计网格直接画一块扁平奖牌 ——
// 纯色实心 + 白色五角星 + 两条绶带，零渐变零阴影，任何尺寸都锐利。

struct AchievementGlyph: View {
    var size: CGFloat = 20
    var tint: Color = Palette.primary

    var body: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height) / 24
            let t = CGAffineTransform(a: s, b: 0, c: 0, d: s,
                                      tx: (sz.width - 24 * s) / 2,
                                      ty: (sz.height - 24 * s) / 2)

            // 绶带：两条向右下 / 左下微倾的圆角小条，压在奖牌后面
            let left = CGAffineTransform(translationX: 9.6, y: 15)
                .rotated(by: -0.32)
                .translatedBy(x: -9.6, y: -15)
            let right = CGAffineTransform(translationX: 14.4, y: 15)
                .rotated(by: 0.32)
                .translatedBy(x: -14.4, y: -15)

            let ribbonL = Path(roundedRect: CGRect(x: 7.6, y: 12.4, width: 3.8, height: 9.4),
                               cornerRadius: 1.9).applying(left)
            let ribbonR = Path(roundedRect: CGRect(x: 12.6, y: 12.4, width: 3.8, height: 9.4),
                               cornerRadius: 1.9).applying(right)
            let ribbonShade = GraphicsContext.Shading.color(tint.opacity(0.42))
            ctx.fill(ribbonL.applying(t), with: ribbonShade)
            ctx.fill(ribbonR.applying(t), with: ribbonShade)

            // 奖牌圆盘
            let disc = Path(ellipseIn: CGRect(x: 4.8, y: 2.4, width: 14.4, height: 14.4))
            ctx.fill(disc.applying(t), with: .color(tint))

            // 白色五角星
            var star = Path()
            for i in 0..<10 {
                let r: CGFloat = i % 2 == 0 ? 4.2 : 1.9
                let a = -Double.pi / 2 + Double(i) * Double.pi / 5
                let p = CGPoint(x: 12 + CGFloat(cos(a)) * r, y: 9.6 + CGFloat(sin(a)) * r)
                if i == 0 { star.move(to: p) } else { star.addLine(to: p) }
            }
            star.closeSubpath()
            ctx.fill(star.applying(t), with: .color(.white))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 高对比度分段选择器
//
// 不用系统 `Picker(.segmented)`：本 App 的配色下它选中态文字会跟底色糊成一片，
// 家长反馈"看不清"。这里自己画，保证选中=白字珊瑚底、未选中=深字浅底。

struct SegmentedChips<T: Hashable & Identifiable>: View {
    let items: [T]
    let title: (T) -> String
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                let on = (item == selection)
                Button { selection = item } label: {
                    FitText(text: title(item),
                            font: .system(size: 13, weight: on ? .bold : .medium),
                            color: on ? .white : Palette.text,
                            lines: 1, alignment: .center)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(on ? Palette.primary : Palette.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(on ? Color.clear : Palette.line, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Palette.field)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
