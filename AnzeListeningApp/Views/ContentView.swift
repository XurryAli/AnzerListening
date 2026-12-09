import SwiftUI
import SwiftData
import UIKit

struct ContentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase
    /// 浮窗是否展开成小卡片
    @State private var miniExpanded = false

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
        .animation(.easeInOut(duration: 0.22), value: showMiniPlayer)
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
    /// 收起时只是一个 52pt 的圆钮，落在右下角，页面按钮基本不受影响；
    /// 需要控制时点一下展开成小卡片，用完再点收起。
    @ViewBuilder
    private func tabRoot<V: View>(_ content: V) -> some View {
        content
            .overlay(alignment: .bottomTrailing) {
                if showMiniPlayer {
                    FloatingPlayer(audio: app.audio, expanded: $miniExpanded)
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
// 1. 收起 —— 右下角一个 52pt 圆钮，显示播放/暂停，下载中显示进度环。
// 2. 展开 —— 点圆钮后弹出的小卡片：歌名、进度、上一首/播放/下一首、收起。
// 点卡片标题区进全屏播放页。两种形态都不横向占满，不遮挡页面按钮。

struct FloatingPlayer: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine
    @Binding var expanded: Bool

    /// 停稳后的位置（相对右下角锚点的偏移，往左上是负值）
    @State private var settled: CGSize = .zero
    /// 手指拖动过程中的临时偏移
    @State private var dragging: CGSize = .zero
    /// 这一次触摸到底算"拖"还是算"点"
    @State private var isDragging = false
    @GestureState private var pressed = false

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

    var body: some View {
        Group {
            if expanded { card } else { knob }
        }
        .offset(x: settled.width + dragging.width, y: settled.height + dragging.height)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: expanded)
        .animation(.interactiveSpring(response: 0.32, dampingFraction: 0.78), value: settled)
    }

    // MARK: 手势
    //
    // 旧版把拖动挂在整组视图上（`simultaneousGesture`），圆钮本身又是 Button：
    // 两者**同时**识别，手一拖，Button 的点击也照常触发 → 一拖就"展开"。
    // 现在圆钮不再是 Button，只有一根 `minimumDistance: 0` 的拖动手势，
    // 松手时按位移量分流：≤6pt 当点击（展开/收起），>6pt 只移动，绝不展开。

    private var knobGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($pressed) { _, state, _ in state = true }
            .onChanged { value in
                let moved = hypot(value.translation.width, value.translation.height)
                if moved > 6 { isDragging = true }
                if isDragging { dragging = value.translation }
            }
            .onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height)
                if !isDragging || moved <= 6 {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        expanded = true
                    }
                    dragging = .zero
                } else {
                    settle(to: value.translation)
                }
                isDragging = false
            }
    }

    /// 展开态只有"进度条 + 标题区"能拖，避免拖到按钮上误触
    private var cardDragGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in dragging = value.translation }
            .onEnded { value in settle(to: value.translation) }
    }

    private func settle(to translation: CGSize) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            settled = clamped(CGSize(width: settled.width + translation.width,
                                     height: settled.height + translation.height))
            dragging = .zero
        }
    }

    /// 限制在屏幕内，不会被拖出可视区域
    private func clamped(_ raw: CGSize) -> CGSize {
        let screen = UIScreen.main.bounds
        // 锚点在右下角：向左、向上都是负值
        let minX = -(screen.width - 92)
        let minY = -(screen.height * 0.62)
        return CGSize(width: min(max(raw.width, minX), 0),
                      height: min(max(raw.height, minY), 0))
    }

    // MARK: 收起：圆形毛玻璃按钮 + 声波图标

    private var knob: some View {
        ZStack {
            // 系统毛玻璃底（深浅色自动适配）
            Circle().fill(.ultraThinMaterial)
            Circle().fill(Palette.primary.opacity(0.16))
            Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1)

            if busy {
                // 下载/加载中：环形进度
                Circle()
                    .stroke(Palette.primary.opacity(0.22), lineWidth: 3)
                    .frame(width: 40, height: 40)
                Circle()
                    .trim(from: 0, to: max(0.04, app.preparing ? app.downloadProgress : 0.04))
                    .stroke(Palette.primary, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 40, height: 40)
                Image(systemName: "arrow.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.primary)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Palette.primary)
                    .symbolEffect(.variableColor.iterative.nonReversing, isActive: isPlaying)
            }
        }
        .frame(width: 56, height: 56)
        .scaleEffect(pressed && !isDragging ? 0.94 : 1)
        .shadow(color: Palette.shadow.opacity(0.18), radius: 12, x: 0, y: 5)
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
        .frame(width: 248)
        .cardSurface(radius: 20)
    }
}
