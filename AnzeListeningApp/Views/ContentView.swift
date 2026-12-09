import SwiftUI
import SwiftData

struct ContentView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase

    /// 迷你播放条：只要选过音频就一直在
    private var showMiniPlayer: Bool { app.currentTrackID != nil }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Palette.appBg.ignoresSafeArea()
                tabContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showMiniPlayer {
                MiniPlayerBar(audio: app.audio)
                    .environmentObject(app)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            RootTabBar(selection: $app.selectedTab)
        }
        .background(Palette.appBg.ignoresSafeArea())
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

    @ViewBuilder
    private var tabContent: some View {
        switch app.selectedTab {
        case .home: HomeView()
        case .resource: ResourceView()
        case .settings: ProfileView()
        }
    }
}

// MARK: - 自绘底部 Tab 栏
//
// 不用系统 TabView：系统 TabBar 高度不透明，悬浮的迷你播放条要么压住它、
// 要么得靠魔法数字抬高。自绘后三者是 VStack 里的兄弟节点，永远不会互相遮挡。

struct RootTabBar: View {
    @Binding var selection: AppState.Tab
    @Environment(\.horizontalSizeClass) private var sizeClass

    private struct Item: Identifiable {
        let tab: AppState.Tab
        let title: String
        let symbol: String
        var id: Int { tab.rawValue }
    }

    private var items: [Item] {
        [
            Item(tab: .home, title: "首页", symbol: "house.fill"),
            Item(tab: .resource, title: "资源", symbol: "square.grid.2x2.fill"),
            Item(tab: .settings, title: "我的", symbol: "person.crop.circle.fill")
        ]
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                Button {
                    if selection == item.tab { return }
                    selection = item.tab
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 20, weight: selection == item.tab ? .semibold : .regular))
                        FitText(text: item.title,
                                font: .system(size: 10, weight: selection == item.tab ? .bold : .medium),
                                color: selection == item.tab ? Palette.primary : Palette.textSub,
                                lines: 1, alignment: .center)
                    }
                    .foregroundStyle(selection == item.tab ? Palette.primary : Palette.textSub)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
        .frame(maxWidth: sizeClass == .regular ? 560 : .infinity)
        .background(
            Palette.surface
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) {
                    Rectangle().fill(Palette.line).frame(height: 0.5)
                }
        )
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
