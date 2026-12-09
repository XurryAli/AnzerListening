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
                .tabItem { Label("我的", systemImage: "gearshape.fill") }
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

/// 播放 Tab：展示当前计划、当前曲目与今日听单；完整播放器仍是全屏 cover。
private struct PlayerPlaceholderView: View {
    @EnvironmentObject var app: AppState

    private var tracks: [Track] { app.todayTracks() }
    private var currentID: UUID? { app.currentTrackID }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                header
                planCard
                currentCard
                queueSection
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.appBg.ignoresSafeArea())
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: "今日熏听", font: .system(size: 24, weight: .heavy))
                FitText(text: "当前计划与今日听单", font: .system(size: 12), color: Palette.textSub)
            }
            Spacer(minLength: 8)
            if app.audio.status != .stopped {
                Button { app.showingPlayer = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.expand.vertical").font(.system(size: 13, weight: .bold))
                        FitText(text: "播放器", font: .system(size: 12, weight: .bold))
                    }
                    .foregroundStyle(Palette.primary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var planCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 12, weight: .bold))
                    FitText(text: "当前计划", font: .system(size: 12, weight: .bold), color: Palette.textSub)
                    Spacer(minLength: 6)
                    Button { app.selectedTab = .plan } label: {
                        FitText(text: "查看 ›", font: .system(size: 12, weight: .bold), color: Palette.primary)
                    }
                    .buttonStyle(.plain)
                }
                if let plan = app.activePlan {
                    FitText(text: plan.name, font: .system(size: 20, weight: .heavy), lines: 1)
                    FitText(text: "第 \(PlanEngine.currentDayIndex(plan: plan)) / \(plan.totalDays) 天 · \(plan.mode.displayName)",
                            font: .system(size: 12), color: Palette.textSub, monospaced: true)
                    PlanCells(plan: plan)
                } else {
                    FitText(text: "还没有计划，去计划页创建吧", font: .system(size: 13), color: Palette.textSub)
                }
            }
        }
    }

    private var currentCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform").font(.system(size: 12, weight: .bold))
                    FitText(text: "当前曲目", font: .system(size: 12, weight: .bold), color: Palette.textSub)
                }
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.primaryLight)
                        Image(systemName: "headphones").font(.system(size: 24)).foregroundStyle(Palette.primary)
                    }
                    .frame(width: 52, height: 52).fixedSize()
                    VStack(alignment: .leading, spacing: 3) {
                        FitText(text: app.audio.currentTrackTitle.isEmpty
                                ? (tracks.first?.title ?? "还没有播放内容")
                                : app.audio.currentTrackTitle,
                                font: .system(size: 15, weight: .bold), lines: 2)
                        FitText(text: app.audio.status == .playing ? "正在播放"
                                : app.audio.status == .paused ? "已暂停" : "点下方按钮开始",
                                font: .system(size: 11), color: Palette.textSub)
                    }
                    Spacer(minLength: 4)
                }
                PrimaryButton(title: app.audio.status == .stopped ? "开始今日熏听" : "回到播放页") {
                    if app.audio.status == .stopped {
                        Task { await app.playToday() }
                    } else {
                        app.showingPlayer = true
                    }
                }
            }
        }
    }

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                FitText(text: "今日听单 · \(tracks.count) 首", font: .system(size: 13, weight: .bold), color: Palette.textSub)
                Spacer(minLength: 8)
                Button { app.selectedTab = .plan } label: {
                    FitText(text: "管理 ›", font: .system(size: 12, weight: .bold), color: Palette.primary)
                }
                .buttonStyle(.plain)
            }
            if tracks.isEmpty {
                FitText(text: "听单为空，去资源页添加音频", font: .system(size: 13), color: Palette.textSub)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(Palette.surface)
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusInner, style: .continuous))
            } else {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.mintLight)
                            Text("\(index + 1)").font(.system(size: 12, weight: .heavy)).foregroundStyle(Palette.mintDark)
                        }
                        .frame(width: 30, height: 30).fixedSize()
                        VStack(alignment: .leading, spacing: 2) {
                            FitText(text: track.title, font: .system(size: 13, weight: .semibold), lines: 1)
                            FitText(text: track.album ?? "音频", font: .system(size: 11), color: Palette.textSub, lines: 1)
                        }
                        Spacer(minLength: 4)
                        if currentID == track.id {
                            StateTag(kind: .done)
                        }
                        Button { Task { await app.play(track: track) } } label: {
                            Image(systemName: "play.circle.fill").font(.system(size: 22)).foregroundStyle(Palette.primary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(Palette.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }
}
