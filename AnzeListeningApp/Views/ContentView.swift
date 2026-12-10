import SwiftUI
import UIKit

/// 根容器：三个 Tab 页面 + 底部悬浮层（播放条 / Tab 栏）。
///
/// 为什么不用系统 `TabView`：
/// 参考效果要求 Tab 栏在滚动时**收成一个圆钮**，系统 Tab 栏完全不可干预。
/// 所以这里自己搭容器：三个页面同时挂在 ZStack 里（保留各自的滚动位置和导航栈，
/// 和原生 TabView 的行为一致），底部由 `BottomDock` 统一绘制。
struct ContentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase

    /// 用来算悬浮层宽度（iPad 上要限宽），不参与布局决策
    @State private var containerWidth: CGFloat = 390
    /// 已经打开过的 Tab。没点过的页面不创建 —— 启动时不该跑去请求网盘列表
    @State private var visited: Set<Int> = [AppState.Tab.home.rawValue]
    /// 键盘是否弹起
    @State private var keyboardUp = false

    private var showMini: Bool { app.currentTrackID != nil }
    private var compact: Bool { showMini && app.dockCompact }

    private var dockWidth: CGFloat {
        let available = containerWidth - DockMetrics.sideInset * 2
        return min(max(available, 200), DockMetrics.maxWidth)
    }
    /// 内容需要预留的底部高度，必须与悬浮层实际高度一致。
    /// 键盘弹起时键盘本身就挡住了底部，再留这 138pt 只会把内容往上顶 ——
    /// 家长门那道题的「确认」按钮就是这样被挤出可视区的，所以这时按 0 算。
    private var reserve: CGFloat {
        keyboardUp ? 0 : DockMetrics.reserve(compact: compact, showMini: showMini)
    }

    var body: some View {
        ZStack {
            tab(.home) { HomeView() }
            tab(.resource) { ResourceView() }
            tab(.settings) { ProfileView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 底色用 background 而不是 ZStack 的子视图：
        // 子视图 ignoresSafeArea 会把整个 ZStack 撑到全屏，下面那个 overlay
        // 就会贴到屏幕物理底边、压住 Home 指示条。
        .background(Palette.appBg.ignoresSafeArea())
        .background(widthReader)
        // 悬浮层浮在内容之上：位置固定，不参与页面布局，切换 Tab 也不会动
        .overlay(alignment: .bottom) {
            BottomDock(audio: app.audio, width: dockWidth)
                .padding(.bottom, DockMetrics.bottomInset)
                // 键盘弹起时整条悬浮层淡出：
                // 一是别挡输入框和确认按钮，二是和系统 Tab 栏被键盘顶走的观感一致。
                // 用 opacity 而不是 if 移除，是为了键盘收回去时能原样淡回来，
                // 不重建视图（重建会让播放条重新走一遍入场，看着像闪）。
                .opacity(keyboardUp ? 0 : 1)
                .allowsHitTesting(!keyboardUp)
                .animation(.easeOut(duration: 0.18), value: keyboardUp)
        }
        .overlay(alignment: .bottom) { toast }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardUp = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardUp = false
        }
        .onChange(of: app.selectedTab) { _, tab in
            visited.insert(tab.rawValue)
            // 换了页面就回到展开态：新页面可能本来就停在顶部，
            // 不重置会带着上一页的收起状态、又没有滚动事件来纠正它
            app.resetDock()
        }
        .onChange(of: app.currentTrackID) { old, new in
            // 只有"从没有到有"才算新开始播放；自动切下一首不该把收起状态重置
            if old == nil, new != nil { app.resetDock() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                app.refreshTodayTasks()
                app.loadDailySeconds()
            }
        }
        .fullScreenCover(isPresented: $app.showingPlayer) {
            PlayerView(audio: app.audio).environmentObject(app)
        }
    }

    // MARK: - 单个 Tab

    @ViewBuilder
    private func tab<V: View>(_ tab: AppState.Tab, @ViewBuilder content: () -> V) -> some View {
        let active = app.selectedTab == tab
        ZStack {
            if visited.contains(tab.rawValue) {
                content()
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        // 只占位、不画东西：真正可见的悬浮层由上面那个 overlay 统一绘制，
                        // 每个 Tab 各画一份会变成三个实例、动画还会互相打架
                        Color.clear
                            .frame(height: reserve)
                            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: reserve)
                    }
            }
        }
        .opacity(active ? 1 : 0)
        .allowsHitTesting(active)
        .accessibilityHidden(!active)
        .zIndex(active ? 1 : 0)
    }

    // MARK: - 宽度测量

    private var widthReader: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { containerWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, value in containerWidth = value }
        }
    }

    // MARK: - Toast

    @ViewBuilder
    private var toast: some View {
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
                // 抬到悬浮层之上，避免被压住
                .padding(.bottom, reserve + 10)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.2), value: app.toastMessage)
        }
    }
}
