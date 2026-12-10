import SwiftUI
import UIKit

// MARK: - 底部悬浮层尺寸
//
// 两个形态共用同一套尺寸，动画才不会在切换时"跳一下"：
// · 展开态：播放条一行 60 + 间距 10 + Tab 栏一行 60
// · 收起态：播放条与 Tab 栏并到同一行（各 60 高）
enum DockMetrics {
    static let barHeight: CGFloat = 60
    static let gap: CGFloat = 10
    /// 悬浮层离屏幕底部（安全区）的留白
    static let bottomInset: CGFloat = 8
    /// 左右留白，和系统 Tab 栏对齐
    static let sideInset: CGFloat = 16
    /// iPad 上不铺满整屏
    static let maxWidth: CGFloat = 640

    /// 页面需要为悬浮层预留的底部高度。
    /// 必须和悬浮层的实际高度一致：否则页面最后一行要么被压住，要么留一条空白。
    static func reserve(compact: Bool, showMini: Bool) -> CGFloat {
        let bars: CGFloat = showMini ? (compact ? 1 : 2) : 1
        return barHeight * bars + gap * (bars - 1) + bottomInset
    }
}

// MARK: - Tab 的文案与图标
//
// 图标沿用原来 tabItem 里的那几个，换页面时不会有视觉断层。

extension AppState.Tab {
    var dockTitle: String {
        switch self {
        case .home: return "首页"
        case .resource: return "资源"
        case .settings: return "我的"
        }
    }

    var dockSymbol: String {
        switch self {
        case .home: return "house.fill"
        case .resource: return "folder.fill"
        case .settings: return "person.crop.circle.fill"
        }
    }

    /// 未选中时的线性图标：和系统 Tab 栏一致（未选中描边、选中实心），
    /// 这样即使去掉选中底色，也能一眼看出当前在哪一页。
    var dockSymbolIdle: String {
        switch self {
        case .home: return "house"
        case .resource: return "folder"
        case .settings: return "person.crop.circle"
        }
    }
}

// MARK: - 毛玻璃底
//
// 要的是「iOS 原生的毛玻璃」，所以不再自己用 SwiftUI Material 叠颜色：
// 直接铺一层 UIKit 的 `UIVisualEffectView` + `systemChromeMaterial` ——
// 这正是系统 Tab 栏 / 导航栏本身那一档材质，取样半径、透明度、
// 浅色深色全都由系统决定，和原生 Tab 栏视觉同源，也自动跟随后台内容变化。
// 上面只留一圈极细的高光边勾出胶囊轮廓（原生 Tab 栏也有这道边）。

struct ChromeBlur: UIViewRepresentable {
    var style: UIBlurEffect.Style = .systemChromeMaterial
    /// 圆角直接切在 UIView 的 layer 上：模糊层自己带着圆角裁切，
    /// 比在 SwiftUI 外面套 clipShape 更干净（不会出现切边处的取样毛刺）。
    var cornerRadius: CGFloat = DockMetrics.barHeight / 2

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        view.effect = UIBlurEffect(style: style)
    }
}

struct DockGlass: View {
    var body: some View {
        ChromeBlur()
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.7))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.05), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.07), radius: 10, x: 0, y: 3)
    }
}

// MARK: - 按下即时反馈
//
// 原来播放条上的按钮全是 `.plain`，按下去**没有任何视觉反馈**，
// 状态又要等音频引擎回传才变，所以手感像"点了没反应/卡一下"。
// 这个样式在手指按下的一瞬间就给出缩放 + 变淡，完全不依赖任何状态。

struct InstantPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.65 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - 自定义 Tab 栏
//
// 收起态只剩当前 Tab 那一个圆钮：点它展开。这样"图标收集到一起"不是把三个图标挤小，
// 而是直接收成当前页面的代表图标 —— 一眼就知道自己在哪一页。

struct DockTabBar: View {
    @EnvironmentObject var app: AppState
    var compact: Bool

    private var tabs: [AppState.Tab] { [.home, .resource, .settings] }

    var body: some View {
        ZStack {
            DockGlass()

            if compact {
                Button { app.expandDock() } label: { collapsedBadge }
                    .buttonStyle(InstantPressStyle())
                    .accessibilityLabel("展开 Tab 栏，当前 \(app.selectedTab.dockTitle)")
            } else {
                HStack(spacing: 4) {
                    ForEach(tabs, id: \.rawValue) { tab in
                        item(tab)
                            .transition(.opacity.combined(with: .scale(scale: 0.7)))
                    }
                }
                .padding(.horizontal, 8)
                .transition(.opacity)
            }
        }
        .frame(height: DockMetrics.barHeight)
        .accessibilityElement(children: .contain)
    }

    // MARK: 收起态：一个圆
    //
    // 不再用浅橙底色：收起后就是一枚干净的系统玻璃圆钮，
    // 只有当前页面的图标（主题橙）浮在毛玻璃上。

    private var collapsedBadge: some View {
        Image(systemName: app.selectedTab.dockSymbol)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(Palette.primary)
            .frame(width: DockMetrics.barHeight, height: DockMetrics.barHeight)
            .contentShape(Circle())
    }

    // MARK: 展开态：三个带文字的项
    //
    // 参考 Apple「播客」的原生 Tab 栏：
    // · 没有选中色块（原生 Tab 栏从不给选中项铺底）；
    // · 未选中 = 线性图标 + 近黑文字，选中 = 实心图标 + 主题橙；
    // · 图标位置固定（两套符号同宽），切换时只有形状变化，不会左右抖。

    private func item(_ tab: AppState.Tab) -> some View {
        let selected = app.selectedTab == tab
        return Button {
            app.selectedTab = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: selected ? tab.dockSymbol : tab.dockSymbolIdle)
                    .font(.system(size: 19, weight: selected ? .semibold : .regular))
                    .frame(height: 22)
                FitText(text: tab.dockTitle,
                        font: .system(size: 10, weight: selected ? .semibold : .medium),
                        color: selected ? Palette.primary : Palette.text,
                        lines: 1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: DockMetrics.barHeight - 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(InstantPressStyle())
        .animation(.easeOut(duration: 0.16), value: selected)
    }
}

// MARK: - 迷你播放条
//
// 相比上一版：
// · 最左侧封面由圆角方改成**圆形**，直径 = 条高 − 上下各 9pt，正好贴住毛玻璃内壁；
// · 去掉底部那条进度线（进度看时间就够了），也去掉右侧的 × 关闭键；
// · 播放键给足 44pt 点击区 + 按下即时反馈 + 乐观状态，不再等引擎回传才变图标。

struct MiniPlayerBar: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine
    var compact: Bool

    /// 圆形封面直径：条高减去上下留白，圆正好落在胶囊里
    private var coverSide: CGFloat { DockMetrics.barHeight - 18 }

    /// 乐观状态：手指抬起就把图标换成目标态，不等音频引擎回传。
    /// 引擎状态一到就清掉，万一失败也不会一直显示错的。
    @State private var optimistic: Bool?

    private var isPlaying: Bool { optimistic ?? (audio.status == .playing) }
    private var busy: Bool { app.preparing || audio.isLoading }

    private var title: String {
        let value = audio.currentTrackTitle
        return value.isEmpty ? "正在播放" : value
    }

    var body: some View {
        HStack(spacing: 10) {
            openButton
            playButton
        }
        .padding(.leading, 9)
        .padding(.trailing, 8)
        .frame(height: DockMetrics.barHeight)
        .background(DockGlass())
        .contentShape(Capsule())
        .onChange(of: audio.status) { _, new in
            if let target = optimistic, (new == .playing) == target {
                optimistic = nil
            }
        }
        .onChange(of: audio.currentTrackTitle) { _, _ in
            optimistic = nil
        }
    }

    // MARK: 左侧：封面 + 文字，整块点开播放页

    private var openButton: some View {
        Button { app.showingPlayer = true } label: {
            HStack(spacing: 11) {
                cover
                VStack(alignment: .leading, spacing: 1) {
                    FitText(text: title,
                            font: .system(size: 15, weight: .semibold),
                            lines: 1)
                    subtitle
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开播放页，当前 \(title)")
    }

    // MARK: 圆形封面

    private var cover: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [Palette.primary, Palette.primaryDark],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if busy {
                Circle()
                    .stroke(Color.white.opacity(0.28), lineWidth: 2.5)
                    .frame(width: coverSide - 14, height: coverSide - 14)
                Circle()
                    .trim(from: 0, to: max(0.05, app.preparing ? app.downloadProgress : 0.05))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: coverSide - 14, height: coverSide - 14)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: coverSide, height: coverSide)
        .clipShape(Circle())
        // 浅色毛玻璃上纯色圆会"糊"进去，加一圈极淡白边勾出轮廓
        .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
    }

    // MARK: 副标题（时间保留）

    @ViewBuilder
    private var subtitle: some View {
        if app.preparing {
            FitText(text: "下载音频 \(Int(app.downloadProgress * 100))%",
                    font: .system(size: 11, weight: .medium),
                    color: Palette.primary, lines: 1)
        } else if audio.isLoading || audio.duration <= 0 {
            FitText(text: app.playQueueName.isEmpty ? "正在加载" : app.playQueueName,
                    font: .system(size: 11), color: Palette.textSub, lines: 1)
        } else {
            FitText(text: "\(timeText(audio.currentTime)) / \(timeText(audio.duration))",
                    font: .system(size: 11), color: Palette.textSub,
                    lines: 1, monospaced: true)
        }
    }

    private func timeText(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: 播放 / 暂停

    private var playButton: some View {
        Button { toggle() } label: {
            ZStack {
                if busy {
                    ProgressView()
                        .tint(Palette.text)
                        .scaleEffect(0.62)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Palette.text)
                        // 关掉符号替换动画：要的是"按下就看到最终状态"，不是过渡
                        .contentTransition(.identity)
                }
            }
            .frame(width: 44, height: 44)
            // 用矩形而不是圆形做点击区：圆形四角是死区，点偏一点就没反应
            .contentShape(Rectangle())
        }
        .buttonStyle(InstantPressStyle())
        .accessibilityLabel(isPlaying ? "暂停" : "播放")
    }

    private func toggle() {
        guard !busy else { return }
        optimistic = !isPlaying
        audio.toggle()
    }
}

// MARK: - 底部悬浮层容器
//
// 用 `AnyLayout` 在「竖排两行」和「并排一行」之间切换。
// 之所以不用两套视图 + 透明度切换：那样是淡入淡出，元素会"跳"；
// AnyLayout 是同一个容器换布局，SwiftUI 会把每个子视图从原位**插值**到新位置，
// 这才是参考视频里那种"长条缩到旁边、Tab 栏收成圆"的连续动效。

struct BottomDock: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine
    /// 悬浮层可用总宽度（已扣掉左右留白、并做过 iPad 上限）
    let width: CGFloat

    private var showMini: Bool { app.currentTrackID != nil }
    private var compact: Bool { showMini && app.dockCompact }

    /// 收起态：播放条让出 Tab 圆钮的位置
    private var miniWidth: CGFloat {
        guard compact else { return width }
        return max(width - DockMetrics.barHeight - DockMetrics.gap, 160)
    }

    var body: some View {
        let layout: AnyLayout = compact
            ? AnyLayout(HStackLayout(alignment: .center, spacing: DockMetrics.gap))
            : AnyLayout(VStackLayout(alignment: .center, spacing: DockMetrics.gap))

        layout {
            if showMini {
                MiniPlayerBar(audio: audio, compact: compact)
                    .frame(width: miniWidth)
            }
            DockTabBar(compact: compact)
                .frame(width: compact ? DockMetrics.barHeight : width)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: compact)
    }
}

// MARK: - 滚动位置上报
//
// 每个 Tab 的滚动内容用 `.background(ScrollOffsetProbe(tab:))` 挂一个探针：
// 放在 background 里，既不占布局（不会多出间距），又能随内容一起移动。
//
// 注意这里是**直接回调** AppState，而不是走 PreferenceKey：
// `NavigationStack` 是不透明的容器，部分 iOS 版本不会把子树里的 preference 透传出来，
// 那样会出现"滚动完全没反应"。直接调用的路径不依赖这条链路。

struct ScrollOffsetProbe: View {
    /// 需要在 ScrollView 上用 `.coordinateSpace(.named(space))` 登记同名空间
    static let space = "dockScrollSpace"
    let tab: AppState.Tab

    @EnvironmentObject private var app: AppState

    var body: some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .named(Self.space)).minY
            Color.clear
                .onAppear { app.reportScroll(tab: tab, minY: minY) }
                .onChange(of: minY) { _, value in
                    app.reportScroll(tab: tab, minY: value)
                }
        }
    }
}
