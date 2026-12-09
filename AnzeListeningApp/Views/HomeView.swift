import SwiftUI
import SwiftData

struct HomeView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query private var settingsQuery: [Settings]
    @State private var showPlaylist = false

    private var isPad: Bool { sizeClass == .regular }
    private var settings: Settings? { settingsQuery.first }
    private var simpleMode: Bool { settings?.isSimpleMode ?? false }

    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    if !simpleMode {
                        greeting
                        progressCard
                        if app.activePlan != nil { planStrip }
                    }
                    todayLabel
                    heroCard(width: geo.size.width)
                    if !simpleMode { quickGrid }
                }
                .padding(.horizontal, isPad ? 24 : 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: Metrics.contentWidth(isPad: isPad))
                .frame(maxWidth: .infinity)
            }
        }
        .background(Palette.appBg.ignoresSafeArea())
        .sheet(isPresented: $showPlaylist) { playlistSheet }
    }

    // MARK: 问候
    private var greeting: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: "你好呀 👋", font: .system(size: 22, weight: .heavy), lines: 1)
                FitText(text: "今天也来听听故事吧", font: .system(size: 13), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 8)
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.sunLight)
                Text("🦊").font(.system(size: 28))
            }
            .frame(width: 50, height: 50)
            .fixedSize()
            .accessibilityLabel("小狐狸头像")
        }
    }

    // MARK: 今日听力进度
    private var progressCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    FitText(text: "今日听力", font: .system(size: 13, weight: .semibold), color: Palette.textSub)
                    Spacer(minLength: 8)
                    FitText(text: "\(Int(app.dailyListenedSeconds / 60)) / \(settings?.dailyLimitMinutes ?? 20) 分钟",
                            font: .system(size: 14, weight: .heavy), color: Palette.primary,
                            lines: 1, minScale: 0.9, monospaced: true)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.line)
                        Capsule()
                            .fill(LinearGradient(colors: [Palette.sun, Palette.primary],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(0, g.size.width * progressRatio))
                    }
                }
                .frame(height: 12)
                HStack {
                    FitText(text: "已听 \(Int(app.dailyListenedSeconds / 60)) 分钟",
                            font: .system(size: 11), color: Palette.textSub)
                    Spacer(minLength: 8)
                    FitText(text: "还剩 \(Int(app.remainingSeconds() / 60)) 分钟",
                            font: .system(size: 11), color: Palette.textSub)
                }
            }
        }
    }

    private var progressRatio: CGFloat {
        let limit = app.dailyLimitSeconds()
        guard limit > 0 else { return 0 }
        return CGFloat(min(app.dailyListenedSeconds / limit, 1))
    }

    // MARK: 计划进度条
    private var planStrip: some View {
        Button { app.selectedTab = .plan } label: {
            Card {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar.badge.clock")
                            .font(.system(size: 12, weight: .semibold))
                        FitText(text: app.activePlan?.name ?? "熏听计划",
                                font: .system(size: 12, weight: .bold), lines: 1)
                        Spacer(minLength: 6)
                        if let plan = app.activePlan {
                            FitText(text: "第 \(PlanEngine.currentDayIndex(plan: plan)) / \(plan.totalDays) 天 ›",
                                    font: .system(size: 12, weight: .heavy), color: Palette.primary,
                                    lines: 1, minScale: 0.85, monospaced: true)
                        }
                    }
                    PlanCells(plan: app.activePlan)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: 今日听单标题
    private var todayLabel: some View {
        Button { showPlaylist = true } label: {
            HStack {
                FitText(text: "今日听单 · \(app.todayTracks().count) 首 ›",
                        font: .system(size: 13, weight: .bold), color: Palette.textSub)
                Spacer(minLength: 8)
                if !simpleMode {
                    FitText(text: "🔥 坚持打卡", font: .system(size: 12, weight: .semibold), color: Palette.primary)
                }
            }
            .padding(.horizontal, 2)
        }
        .buttonStyle(.plain)
    }

    // MARK: 主角：大播放键
    private func heroCard(width: CGFloat) -> some View {
        let first = app.todayTracks().first
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: "FFD9A8"), Color(hex: "FF9E7A"), Color(hex: "FF7A5C")],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(Color.white.opacity(0.15)).frame(width: 170, height: 170)
                .offset(x: width * 0.45, y: -50)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                    FitText(text: "接着听", font: .system(size: 11, weight: .heavy))
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.white.opacity(0.9))
                .foregroundStyle(Palette.primaryDark)
                .clipShape(Capsule())

                FitText(text: app.activePlan?.name ?? first?.album ?? "安泽听力宝",
                        font: .system(size: 24, weight: .heavy), color: .white, lines: 2)
                FitText(text: first.map { "《\($0.title)》" } ?? "去资源库添加音频吧",
                        font: .system(size: 13), color: .white.opacity(0.92), lines: 1)

                HStack(spacing: 14) {
                    Button { Task { await app.playToday() } } label: {
                        ZStack {
                            Circle().fill(.white)
                            Image(systemName: "play.fill")
                                .font(.system(size: 32, weight: .bold))
                                .foregroundStyle(Palette.primary)
                                .offset(x: 3)
                        }
                    }
                    .frame(width: Metrics.heroPlay, height: Metrics.heroPlay)
                    .fixedSize()
                    .buttonStyle(.plain)
                    .accessibilityLabel("播放")

                    VStack(alignment: .leading, spacing: 3) {
                        FitText(text: first.map { "《\($0.title)》" } ?? "还没有内容",
                                font: .system(size: 14, weight: .bold), color: .white, lines: 1)
                        FitText(text: "点一下从上次断点继续",
                                font: .system(size: 12), color: .white.opacity(0.85), lines: 1)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.top, 8)
            }
            .padding(20)
        }
        .frame(height: 210)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: Color.black.opacity(0.08), radius: 14, x: 0, y: 6)
    }

    // MARK: 次级入口
    private var quickGrid: some View {
        HStack(spacing: Metrics.gap) {
            quickItem(title: "换内容", sub: "去资源库选",
                      symbol: "books.vertical.fill", tint: Palette.sky, bg: Palette.skyLight) {
                app.selectedTab = .resource
            }
            quickItem(title: "看成绩", sub: "本周记录",
                      symbol: "rosette", tint: Palette.purple, bg: Palette.purpleLight) {
                app.selectedTab = .stats
            }
        }
    }

    private func quickItem(title: String, sub: String, symbol: String,
                           tint: Color, bg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconSlot(symbol: symbol, foreground: tint, background: bg)
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: title, font: .system(size: 13, weight: .bold), lines: 1)
                    FitText(text: sub, font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 4)
            }
            .padding(14)
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 今日听单管理

private extension HomeView {
    var playlistSheet: some View {
        NavigationStack {
            List {
                if app.todayTracks().isEmpty {
                    FitText(text: "听单还是空的，去资源库选几首吧", font: .system(size: 13), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    ForEach(Array(app.todayTracks().enumerated()), id: \.element.id) { index, track in
                        HStack(spacing: 10) {
                            Image(systemName: "music.note").font(.system(size: 14)).foregroundStyle(Palette.mintDark)
                            VStack(alignment: .leading, spacing: 2) {
                                FitText(text: track.title, font: .system(size: 13, weight: .semibold), lines: 1)
                                FitText(text: "第 \(index + 1) 首", font: .system(size: 11), color: Palette.textSub)
                            }
                            Spacer(minLength: 4)
                            Button { Task { await app.play(track: track) } } label: {
                                Image(systemName: "play.circle.fill").font(.system(size: 22)).foregroundStyle(Palette.primary)
                            }
                            .buttonStyle(.plain)
                            Button { app.removeFromToday(trackID: track.id) } label: {
                                Image(systemName: "minus.circle.fill").font(.system(size: 20)).foregroundStyle(Palette.textSub)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .onMove { offsets, destination in
                        app.moveTodayTrack(from: offsets, to: destination)
                    }
                    .onDelete { offsets in
                        let tracks = app.todayTracks()
                        for index in offsets where index < tracks.count {
                            app.removeFromToday(trackID: tracks[index].id)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("今日听单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { EditButton() }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") { app.clearToday() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showPlaylist = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 计划格子（首页 / 计划页共用）

struct PlanCells: View {
    let plan: Plan?

    var body: some View {
        HStack(spacing: 4) {
            if let plan {
                let current = PlanEngine.currentDayIndex(plan: plan)
                let total = max(plan.totalDays, current)
                ForEach(0..<min(total, 30), id: \.self) { i in
                    let day = i + 1
                    Capsule()
                        .fill(cellColor(day: day, current: current))
                        .frame(height: 8)
                }
            }
        }
        .accessibilityLabel("计划进度")
    }

    private func cellColor(day: Int, current: Int) -> Color {
        if day < current { return Palette.sun }
        if day == current { return Palette.primary }
        return Palette.line
    }
}
