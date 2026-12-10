import SwiftUI

/// 根容器：**系统原生 `TabView`**。
///
/// 之前是自己画一个胶囊 Tab 栏（为了做折叠动效）——现在不需要了：
/// iOS 26 的原生 Tab 栏本身就能收起（`tabBarMinimizeBehavior`），
/// 播放条也有官方位置（`tabViewBottomAccessory`，就是 Apple「音乐」用的那个槽位）。
/// 交给系统做的好处：
/// · Tab 栏是真正的液态玻璃，深浅色、取样、圆角、收起后的那颗圆钮全是原生的；
/// · 收起动作由系统统一驱动，**不区分页面** —— 首页、资源、我的，以及推入的
///   设置 / 计划 / 统计页，只要往下滚都会收，不用每页各挂一个滚动探针；
/// · 播放条和 Tab 栏在同一个玻璃层里，收起时一起缩，不会出现"一个收一个没收"。
struct ContentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        tabs
            // 玻璃栏背后的底色：原生 Tab 栏是半透明的，底下不能是系统的白/黑
            .background(Palette.appBg.ignoresSafeArea())
            // 选中项用主题橙；未选中交给系统（原生 Tab 栏的次级色）
            .tint(Palette.primary)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    app.refreshTodayTasks()
                    app.loadDailySeconds()
                }
            }
            .fullScreenCover(isPresented: $app.showingPlayer) {
                PlayerView(audio: app.audio).environmentObject(app)
            }
            // 每日限额提示：额度用完时点播放会走到这里
            .dailyLimitAlert(enabled: !app.showingPlayer)
            // 全局轻提示（原来只写进 toastMessage、没有任何视图渲染，等于全部静默）
            .modifier(GlobalToast())
    }

    // MARK: - Tab

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 26.1, *) {
            // iOS 26.1 起，用 `EmptyView` 条件隐藏已经**不管用**了：
            // 附属槽会一直挂着一颗空的玻璃胶囊（录屏里那条空白悬浮窗）。
            // 官方给的正解是 `tabViewBottomAccessory(isEnabled:content:)`，
            // isEnabled 为 false 时系统连位置都不预留。
            baseTabs
                .tabViewBottomAccessory(isEnabled: hasTrack) {
                    PlayerAccessory(audio: app.audio)
                        .environmentObject(app)
                }
                .tabBarMinimizeBehavior(.onScrollDown)
        } else if #available(iOS 26.0, *) {
            // 26.0 上条件内容还是有效的（26.1 才有的回归）
            baseTabs
                .tabViewBottomAccessory {
                    PlayerAccessory(audio: app.audio)
                        .environmentObject(app)
                }
                .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            // iOS 26 以下没有附属槽，退回一条自绘播放条（贴在系统 Tab 栏上方）
            baseTabs
        }
    }

    private var hasTrack: Bool { app.currentTrackID != nil }

    private var baseTabs: some View {
        TabView(selection: $app.selectedTab) {
            HomeView()
                .modifier(LegacyMiniPlayerInset())
                .tabItem { Label(AppState.Tab.home.navTitle, systemImage: AppState.Tab.home.navSymbol) }
                .tag(AppState.Tab.home)

            ResourceView()
                .modifier(LegacyMiniPlayerInset())
                .tabItem { Label(AppState.Tab.resource.navTitle, systemImage: AppState.Tab.resource.navSymbol) }
                .tag(AppState.Tab.resource)

            ProfileView()
                .modifier(LegacyMiniPlayerInset())
                .tabItem { Label(AppState.Tab.settings.navTitle, systemImage: AppState.Tab.settings.navSymbol) }
                .tag(AppState.Tab.settings)
        }
    }
}

// MARK: - Tab 标题与图标

extension AppState.Tab {
    var navTitle: String {
        switch self {
        case .home: return "首页"
        case .resource: return "资源"
        case .settings: return "我的"
        }
    }

    /// 只给线性符号：系统 Tab 栏会自动把选中项画成实心
    var navSymbol: String {
        switch self {
        case .home: return "house"
        case .resource: return "folder"
        case .settings: return "person.crop.circle"
        }
    }
}

// MARK: - iOS 26 以下的兜底播放条
//
// 系统附属槽是 iOS 26 才有的。老系统上把播放条贴在 Tab 栏上方，
// 保证"能回到播放页"这件事不因系统版本消失。

struct LegacyMiniPlayerInset: ViewModifier {
    @EnvironmentObject private var app: AppState

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                if app.currentTrackID != nil {
                    MiniPlayerBar(audio: app.audio)
                        .padding(.horizontal, DockMetrics.sideInset)
                        .padding(.bottom, 6)
                }
            }
        }
    }
}

// MARK: - 每日限额提示
//
// 额度用完不是一个"悄悄不起来"的状态：孩子点了播放必须得到解释，
// 否则只会一遍遍地点，然后判定 App 坏了。
// 这里用 alert 而不是 toast —— 它需要被看见、被确认。

struct DailyLimitAlert: ViewModifier {
    /// 播放页是 fullScreenCover，它自己会挂一份；根视图这份在播放页盖住时关掉，
    /// 免得两个 alert 抢同一个 isPresented（系统只会让其中一个真正弹出来）。
    var enabled: Bool = true
    @EnvironmentObject private var app: AppState

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.alert("今天的聆听时间已用完", isPresented: $app.limitAlert) {
                Button("知道了", role: .cancel) { }
            } message: {
                Text(app.limitAlertMessage)
            }
        } else {
            content
        }
    }
}

extension View {
    func dailyLimitAlert(enabled: Bool = true) -> some View {
        modifier(DailyLimitAlert(enabled: enabled))
    }
}

// MARK: - 全局轻提示
//
// `AppState.toast(...)` 一直在写 toastMessage，但此前没有任何视图渲染它，
// 所以"已到定时时间""播放失败"这类提示全是无声的。这里补上唯一的展示位置。

struct GlobalToast: ViewModifier {
    @EnvironmentObject private var app: AppState

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let message = app.toastMessage {
                    Text(message)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.appBg)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Palette.text.opacity(0.92), in: Capsule())
                        .padding(.top, 6)
                        .padding(.horizontal, 24)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.18), value: app.toastMessage)
    }
}
