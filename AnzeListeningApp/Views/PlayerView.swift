import SwiftUI
import SwiftData
import UIKit

/// 播放页（沉浸式深色，参考网易云的播放页）
///
/// 分区自上而下，与需求里的分区图一一对应：
/// 1. 顶栏：收起 / 「正在播放」 / 播放列表按钮（列表不再常驻页面，点按钮弹出）
/// 2. 动效区：环形频谱（长度来自真实音频频谱），占满中间弹性空间
/// 3. 进度条 + 时间
/// 4. 音频信息区：曲名纯白，其余信息浅灰
/// 5. 功能按钮区：播放模式 / 倍速 / 复读 / 定时，一排四个
/// 6. 播放按钮区：上一首 / 后退 15 / 播放 / 前进 15 / 下一首
struct PlayerView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query private var settingsQuery: [Settings]
    @State private var showSleepTimer = false
    @State private var showQueue = false
    /// 拖动进度时的手指位置（0...1）。非空 = 正在拖，进度条只跟着手指走。
    @State private var dragRatio: CGFloat?
    /// 松手后到播放头追上来之前，继续显示手指位置，避免"回跳一下再跳过去"
    @State private var settleRatio: CGFloat?
    /// 乐观状态：手指抬起就把播放键换成目标态，不等音频引擎回传（否则会慢半拍）
    @State private var optimistic: Bool?

    private var isPad: Bool { sizeClass == .regular }
    /// 播放键实际显示的状态：乐观态优先
    private var isPlayingUI: Bool { optimistic ?? (audio.status == .playing) }
    private var rates: [Double] { settingsQuery.first?.playbackRateOptions ?? [0.6, 0.8, 1.0, 1.2, 1.5] }
    private var queueCount: Int { app.playQueue.count }
    private var queueIndex: Int {
        guard let id = app.currentTrackID,
              let index = app.playQueue.firstIndex(where: { $0 == id }) else { return 0 }
        return index + 1
    }
    private var queueTracks: [Track] { app.playQueue.compactMap { app.track(byID: $0) } }
    private var hasFailure: Bool { !app.playFailure.isEmpty || !audio.errorMessage.isEmpty }
    private var failureText: String { app.playFailure.isEmpty ? audio.errorMessage : app.playFailure }

    // 深色页面里自己的"墨色"，不跟着系统浅色模式变。
    // 必须是 `let`：`var` 会被算进 memberwise init，而 private 属性会让整个
    // 初始化器变成 private —— ContentView 就建不出这个视图了。
    private let ink = Color.white
    private let inkSub = Color.white.opacity(0.58)
    private let inkFaint = Color.white.opacity(0.34)
    /// 功能键常态色：浅灰。深色底上用纯白会四条一起"发亮"，反而显得吵
    private let inkDim = Color.white.opacity(0.56)

    var body: some View {
        GeometryReader { geo in
            // 圆盘尺寸：宽度优先，但最多吃掉 42% 的屏幕高度，
            // 否则小屏（SE）上会把下面的按钮挤出去。
            let maxWidth = geo.size.width - (isPad ? 96 : 56)
            let diameter = min(maxWidth, max(geo.size.height * 0.42, 150))

            VStack(spacing: 0) {
                header

                stage(diameter: diameter)
                    .frame(maxHeight: .infinity)

                seekBar
                    .padding(.top, 6)

                titleBlock
                    .padding(.top, 14)

                tools
                    .padding(.top, 18)

                if hasFailure {
                    failureCard
                        .padding(.top, 12)
                }

                transport
                    .padding(.top, 16)
            }
            .padding(.horizontal, isPad ? 44 : 24)
            .padding(.top, 6)
            .padding(.bottom, 10)
            .frame(maxWidth: isPad ? 560 : .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(PlayerBackdrop())
        // 整个播放页固定深色：沉浸感 + 白字在浅色系统下也可读。
        // 只影响这一层，退出播放页后其它页面照常跟随系统。
        .preferredColorScheme(.dark)
        // 引擎回传了正确状态就撤掉乐观态（图标从此跟真实播放状态走）
        .onChange(of: audio.status) { _, new in
            if let target = optimistic, (new == .playing) == target { optimistic = nil }
        }
        .onChange(of: app.currentTrackID) { _, _ in optimistic = nil }
        .sheet(isPresented: $showSleepTimer) { sleepTimerSheet }
        .sheet(isPresented: $showQueue) { queueSheet }
        // 播放页是 fullScreenCover，根视图上的 alert 盖不住它，这里再挂一次。
        // 两个入口（播放页大按钮 / 播放条按钮）都要给出同一句解释。
        .dailyLimitAlert()
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.92))
                    .frame(width: 40, height: 40)
                    .background(ink.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起播放页")

            Spacer()

            FitText(text: "正在播放", font: .system(size: 12.5, weight: .semibold),
                    color: inkSub, lines: 1)

            Spacer()

            // 列表从页面里挪到这里：点开是半屏面板，向下拖就收起来
            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.92))
                    .frame(width: 40, height: 40)
                    .background(ink.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放列表，共 \(queueCount) 首")
        }
    }

    // MARK: - 动效区

    private func stage(diameter: CGFloat) -> some View {
        ZStack {
            SpectrumDialView(spectrum: audio.spectrum, audio: audio,
                             diameter: diameter, isPlaying: audio.status == .playing)

            if app.preparing {
                VStack(spacing: 8) {
                    ProgressView(value: app.downloadProgress)
                        .progressViewStyle(.linear)
                        .tint(.white)
                        .frame(width: 130)
                    FitText(text: "正在下载 \(Int(app.downloadProgress * 100))%",
                            font: .system(size: 11, weight: .semibold),
                            color: ink.opacity(0.8), lines: 1, alignment: .center)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if hasFailure {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(ink.opacity(0.75))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    // MARK: - 进度

    /// 拖动中用手指位置，其余时间跟随播放
    private var seekRatio: CGFloat {
        if let dragRatio { return dragRatio }
        guard audio.duration > 0 else { return 0 }
        let ratio = CGFloat(min(max(audio.currentTime / audio.duration, 0), 1))
        // 松手后 seek 是异步的：播放头可能还停在旧位置几帧。
        // 这期间继续显示手指位置，宁可"等它一下"，也不要回跳一次再跳回来。
        if let settleRatio, abs(ratio - settleRatio) > 0.012 { return settleRatio }
        return ratio
    }

    private var displaySeconds: TimeInterval {
        if let dragRatio, audio.duration > 0 { return Double(dragRatio) * audio.duration }
        if let settleRatio, audio.duration > 0,
           abs(audio.currentTime / audio.duration - Double(settleRatio)) > 0.012 {
            return Double(settleRatio) * audio.duration
        }
        return audio.currentTime
    }

    private var seekBar: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)

                // 整根进度条（轨道 / A-B 区间 / 已播放 / 打点 / 滑块）在**一次 Canvas 绘制**里画完。
                // 以前是 5 个独立视图叠 ZStack：拖动时每个都在改 frame / offset，
                // 任何一帧的布局或隐式动画错位都会看起来"闪"。Canvas 只有一个绘制批次，
                // 不存在错位，也没法被隐式动画插值。
                SeekTrack(ratio: min(max(seekRatio, 0), 1),
                          a: audio.aRatio,
                          b: audio.bRatio)
                    .frame(width: width, height: 22)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard audio.duration > 0 else { return }
                                let x = min(max(value.location.x, 0), width)
                                let ratio = x / width
                                dragRatio = ratio
                                settleRatio = nil
                                // 只更新显示时间，真 seek 留到松手 —— 拖动中每秒 30 次 seek
                                // 会把音频卡成幻灯片
                                audio.previewSeek(to: Double(ratio) * audio.duration)
                            }
                            .onEnded { value in
                                guard audio.duration > 0 else {
                                    dragRatio = nil
                                    return
                                }
                                let x = min(max(value.location.x, 0), width)
                                let ratio = x / width
                                let target = Double(ratio) * audio.duration
                                dragRatio = nil
                                settleRatio = ratio
                                audio.endPreviewSeek()
                                audio.seek(to: target)
                                // 兜底：万一播放器没能停在目标位置，0.9 秒后交还给真实进度
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 900_000_000)
                                    if settleRatio == ratio { settleRatio = nil }
                                }
                            }
                    )
            }
            .frame(height: 22)

            HStack(spacing: 6) {
                FitText(text: DateUtil.timeString(displaySeconds), font: .system(size: 10.5),
                        color: inkSub, lines: 1, monospaced: true)

                if let a = audio.aRatio, let b = audio.bRatio, audio.duration > 0 {
                    FitText(text: "复读 \(DateUtil.timeString(a * audio.duration))–\(DateUtil.timeString(b * audio.duration))",
                            font: .system(size: 9.5, weight: .semibold),
                            color: Palette.primary, lines: 1)
                }

                Spacer(minLength: 6)

                FitText(text: audio.duration > 0 ? DateUtil.timeString(audio.duration) : "--:--",
                        font: .system(size: 10.5), color: inkFaint, lines: 1, monospaced: true)
            }
        }
    }

    // MARK: - 音频信息区

    private var titleBlock: some View {
        VStack(spacing: 5) {
            // 曲名不加粗：文件名本身就长，加粗在深色底上会"糊"，细一点更清爽
            FitText(text: audio.currentTrackTitle.isEmpty ? "—" : audio.currentTrackTitle,
                    font: .system(size: 18, weight: .regular), color: ink.opacity(0.96),
                    lines: 2, alignment: .center)
                .frame(maxWidth: .infinity)
            FitText(text: subtitleText,
                    font: .system(size: 11), color: inkSub, lines: 1, alignment: .center)
        }
    }

    private var subtitleText: String {
        var parts: [String] = []
        if !app.playQueueName.isEmpty { parts.append(app.playQueueName) }
        if queueCount > 0 { parts.append("第 \(max(queueIndex, 1)) / \(queueCount) 首") }
        parts.append(app.playMode.displayName)
        return parts.joined(separator: " · ")
    }

    // MARK: - 功能按钮区

    /// 复读按钮的三段状态：未开始 → 已标 A → A–B 生效
    private var abTitle: String {
        if audio.bRatio != nil { return "A–B" }
        if audio.aRatio != nil { return "A" }
        return "A⇄B"
    }

    private var abCaption: String {
        if audio.bRatio != nil { return "复读中" }
        if audio.aRatio != nil { return "再点设B" }
        return "复读"
    }

    private var tools: some View {
        HStack(spacing: 0) {
            Button {
                let mode = app.cyclePlayMode()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                app.toast(mode.displayName)
            } label: {
                toolCell(symbol: app.playMode.symbol, title: app.playMode.title,
                         caption: "播放模式", active: app.playMode != .sequential)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放模式，当前\(app.playMode.displayName)")

            Menu {
                ForEach(rates, id: \.self) { value in
                    Button {
                        audio.setRate(Float(value))
                    } label: {
                        HStack {
                            Text(String(format: "%.1f×", value))
                            if abs(Double(audio.rate) - value) < 0.01 { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                toolCell(symbol: "speedometer", title: String(format: "%.1f×", audio.rate),
                         caption: "倍速", active: abs(audio.rate - 1) > 0.01)
            }

            Button { handleABTap() } label: {
                toolCell(symbol: "repeat", title: abTitle, caption: abCaption,
                         active: audio.aRatio != nil)
            }
            .buttonStyle(.plain)

            // 定时：设好之后按钮直接变倒计时（旧版设完按钮毫无变化，家长以为没点上）
            Button { showSleepTimer = true } label: {
                if let countdown = audio.sleepCountdownText {
                    toolCell(symbol: "moon.zzz.fill", title: countdown, caption: "定时中", active: true)
                } else {
                    toolCell(symbol: "moon", title: "定时", caption: "到时暂停", active: false)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(audio.sleepCountdownText.map { "睡眠定时剩余 \($0)" } ?? "设置睡眠定时")
        }
    }

    /// 四个键等分宽度。常态是**浅灰**（安静，不抢中间那块动效的注意力），
    /// 激活时变成**白色**（不是以前的橙色：深色底下橙字和紫色动效打架）。
    /// 图标用 .light 粗细，细一档之后深色底上反而更清楚。
    private func toolCell(symbol: String, title: String, caption: String, active: Bool) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .light))
                .foregroundStyle(active ? ink : inkDim)
                .frame(height: 19)
            FitText(text: title, font: .system(size: 12.5, weight: .regular),
                    color: active ? ink : inkDim,
                    lines: 1, minScale: 0.8, alignment: .center)
            FitText(text: caption, font: .system(size: 9.5, weight: .regular),
                    color: active ? ink.opacity(0.62) : inkFaint,
                    lines: 1, minScale: 0.8, alignment: .center)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    /// 每一次点击都要有"看得见 + 摸得着"的反应，否则家长会以为没点上
    private func handleABTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if audio.duration <= 0 {
            app.toast("音频还没加载完，稍等一下再标记")
            return
        }
        if audio.aRatio == nil {
            audio.setA()
            app.toast("A 点已标记，再点一次设 B 点")
        } else if audio.bRatio == nil {
            audio.setB()
            app.toast("A–B 区间复读已生效")
        } else {
            audio.clearAB()
            app.toast("已取消复读")
        }
    }

    // MARK: - 播放按钮区

    private var transport: some View {
        HStack(spacing: 0) {
            transportButton(symbol: "backward.fill", size: 18) { app.playPrevious() }
                .accessibilityLabel("上一首")

            transportButton(symbol: "gobackward.15", size: 22) { audio.skip(seconds: -15) }
                .accessibilityLabel("后退 15 秒")

            Button {
                if app.preparing { return }
                if hasFailure { retry() } else { togglePlay() }
            } label: {
                ZStack {
                    // 取消橙色圆底：中间的动效本身就是全场最亮的元素，
                    // 再垫一个实心橙圆就是两块光源在抢。纯白图标更干净。
                    playGlyph
                        .opacity(app.preparing ? 0 : 1)
                    if app.preparing {
                        ProgressView().tint(.white).scaleEffect(1.15)
                    }
                }
                .frame(width: 66, height: 66)
                .contentShape(Rectangle())
                // 播放/暂停/失败图标之间切换一律不动画：
                // 一旦被动画插值，两个字形会同时出现在同一帧里 —— 那就是残影。
                .transaction { $0.disablesAnimations = true }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(hasFailure ? "重新加载" : (isPlayingUI ? "暂停" : "播放"))

            transportButton(symbol: "goforward.15", size: 22) { audio.skip(seconds: 15) }
                .accessibilityLabel("前进 15 秒")

            transportButton(symbol: "forward.fill", size: 18) { app.playNext() }
                .accessibilityLabel("下一首")
        }
    }

    private func transportButton(symbol: String, size: CGFloat,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(ink.opacity(0.92))
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 中间大键的字形：播放/暂停 + 失败重试图标，两个常驻、只切 opacity。
    /// 这样切换时不会有"两个图标叠在一起"的过渡帧（残影的来源）。
    private var playGlyph: some View {
        ZStack {
            PlayPauseGlyph(isPlaying: isPlayingUI, size: 34, weight: .medium, color: .white)
                .opacity(hasFailure ? 0 : 1)
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(.white)
                .opacity(hasFailure ? 1 : 0)
        }
        .transaction { $0.disablesAnimations = true }
    }

    private func togglePlay() {
        // 目标态先算好：引擎会同步改 `audio.status`，调用之后再取反只会拿到反的真实值
        let target = !isPlayingUI
        // 先切字形再调用：`activateSession()` 是同步的，冷启动/回前台时会等几十毫秒
        optimistic = target
        // 额度用完：不切字形、直接弹提示（统一入口负责判限额）
        guard app.togglePlayback() else {
            optimistic = nil
            return
        }
        // 兜底：1 秒内引擎没回传预期状态就撤掉乐观态，图标不会一直停在错的字形
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let pending = optimistic, (audio.status == .playing) != pending { optimistic = nil }
        }
    }

    // MARK: - 播放列表（半屏面板，向下拖即收起）

    private var queueSheet: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(inkSub)
                FitText(text: queueCount > 0 ? "播放列表 · \(queueCount) 首" : "播放列表",
                        font: .system(size: 14, weight: .bold), color: ink, lines: 1)
                Spacer(minLength: 6)
                if !app.playQueueName.isEmpty {
                    FitText(text: app.playQueueName, font: .system(size: 11),
                            color: inkSub, lines: 1)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 10)

            if queueTracks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(inkFaint)
                    FitText(text: "还没有播放列表，从听单或任务里点一首开始",
                            font: .system(size: 12), color: inkSub,
                            lines: 2, alignment: .center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 2) {
                            ForEach(Array(queueTracks.enumerated()), id: \.element.id) { index, track in
                                queueRow(track, index: index)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 24)
                    }
                    .onAppear { scrollToCurrent(proxy, animated: false) }
                    .onChange(of: app.currentTrackID) { _, _ in scrollToCurrent(proxy, animated: true) }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.ultraThinMaterial)
        .preferredColorScheme(.dark)
    }

    private func queueRow(_ track: Track, index: Int) -> some View {
        let isCurrent = app.currentTrackID == track.id
        return HStack(spacing: 10) {
            FitText(text: "\(index + 1)", font: .system(size: 11, weight: .bold),
                    color: isCurrent ? Palette.primary : inkFaint,
                    lines: 1, alignment: .center)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                FitText(text: track.title,
                        font: .system(size: 13, weight: isCurrent ? .bold : .medium),
                        color: isCurrent ? Palette.primary : ink, lines: 1)
                FitText(text: "\(DateUtil.timeString(track.duration)) · \(track.album ?? "音频")",
                        font: .system(size: 10.5), color: inkSub, lines: 1)
            }
            Spacer(minLength: 4)

            if isCurrent {
                Image(systemName: audio.status == .playing ? "waveform" : "pause.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.primary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(isCurrent ? Palette.primary.opacity(0.16) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .id(track.id)
        .onTapGesture {
            if isCurrent { _ = app.togglePlayback(); return }
            let ids = app.playQueue
            let name = app.playQueueName
            Task { await app.play(trackID: track.id, queue: ids, queueName: name) }
        }
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let id = app.currentTrackID, queueTracks.contains(where: { $0.id == id }) else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    // MARK: - 失败提示

    private var failureCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 12, weight: .semibold))
                FitText(text: failureText, font: .system(size: 11.5), color: ink, lines: 3)
                Spacer(minLength: 4)
            }
            HStack(spacing: 8) {
                Button { retry() } label: {
                    FitText(text: "重新加载", font: .system(size: 11, weight: .bold),
                            color: Color(hex: "1A1210"), lines: 1)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(ink, in: Capsule())
                }
                .buttonStyle(.plain)

                Button { redownload() } label: {
                    FitText(text: "重新下载", font: .system(size: 11, weight: .bold),
                            color: ink, lines: 1)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(ink.opacity(0.12), in: Capsule())
                        .overlay(Capsule().stroke(ink.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            if !audio.fileInfo.isEmpty {
                FitText(text: audio.fileInfo, font: .system(size: 9.5),
                        color: inkSub, lines: 2, monospaced: true)
            }
        }
        .padding(12)
        .background(ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func retry() {
        guard let id = app.currentTrackID else { return }
        app.playFailure = ""
        audio.errorMessage = ""
        Task { await app.play(trackID: id, queue: app.playQueue, queueName: app.playQueueName) }
    }

    private func redownload() {
        guard let id = app.currentTrackID else { return }
        app.playFailure = ""
        audio.errorMessage = ""
        Task { await app.redownload(trackID: id) }
    }

    // MARK: - 睡眠定时

    private var sleepTimerSheet: some View {
        VStack(spacing: 14) {
            FitText(text: "睡眠定时", font: .system(size: 18, weight: .bold), color: ink)
            if let countdown = audio.sleepCountdownText {
                FitText(text: "剩余 \(countdown)，到时间自动暂停", font: .system(size: 12),
                        color: Palette.primary, lines: 1)
            } else {
                FitText(text: "到时间后自动暂停", font: .system(size: 12), color: inkSub)
            }

            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                let active = audio.sleepPlannedMinutes == minutes
                Button {
                    audio.startSleepTimer(minutes: minutes)
                    showSleepTimer = false
                    app.toast("已设置 \(minutes) 分钟后暂停")
                } label: {
                    HStack {
                        Image(systemName: "moon").foregroundStyle(Palette.primary)
                        FitText(text: "\(minutes) 分钟", font: .system(size: 14, weight: .medium),
                                color: ink)
                        Spacer()
                        if active {
                            FitText(text: "进行中", font: .system(size: 11, weight: .bold),
                                    color: Palette.primary, lines: 1)
                        }
                    }
                    .padding(12)
                    .background(active ? Palette.primary.opacity(0.18) : ink.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if audio.sleepRemaining != nil {
                Button {
                    audio.cancelSleepTimer()
                    showSleepTimer = false
                    app.toast("已取消睡眠定时")
                } label: {
                    FitText(text: "取消定时", font: .system(size: 14, weight: .bold),
                            color: Color.red, lines: 1, alignment: .center)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .padding(20)
        .presentationDetents([.medium])
        .presentationBackground(.ultraThinMaterial)
        .preferredColorScheme(.dark)
    }
}

// MARK: - 进度条本体

/// 一整根进度条在**一次 Canvas 绘制**里画完。
///
/// 旧实现是 5 个独立视图叠在 ZStack 里（轨道 / A-B 区 / 已播放 / 两个打点 / 滑块），
/// 拖动时每一帧都在改 frame 与 offset。只要有一个视图的布局或隐式动画慢半拍，
/// 视觉上就是"整根条闪一下"。Canvas 只有一个绘制批次：
/// 没有布局、没有子视图、也没法被隐式动画插值，物理上不可能错位。
private struct SeekTrack: View {
    var ratio: CGFloat
    var a: Double?
    var b: Double?

    private let trackHeight: CGFloat = 4
    private let knobSize: CGFloat = 12

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let midY = size.height / 2
            let track = CGRect(x: 0, y: midY - trackHeight / 2,
                               width: width, height: trackHeight)
            let radius = trackHeight / 2

            // 轨道
            context.fill(Path(roundedRect: track, cornerRadius: radius),
                         with: .color(.white.opacity(0.20)))

            // A–B 区间：整段铺一层淡色，一眼看出复读在哪一段
            if let a, let b, b > a {
                let x0 = width * CGFloat(a)
                let x1 = width * CGFloat(b)
                context.fill(Path(roundedRect: CGRect(x: x0, y: midY - trackHeight / 2,
                                                      width: max(x1 - x0, trackHeight),
                                                      height: trackHeight),
                                 cornerRadius: radius),
                             with: .color(Palette.primary.opacity(0.55)))
            }

            // 已播放段
            let played = min(max(width * ratio, 0), width)
            if played > 0.5 {
                context.fill(Path(roundedRect: CGRect(x: 0, y: midY - trackHeight / 2,
                                                      width: played, height: trackHeight),
                                 cornerRadius: radius),
                             with: .color(.white.opacity(0.95)))
            }

            // A / B 打点：竖一截出来，位置一眼可见
            for (value, color) in [(a, Palette.primary), (b, Palette.primaryDark)] {
                guard let value else { continue }
                let x = min(max(width * CGFloat(value), 0), width)
                context.fill(Path(roundedRect: CGRect(x: x - 1.5, y: midY - 9,
                                                     width: 3, height: 18),
                                  cornerRadius: 1.5),
                             with: .color(color))
            }

            // 滑块
            let knobX = min(max(played - knobSize / 2, 0), max(width - knobSize, 0))
            context.fill(Path(ellipseIn: CGRect(x: knobX, y: midY - knobSize / 2,
                                               width: knobSize, height: knobSize)),
                         with: .color(.white))
        }
    }
}
