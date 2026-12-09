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

    /// 迷你播放条是否显示：只要选过音频就一直在，和苹果播客一致
    private var showMiniPlayer: Bool { app.currentTrackID != nil }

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
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Palette.text.opacity(0.92))
                        .clipShape(Capsule())
                        .padding(.horizontal, 24)
                        .padding(.bottom, showMiniPlayer ? 150 : 96)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .animation(.easeOut(duration: 0.2), value: app.toastMessage)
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
            PlayerView(audio: app.audio).environmentObject(app)
        }
        .overlay(alignment: .bottom) {
            if showMiniPlayer {
                MiniPlayerBar(audio: app.audio)
                    .environmentObject(app)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(60)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: showMiniPlayer)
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

// MARK: - 全局悬浮迷你播放条（苹果播客风格：悬浮胶囊，置于 TabBar 之上）

struct MiniPlayerBar: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var title: String {
        let t = audio.currentTrackTitle
        return t.isEmpty ? "正在播放" : t
    }
    private var isPlaying: Bool { audio.status == .playing }
    private var progress: CGFloat {
        guard audio.duration > 0 else { return 0 }
        return CGFloat(min(max(audio.currentTime / audio.duration, 0), 1))
    }

    var body: some View {
        HStack(spacing: 10) {
            // 封面
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [Palette.mintLight, Palette.skyLight],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "waveform")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Palette.primary)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                FitText(text: title, font: .system(size: 13, weight: .bold), lines: 1)
                HStack(spacing: 5) {
                    FitText(text: app.playQueueName.isEmpty ? "安泽听力宝" : app.playQueueName,
                            font: .system(size: 10), color: Palette.textSub, lines: 1)
                    if audio.isLoading {
                        Text("缓冲中…")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.primary)
                    } else if audio.duration > 0 {
                        Text(DateUtil.timeString(audio.currentTime))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Palette.textSub)
                    }
                }
            }

            Spacer(minLength: 4)

            if audio.isLoading {
                ProgressView().scaleEffect(0.8)
                    .frame(width: 34, height: 34)
            } else {
                Button { audio.toggle() } label: {
                    ZStack {
                        Circle().fill(Palette.primary)
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "暂停" : "播放")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            // 进度细线压在卡片底部
            ZStack(alignment: .bottomLeading) {
                Palette.surface
                GeometryReader { g in
                    Rectangle().fill(Palette.primary.opacity(0.85))
                        .frame(width: g.size.width * progress, height: 2.5)
                }
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 4)
        .padding(.horizontal, 12)
        .padding(.bottom, sizeClass == .regular ? 16 : 64) // 抬到 TabBar 之上
        .contentShape(Rectangle())
        .onTapGesture { app.showingPlayer = true }
        .accessibilityAddTraits(.isButton)
    }
}
