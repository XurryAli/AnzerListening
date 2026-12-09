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
        ("我的", "gearshape.fill", .settings)
    ]

    var body: some View {
        ZStack {
            Palette.appBg.ignoresSafeArea()

            if isPad {
                iPadLayout
            } else {
                iPhoneLayout
            }

            // 全局悬浮迷你播放条（贴底，位于 TabBar 之上）
            if app.audio.status != .stopped {
                MiniPlayerBar()
                    .environmentObject(app)
                    .zIndex(50)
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
                        .padding(.bottom, 96)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .animation(.easeOut, value: app.toastMessage)
                .allowsHitTesting(false)
                .zIndex(100)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                app.refreshTodayTasks()
                app.loadDailySeconds()
            }
        }
        .fullScreenCover(isPresented: $app.showingPlayer) {
            PlayerView().environmentObject(app)
        }
    }

    // MARK: iPhone：TabView（无播放 tab）
    private var iPhoneLayout: some View {
        TabView(selection: $app.selectedTab) {
            HomeView().tag(AppState.Tab.home)
                .tabItem { Label("首页", systemImage: "house.fill") }
            PlanView().tag(AppState.Tab.plan)
                .tabItem { Label("计划", systemImage: "calendar.badge.clock") }
            ResourceView().tag(AppState.Tab.resource)
                .tabItem { Label("资源", systemImage: "folder.fill") }
            StatsView().tag(AppState.Tab.stats)
                .tabItem { Label("成绩", systemImage: "rosette") }
            SettingsView().tag(AppState.Tab.settings)
                .tabItem { Label("我的", systemImage: "gearshape.fill") }
        }
        .tint(Palette.primary)
    }

    // MARK: iPad：左侧导航 + 右侧内容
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
    }
}

// MARK: - 全局悬浮迷你播放条

struct MiniPlayerBar: View {
    @EnvironmentObject var app: AppState

    private var title: String { app.audio.currentTrackTitle }
    private var isPlaying: Bool { app.audio.status == .playing }

    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                // 封面
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LinearGradient(colors: [Palette.mintLight, Palette.sunLight],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "music.note")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Palette.primary)
                }
                .frame(width: 42, height: 42)

                // 标题 + 来源
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: title.isEmpty ? "正在播放" : title,
                            font: .system(size: 13, weight: .bold), lines: 1)
                    FitText(text: app.playQueueName.isEmpty ? "安泽听力宝" : app.playQueueName,
                            font: .system(size: 10), color: Palette.textSub, lines: 1)
                }

                Spacer(minLength: 4)

                // 迷你进度（细线）
                if app.audio.duration > 0 {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Palette.line).frame(height: 3)
                            Capsule().fill(Palette.primary)
                                .frame(width: g.size.width * CGFloat(app.audio.currentTime / app.audio.duration), height: 3)
                        }
                    }
                    .frame(width: 60)
                }

                // 播放 / 暂停
                Button { app.audio.toggle() } label: {
                    ZStack {
                        Circle().fill(Palette.primary)
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 38, height: 38)
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "暂停" : "播放")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: Color.black.opacity(0.12), radius: 12, x: 0, y: -2)
            .padding(.horizontal, 12)
            .padding(.bottom, 74) // 抬到 TabBar 之上
            .contentShape(Rectangle())
            .onTapGesture { app.showingPlayer = true }
        }
        .allowsHitTesting(true)
    }
}
