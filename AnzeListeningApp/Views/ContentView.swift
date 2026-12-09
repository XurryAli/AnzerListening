import SwiftUI
import SwiftData

struct ContentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    private var isPad: Bool { sizeClass == .regular }

    private let iPadTabs: [(title: String, icon: String, tab: AppState.Tab)] = [
        ("首页", "house.fill", .home),
        ("计划", "calendar.badge.clock", .plan),
        ("资源", "folder.fill", .resource),
        ("成绩", "rosette", .stats),
        ("设置", "gearshape.fill", .settings)
    ]

    var body: some View {
        ZStack {
            Palette.appBg.ignoresSafeArea()

            if isPad {
                iPadLayout
            } else {
                iPhoneLayout
            }

            // 全局 toast
            if let message = app.toastMessage {
                VStack {
                    Spacer()
                    Text(message)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Palette.text.opacity(0.9))
                        .clipShape(Capsule())
                        .padding(.bottom, 90)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .animation(.easeOut, value: app.toastMessage)
                .allowsHitTesting(false)
                .zIndex(100)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                app.refreshPlan()
                app.loadDailySeconds()
            }
        }
    }

    // MARK: iPhone：TabView
    private var iPhoneLayout: some View {
        TabView(selection: $app.selectedTab) {
            HomeView().tag(AppState.Tab.home)
                .tabItem { Label("首页", systemImage: "house.fill") }
            PlayerPlaceholderView().tag(AppState.Tab.player)
                .tabItem { Label("播放", systemImage: "headphones") }
            PlanView().tag(AppState.Tab.plan)
                .tabItem { Label("计划", systemImage: "calendar.badge.clock") }
            ResourceView().tag(AppState.Tab.resource)
                .tabItem { Label("资源", systemImage: "folder.fill") }
            StatsView().tag(AppState.Tab.stats)
                .tabItem { Label("成绩", systemImage: "rosette") }
            SettingsView().tag(AppState.Tab.settings)
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
        .tint(Palette.primary)
        .fullScreenCover(isPresented: $app.showingPlayer) {
            PlayerView().environmentObject(app)
        }
    }

    // MARK: iPad：左侧听单 + 右侧播放器（分栏，不增加操作层级）
    private var iPadLayout: some View {
        NavigationSplitView {
            List {
                ForEach(iPadTabs, id: \.tab) { item in
                    Button { app.selectedTab = item.tab } label: {
                        Label(item.title, systemImage: item.icon)
                            .foregroundStyle(app.selectedTab == item.tab ? Palette.primary : Palette.text)
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("安泽听力宝")
        } detail: {
            Group {
                switch app.selectedTab {
                case .plan: PlanView()
                case .resource: ResourceView()
                case .stats: StatsView()
                case .settings: SettingsView()
                default: HomeView()
                }
            }
        }
        .fullScreenCover(isPresented: $app.showingPlayer) {
            PlayerView().environmentObject(app)
        }
    }
}

/// 播放 Tab 的占位：真正播放页是全屏 cover。点这个 Tab 直接开播/进播放页。
private struct PlayerPlaceholderView: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        ZStack {
            Palette.appBg.ignoresSafeArea()
            VStack(spacing: 18) {
                BareIcon(symbol: "headphones", size: 46, color: Palette.primary)
                FitText(text: app.audio.currentTrackTitle.isEmpty ? "还没有播放内容" : app.audio.currentTrackTitle,
                        font: .system(size: 20, weight: .bold), lines: 2, alignment: .center)
                PrimaryButton(title: app.audio.status == .playing ? "回到播放页" : "开始今日熏听") {
                    if app.audio.status == .stopped {
                        Task { await app.playToday() }
                    } else {
                        app.showingPlayer = true
                    }
                }
                .padding(.horizontal, 40)
            }
            .padding()
        }
        .onAppear {
            if app.audio.status == .stopped {
                Task { await app.playToday() }
            }
        }
    }
}
