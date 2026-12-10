import SwiftUI
import UIKit

// MARK: - 尺寸

enum DockMetrics {
    /// 旧系统兜底播放条的高度
    static let barHeight: CGFloat = 60
    /// 左右留白，和系统 Tab 栏对齐
    static let sideInset: CGFloat = 16
}

// MARK: - 按下即时反馈
//
// 手指按下的一瞬间就给缩放 + 变淡，完全不依赖状态回传，
// 所以"点了没反应/卡一下"的感觉不会出现在任何一个按钮上。
//
// 注意这里**没有 `.animation`**：按下、抬起都是瞬时切换。
// 加上过渡动画反而会出事 —— 抬手那一拍正好也是"换字形"的时刻，
// 一个动画事务会顺手把字形切换也插值掉，于是出现残影。

struct InstantPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .transaction { $0.disablesAnimations = true }
    }
}

// MARK: - 毛玻璃（只给 iOS 26 以下的兜底播放条用）
//
// iOS 26 上播放条住在系统附属槽里，玻璃由系统绘制；这条只在老系统出现。

struct ChromeBlur: UIViewRepresentable {
    var style: UIBlurEffect.Style = .systemChromeMaterial
    var cornerRadius: CGFloat = DockMetrics.barHeight / 2

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        view.effect = UIBlurEffect(style: style)
    }
}

struct DockGlass: View {
    var body: some View {
        ChromeBlur()
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.7))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.05), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.07), radius: 10, x: 0, y: 3)
    }
}

// MARK: - 播放条（iOS 26 · 系统 Tab 栏附属槽）
//
// 这个视图**不画背景**：系统已经在它外面铺好了和 Tab 栏同一块液态玻璃，
// 我们只放内容 —— 封面 / 曲名+时间 / 播放键。
// 高度、圆角、内边距、以及 Tab 栏收起时怎么缩，全部由系统接管；
// 这也是 Apple「音乐」「播客」里那条 mini player 的原生做法。

@available(iOS 26.0, *)
struct PlayerAccessory: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine

    /// 乐观状态：手指抬起就把图标换成目标态，不等音频引擎回传
    @State private var optimistic: Bool?

    private var isPlaying: Bool { optimistic ?? (audio.status == .playing) }
    private var busy: Bool { app.preparing || audio.isLoading }
    private var coverSide: CGFloat { 30 }

    private var title: String {
        let value = audio.currentTrackTitle
        return value.isEmpty ? "正在播放" : value
    }

    var body: some View {
        // 没在播放时返回 EmptyView，而不是让系统留一条空玻璃在 Tab 栏上方。
        // 取消播放 / 播放结束（currentTrackID 清空）时它也自然消失。
        Group {
            if app.currentTrackID == nil {
                EmptyView()
            } else {
                HStack(spacing: 10) {
                    openArea
                    playButton
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .onChange(of: audio.status) { _, new in
                    if let target = optimistic, (new == .playing) == target { optimistic = nil }
                }
                .onChange(of: audio.currentTrackTitle) { _, _ in optimistic = nil }
            }
        }
    }

    // MARK: 左侧：封面 + 文字，整块点开播放页
    //
    // 用 onTapGesture 而不是再套一个 Button：播放键本身是 Button，
    // 按钮套按钮在附属槽这种被系统裁切的容器里反应很怪。

    private var openArea: some View {
        HStack(spacing: 10) {
            cover
            VStack(alignment: .leading, spacing: 1) {
                FitText(text: title, font: .system(size: 14, weight: .semibold), lines: 1)
                subtitle
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            app.showingPlayer = true
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("打开播放页，当前 \(title)")
    }

    private var cover: some View {
        ZStack {
            // 圆形封面（原来是 8pt 圆角的方形，在系统附属槽的胶囊里显得"方方正正"）
            Circle()
                .fill(LinearGradient(colors: [Palette.primary, Palette.primaryDark],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if busy {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(0.55)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: coverSide, height: coverSide)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white.opacity(0.30), lineWidth: 1))
    }

    @ViewBuilder
    private var subtitle: some View {
        if app.preparing {
            FitText(text: "下载 \(Int(app.downloadProgress * 100))%",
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

    // MARK: 播放 / 暂停

    private var playButton: some View {
        Button { toggle() } label: {
            ZStack {
                // 两个字形常驻、只切 opacity —— 不再是 if/else 插拔视图，
                // 也就不会出现"旧图标淡出、新图标淡入"的残影帧。
                PlayPauseGlyph(isPlaying: isPlaying, size: 18,
                               weight: .semibold, color: Palette.text)
                    .opacity(busy ? 0 : 1)
                if busy {
                    ProgressView().tint(Palette.text).scaleEffect(0.6)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .transaction { $0.disablesAnimations = true }
        }
        .buttonStyle(InstantPressStyle())
        .accessibilityLabel(isPlaying ? "暂停" : "播放")
    }

    private func toggle() {
        guard !busy else { return }
        // ⚠️ 两条顺序上的坑，都是这里踩过的：
        // ① 目标态必须在 `togglePlayback()` **之前**算 —— 引擎同步改 status，
        //    调用之后 `isPlaying` 已经是新值，再取反拿到的就是反的真值
        //    （表现：音乐在放、按钮还是播放键；再点一下按钮变了、音乐却停了）；
        // ② 也要在它之前**先显示** —— `resume()` 里的 `setActive` 是同步的，
        //    冷启动 / 从后台回来时会阻塞几十毫秒，先切字形才不会让点击感觉迟钝。
        let target = !isPlaying
        optimistic = target
        // 走 AppState 的统一入口：额度用完时点播放会弹提示、不切乐观态
        guard app.togglePlayback() else {
            optimistic = nil
            return
        }
        // 兜底：1 秒后引擎仍没到目标态（加载失败、被别处改状态），撤掉乐观态回到真值
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let pending = optimistic, (audio.status == .playing) != pending { optimistic = nil }
        }
    }
}

// MARK: - 播放条（iOS 26 以下）
//
// 老系统没有附属槽，这条自绘胶囊贴在系统 Tab 栏上方。
// 它只是一个"回到播放页"的入口，不再负责和 Tab 栏联动收缩。

struct MiniPlayerBar: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine

    private var coverSide: CGFloat { DockMetrics.barHeight - 18 }

    @State private var optimistic: Bool?

    private var isPlaying: Bool { optimistic ?? (audio.status == .playing) }
    private var busy: Bool { app.preparing || audio.isLoading }

    private var title: String {
        let value = audio.currentTrackTitle
        return value.isEmpty ? "正在播放" : value
    }

    var body: some View {
        HStack(spacing: 10) {
            openButton
            playButton
        }
        .padding(.leading, 9)
        .padding(.trailing, 8)
        .frame(height: DockMetrics.barHeight)
        .background(DockGlass())
        .contentShape(Capsule())
        .onChange(of: audio.status) { _, new in
            if let target = optimistic, (new == .playing) == target {
                optimistic = nil
            }
        }
        .onChange(of: audio.currentTrackTitle) { _, _ in
            optimistic = nil
        }
    }

    private var openButton: some View {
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
    }

    private var cover: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [Palette.primary, Palette.primaryDark],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if busy {
                Circle()
                    .stroke(Color.white.opacity(0.28), lineWidth: 2.5)
                    .frame(width: coverSide - 14, height: coverSide - 14)
                Circle()
                    .trim(from: 0, to: max(0.05, app.preparing ? app.downloadProgress : 0.05))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: coverSide - 14, height: coverSide - 14)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: coverSide, height: coverSide)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
    }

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

    private var playButton: some View {
        Button { toggle() } label: {
            ZStack {
                PlayPauseGlyph(isPlaying: isPlaying, size: 17,
                               weight: .bold, color: Palette.text)
                    .opacity(busy ? 0 : 1)
                if busy {
                    ProgressView().tint(Palette.text).scaleEffect(0.62)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .transaction { $0.disablesAnimations = true }
        }
        .buttonStyle(InstantPressStyle())
        .accessibilityLabel(isPlaying ? "暂停" : "播放")
    }

    private func toggle() {
        guard !busy else { return }
        // ⚠️ 两条顺序上的坑，都是这里踩过的：
        // ① 目标态必须在 `togglePlayback()` **之前**算 —— 引擎同步改 status，
        //    调用之后 `isPlaying` 已经是新值，再取反拿到的就是反的真值
        //    （表现：音乐在放、按钮还是播放键；再点一下按钮变了、音乐却停了）；
        // ② 也要在它之前**先显示** —— `resume()` 里的 `setActive` 是同步的，
        //    冷启动 / 从后台回来时会阻塞几十毫秒，先切字形才不会让点击感觉迟钝。
        let target = !isPlaying
        optimistic = target
        // 走 AppState 的统一入口：额度用完时点播放会弹提示、不切乐观态
        guard app.togglePlayback() else {
            optimistic = nil
            return
        }
        // 兜底：1 秒后引擎仍没到目标态（加载失败、被别处改状态），撤掉乐观态回到真值
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let pending = optimistic, (audio.status == .playing) != pending { optimistic = nil }
        }
    }
}
