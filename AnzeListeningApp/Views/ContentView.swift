import SwiftUI
import SwiftData

struct ContentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase

    /// 迷你播放条：只要选过音频就一直在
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
        .fullScreenCover(isPresented: $app.showingPlayer) {
            PlayerView(audio: app.audio).environmentObject(app)
        }
        .overlay(alignment: .bottom) {
            if let message = app.toastMessage {
                Text(message)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Palette.text.opacity(0.92))
                    .clipShape(Capsule())
                    .padding(.horizontal, 32)
                    .padding(.bottom, showMiniPlayer ? 118 : 64)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.toastMessage)
    }

    /// 迷你播放条用 safeAreaInset 挂在每个 Tab 内容的底部。
    /// TabView 内容的安全区已经排除了 Tab 栏，所以这条永远落在 Tab 栏「上方」，
    /// 既不会遮挡 Tab 栏，也不用魔法数字去抬高。
    @ViewBuilder
    private func tabRoot<V: View>(_ content: V) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showMiniPlayer {
                    MiniPlayerBar(audio: app.audio)
                        .environmentObject(app)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
    }
}

// MARK: - 悬浮迷你播放条（贴在 Tab 栏上方，点击进全屏播放页）

struct MiniPlayerBar: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine

    private var title: String {
        let value = audio.currentTrackTitle
        return value.isEmpty ? "正在播放" : value
    }
    private var isPlaying: Bool { audio.status == .playing }
    private var progress: CGFloat {
        guard audio.duration > 0 else { return 0 }
        return CGFloat(min(max(audio.currentTime / audio.duration, 0), 1))
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Palette.primaryLight)
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.primary)
            }
            .frame(width: 38, height: 38)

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

            Spacer(minLength: 4)

            if app.preparing || audio.isLoading {
                ProgressView().scaleEffect(0.75).frame(width: 34, height: 34)
            } else {
                Button { audio.toggle() } label: {
                    ZStack {
                        Circle().fill(Palette.primary)
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "暂停" : "播放")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            ZStack(alignment: .bottomLeading) {
                Palette.surface
                GeometryReader { geo in
                    Rectangle().fill(Palette.primary.opacity(0.9))
                        .frame(width: geo.size.width * progress, height: 2)
                }
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 3)
        .contentShape(Rectangle())
        .onTapGesture { app.showingPlayer = true }
        .accessibilityAddTraits(.isButton)
    }
}
