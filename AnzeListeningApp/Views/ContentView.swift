import SwiftUI
import SwiftData
import UIKit

struct ContentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase
    /// 浮窗是否展开成小卡片
    @State private var miniExpanded = false
    /// 浮窗停稳后的位置。**由 ContentView 持有**，三个 Tab 共用同一个值 ——
    /// 否则每个 Tab 各存一份，切一次 Tab 浮窗就跳回右下角。
    @State private var floatPosition: CGSize = .zero
    /// 每个 Tab 内容的实际可用区域（用来把浮窗和卡片夹在屏内）
    @State private var contentSize: CGSize = .zero

    /// 迷你播放浮窗：只要选过音频就一直在
    private var showMiniPlayer: Bool { app.currentTrackID != nil }

    var body: some View {
        // 原生系统 TabView（与旧版一致的毛玻璃底栏 + 标准图标文字 + 选中染色）
        TabView(selection: $app.selectedTab) {
            tabRoot(HomeView())
                .tag(AppState.Tab.home)
                .tabItem { Label("首页", systemImage: "house.fill") }

            tabRoot(ResourceView())
                .tag(AppState.Tab.resource)
                .tabItem { Label("资源", systemImage: "folder.fill") }

            tabRoot(ProfileView())
                .tag(AppState.Tab.settings)
                .tabItem { Label("我的", systemImage: "person.crop.circle.fill") }
        }
        .tint(Palette.primary)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                app.refreshTodayTasks()
                app.loadDailySeconds()
            }
        }
        .onChange(of: app.currentTrackID) { _, id in
            if id == nil { miniExpanded = false }
        }
        .fullScreenCover(isPresented: $app.showingPlayer) {
            PlayerView(audio: app.audio).environmentObject(app)
        }
        .overlay(alignment: .bottom) {
            if let message = app.toastMessage {
                Text(message)
                    .font(.system(size: 13, weight: .semibold))
                    // 深色模式下不能再用"深底白字"，否则变成白底白字
                    .foregroundStyle(Color(light: "FFFFFF", dark: "1B1F26"))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(light: "2C3E50", dark: "E8EDF3").opacity(0.94))
                    .clipShape(Capsule())
                    .padding(.horizontal, 32)
                    .padding(.bottom, 64)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.toastMessage)
    }

    /// 每个 Tab 内容底部挂一个**圆形浮窗**（默认收起成右下角小圆钮）。
    ///
    /// 为什么不再用横条：横条会横向占满底部，把页面最下面一排按钮整条盖住
    /// （设置页的「可用倍速」就是这样被挡的）。
    /// 收起时只是一个 56pt 的圆钮，落在右下角，页面按钮基本不受影响；
    /// 需要控制时点一下展开成小卡片，用完再点收起。
    @ViewBuilder
    private func tabRoot<V: View>(_ content: V) -> some View {
        content
            // 先量出这块内容真正能用的宽高，浮窗按它夹边界：
            // 宽度用 UIScreen 是错的（Tab 内容比屏幕窄时会把卡片算到屏幕外）
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { contentSize = proxy.size }
                        .onChange(of: proxy.size) { _, size in contentSize = size }
                }
            )
            .overlay(alignment: .bottomTrailing) {
                if showMiniPlayer {
                    FloatingPlayer(audio: app.audio,
                                   expanded: $miniExpanded,
                                   position: $floatPosition,
                                   container: contentSize)
                        .environmentObject(app)
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                        .transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            // 底部留出浮窗高度，滚动内容不会被圆钮压住最后一行
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: showMiniPlayer ? 68 : 0)
            }
    }
}

// MARK: - 圆形播放浮窗
//
// 两种形态：
// 1. 收起 —— 右下角一个 56pt 圆钮，显示播放/暂停，下载中显示进度环。
// 2. 展开 —— 点圆钮后弹出的小卡片：歌名、进度、上一首/播放/下一首、收起。
// 点卡片标题区进全屏播放页。两种形态都不横向占满，不遮挡页面按钮。
//
// 拖动手感的三条硬规则（上一版仍然卡顿闪烁，就是没守住这三条）：
// ① 移动的视图上**不能有任何高斯模糊**（阴影、毛玻璃、内置光效都算）；
// ② 拖动期间屏上**不能有持续运行的隐式动画**（symbolEffect / TimelineView）；
// ③ 位移只能来自一个变量，抬手时不能"一个归零 + 一个赋值"再交给动画插值。

struct FloatingPlayer: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine
    @Binding var expanded: Bool
    /// 停稳位置（相对右下角锚点，向左上为负）。放在父视图里，三个 Tab 共用。
    @Binding var position: CGSize
    /// 宿主内容区尺寸
    var container: CGSize

    /// 手指拖动过程中的实时偏移
    @State private var dragging: CGSize = .zero
    /// 这一次触摸到底算"拖"还是算"点"
    @State private var isDragging = false
    @GestureState private var pressed = false

    private let knobSide: CGFloat = 56
    private let cardWidth: CGFloat = 248
    /// 卡片实际高度约 142；夹边界时用略大的值，宁可留 8pt 余量
    private let cardHeight: CGFloat = 152
    private let hInset: CGFloat = 16
    private let vInset: CGFloat = 12

    private var title: String {
        let value = audio.currentTrackTitle
        return value.isEmpty ? "正在播放" : value
    }
    private var isPlaying: Bool { audio.status == .playing }
    private var busy: Bool { app.preparing || audio.isLoading }
    private var progress: CGFloat {
        guard audio.duration > 0 else { return 0 }
        return CGFloat(min(max(audio.currentTime / audio.duration, 0), 1))
    }
    /// 当前形态的尺寸 —— 夹边界必须按**当前**尺寸算，否则展开后卡片会溢出屏幕
    private var currentSize: CGSize {
        expanded ? CGSize(width: cardWidth, height: cardHeight)
                 : CGSize(width: knobSide, height: knobSide)
    }

    var body: some View {
        Group {
            if expanded { card } else { knob }
        }
        .offset(x: position.width + dragging.width, y: position.height + dragging.height)
        // ⚠️ 只有"形态切换"走动画。
        // 上一版给 `position` 也挂了 spring，于是抬手时 `position` 从旧值弹簧到新值，
        // 而 `dragging` 同一帧直接清零 —— 位移来源一减一加、又带插值，
        // 画面就"往回弹一下再冲过去"，看起来正是闪烁。
        // 现在拖动全程**不加任何动画**，抬手时把两个值在同一事务里一次写完，
        // 位移量前后完全相等，不会有一帧是错的。
        .animation(.spring(response: 0.30, dampingFraction: 0.88), value: expanded)
        .onChange(of: expanded) { _, _ in
            // 收起态是 56pt 圆钮，展开态是 248pt 卡片：
            // 圆钮贴着左边缘时，卡片会有一大半被切到屏幕外 —— 必须按新尺寸重新夹一次。
            // 容器还没量出来（== .zero）时不夹，否则会把位置错误地推回原点。
            dragging = .zero
            guard container.width > 1 else { return }
            position = clamped(position)
        }
    }

    // MARK: 手势
    //
    // 圆钮不是 Button，只挂一根 `minimumDistance: 0` 的拖动手势：
    // 松手时按位移分流 —— ≤6pt 当点击（展开），>6pt 只移动位置，绝不展开。

    private var knobGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($pressed) { _, state, _ in state = true }
            .onChanged { value in
                let moved = hypot(value.translation.width, value.translation.height)
                if !isDragging && moved > 6 { isDragging = true }
                guard isDragging else { return }
                // 只是赋值，不带动画；SwiftUI 每帧按手指位置重绘，跟手不抖。
                // 但仍然套一个"禁用动画"的事务：外层任何一处 `.animation` 都可能
                // 顺着环境传进来，那种隐式插值正是"拖起来一顿一顿"的来源。
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { dragging = value.translation }
            }
            .onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height)
                if !isDragging || moved <= 6 {
                    dragging = .zero
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                        expanded = true
                    }
                } else {
                    settle(to: value.translation)
                }
                isDragging = false
            }
    }

    /// 展开态只有"进度条"能拖，避免拖到按钮上误触
    private var cardDragGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { dragging = value.translation }
            }
            .onEnded { value in settle(to: value.translation) }
    }

    /// 抬手落位：把 `dragging` 与 `position` 在**同一个无动画事务**里合并，
    /// 这样渲染出来的 offset 在合并前后完全一致，不会闪一帧。
    private func settle(to translation: CGSize) {
        let target = clamped(CGSize(width: position.width + translation.width,
                                    height: position.height + translation.height))
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            dragging = .zero
            position = target
        }
    }

    /// 限制在可用区域内。锚点在右下角：向左、向上都是负值。
    ///
    /// 关键点：**用当前形态的尺寸算下限**。
    /// 旧版固定用 56pt，于是「拖到左边 → 点开」时 248pt 的卡片有一大半在屏幕外。
    private func clamped(_ raw: CGSize) -> CGSize {
        let size = currentSize
        let width = max(container.width, size.width + hInset * 2)
        let height = max(container.height, size.height + vInset * 2)
        let minX = min(-(width - hInset - size.width), 0)
        let minY = min(-(height - vInset - size.height), 0)
        return CGSize(width: min(max(raw.width, minX), 0),
                      height: min(max(raw.height, minY), 0))
    }

    // MARK: 收起：圆形按钮 + 声波图标

    private var knob: some View {
        ZStack {
            // 「阴影」用一张径向渐变代替 `.shadow(radius:)`：
            // SwiftUI 的阴影是每帧重新算的高斯模糊，视图一动就整片重新采样，
            // 这是拖动掉帧最贵的一笔开销。渐变是死图，位移时只是图层平移。
            Circle()
                .fill(RadialGradient(colors: [Palette.shadow.opacity(0.20), Palette.shadow.opacity(0)],
                                     center: .center,
                                     startRadius: knobSide * 0.42,
                                     endRadius: knobSide * 0.80))
                .frame(width: knobSide + 40, height: knobSide + 40)
                .offset(y: 3)
                .allowsHitTesting(false)

            Circle()
                .fill(LinearGradient(colors: [Palette.primary, Palette.primaryDark],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle()
                .strokeBorder(Color.white.opacity(0.30), lineWidth: 1)

            if busy {
                // 下载/加载中：环形进度
                Circle()
                    .stroke(Color.white.opacity(0.30), lineWidth: 3)
                    .frame(width: 40, height: 40)
                Circle()
                    .trim(from: 0, to: max(0.04, app.preparing ? app.downloadProgress : 0.04))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 40, height: 40)
                Image(systemName: "arrow.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                // 不再挂 `symbolEffect(.variableColor)`：那是 Core Animation 持续重绘，
                // 叠上位移就是"一边动一边跳"。静止图标 + 透明度区分播放/暂停，
                // 拖动时几乎零额外开销。
                Image(systemName: "waveform")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white.opacity(isPlaying ? 1 : 0.75))
            }
        }
        .frame(width: knobSide, height: knobSide)
        .scaleEffect(pressed && !isDragging ? 0.95 : 1)
        .contentShape(Circle())
        .gesture(knobGesture)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("展开播放控制")
    }

    // MARK: 展开：小卡片

    private var card: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button { app.showingPlayer = true } label: {
                    HStack(spacing: 9) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Palette.primaryLight)
                            Image(systemName: "waveform")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Palette.primary)
                        }
                        .frame(width: 34, height: 34)

                        VStack(alignment: .leading, spacing: 2) {
                            FitText(text: title, font: .system(size: 13, weight: .semibold), lines: 1)
                            if app.preparing {
                                FitText(text: "下载音频 \(Int(app.downloadProgress * 100))%",
                                        font: .system(size: 10), color: Palette.primary, lines: 1)
                            } else {
                                FitText(text: app.playQueueName.isEmpty ? "安泽听力宝" : app.playQueueName,
                                        font: .system(size: 10), color: Palette.textSub, lines: 1)
                            }
                        }
                        Spacer(minLength: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开播放页")

                Button { expanded = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.textSub)
                        .frame(width: 28, height: 28)
                        .background(Palette.appBg)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起")
            }

            // 进度条（同时是展开态唯一可拖动的抓手，避开按钮）
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.line).frame(height: 4)
                    Capsule().fill(Palette.primary)
                        .frame(width: max(geo.size.width * progress, 0), height: 4)
                }
            }
            .frame(height: 4)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .gesture(cardDragGesture)

            HStack(spacing: 0) {
                Button { app.playPrevious() } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 44, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("上一首")

                Spacer(minLength: 0)

                Button { if !busy { audio.toggle() } } label: {
                    ZStack {
                        Circle().fill(Palette.primary)
                        if busy {
                            ProgressView().tint(.white).scaleEffect(0.7)
                        } else {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "暂停" : "播放")

                Spacer(minLength: 0)

                Button { app.playNext() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 44, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("下一首")
            }
        }
        .padding(12)
        .frame(width: cardWidth)
        .cardSurface(radius: 20)
    }
}
