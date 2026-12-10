import SwiftUI
import SwiftData
import UIKit

struct ContentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase

    /// 迷你播放条：只要选过音频就一直在，固定在 Tab 栏正上方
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
                    // 播放条出现后整体抬高，避免被压住
                    // （Tab 栏约 83pt + 播放条 60pt + 间距 10pt ≈ 153，留点余量）
                    .padding(.bottom, showMiniPlayer ? 168 : 64)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.toastMessage)
    }

    /// 每个 Tab 内容底部挂一条**固定播放条**。
    ///
    /// 用 `safeAreaInset(edge: .bottom)` 而不是 overlay：
    /// 系统会把这条 inset 排在 Tab 栏**之上**，而且会自动给滚动内容让出位置，
    /// 页面最后一行不会压在播放条底下。iOS 26 的浮动 Tab 栏也能自动正确避让。
    @ViewBuilder
    private func tabRoot<V: View>(_ content: V) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showMiniPlayer {
                    MiniPlayerBar(audio: app.audio)
                        .environmentObject(app)
                        // 与 Tab 栏左右留白对齐，看起来是同一条"底部悬浮层"
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                        // iPad 上不铺满整屏，居中更像系统控件
                        .frame(maxWidth: 640)
                }
            }
    }
}

// MARK: - 迷你播放条
//
// 形态：一条 60pt 高的胶囊，毛玻璃底、宽度与 Tab 栏对齐，常驻在 Tab 栏上方。
// 不再支持拖动 —— 位置固定，手势只用来"点开播放页"，不存在任何位移计算，
// 也就不可能再出现上一版那种拖动掉帧/闪帧。
//
// 视觉上刻意和系统 Tab 栏保持一致：
// · 形状都是胶囊（Capsule），圆角随高度自适应；
// · 背景都用系统材质（.ultraThinMaterial），深色模式自动跟着变，不写死颜色；
// · 边框用 `Color.primary.opacity(0.06)`，同样跟随浅色/深色。

struct MiniPlayerBar: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine

    private let barHeight: CGFloat = 60
    private let coverSide: CGFloat = 42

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
        HStack(spacing: 11) {
            // 左：封面 + 两行文字，整块可点开播放页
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

            // 播放 / 暂停：纯图标，不垫圆底（与系统播放条一致）
            Button { if !busy { audio.toggle() } } label: {
                ZStack {
                    if busy {
                        ProgressView().tint(Palette.text).scaleEffect(0.66)
                    } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(Palette.text)
                    }
                }
                .frame(width: 42, height: 42)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlaying ? "暂停" : "播放")

            Button { closeBar() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.textSub)
                    .frame(width: 28, height: 42)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("停止播放并关闭")
        }
        .padding(.leading, 9)
        .padding(.trailing, 10)
        .frame(height: barHeight)
        .background(barMaterial)
        // 进度线贴在胶囊内底部，两端被胶囊裁掉，不会破坏形状
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                Capsule()
                    .fill(Palette.primary)
                    .frame(width: max(geo.size.width * progress, 0), height: 2)
            }
            .frame(height: 2)
            .padding(.horizontal, 2)
            .padding(.bottom, 1)
            .allowsHitTesting(false)
            .opacity(busy ? 0 : 1)
        }
        .clipShape(Capsule())
        .overlay(
            Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    // MARK: 背景材质

    /// 系统材质：跟随浅色 / 深色，和 Tab 栏同一套毛玻璃语言。
    private var barMaterial: some View {
        ZStack {
            Capsule().fill(.ultraThinMaterial)
            // 极淡的一层主题色，让播放条在浅色背景上不至于"发灰"，
            // 和 Tab 栏那种"透出底色"的观感更接近
            Capsule().fill(Palette.surface.opacity(0.18))
        }
    }

    // MARK: 封面

    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(LinearGradient(colors: [Palette.primary, Palette.primaryDark],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if busy {
                Circle()
                    .stroke(Color.white.opacity(0.28), lineWidth: 2.5)
                    .frame(width: 24, height: 24)
                Circle()
                    .trim(from: 0, to: max(0.05, app.preparing ? app.downloadProgress : 0.05))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: coverSide, height: coverSide)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    // MARK: 副标题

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

    // MARK: 关闭

    /// 关掉播放条 = 停止播放并清空当前曲目。
    /// 只置空 currentTrackID 不够：AVPlayer 会继续在后台出声。
    private func closeBar() {
        audio.stop()
        app.currentTrackID = nil
        app.playQueueName = ""
    }
}
