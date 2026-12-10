import SwiftUI
import SwiftData
import UIKit

/// 播放页。
///
/// 布局自上而下：标题栏 → 音波封面 → 曲名 → 进度 → 四个等大功能键 → 播放列表（弹性区）→ 播放控制（固定在底部）。
/// 之所以把控制条固定在最下方：家长单手抱手机时拇指正好落在那一排，
/// 中间空出来的空间正好用来显示当前播放的列表，不用再点一次右上角。
struct PlayerView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query private var settingsQuery: [Settings]
    @State private var showSleepTimer = false
    /// 拖动进度时的手指位置（0...1）。非空 = 正在拖，进度条只跟着手指走。
    /// 旧版在 `onChanged` 里直接 seek，播放器的定时回调又不停改写 currentTime，
    /// 两个来源互相拉扯就是"拖进度条发抖"的根因。
    @State private var dragRatio: CGFloat?

    private var isPad: Bool { sizeClass == .regular }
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

    var body: some View {
        GeometryReader { geo in
            // 封面按屏幕高度取比例，小屏（SE）也不会把播放列表挤没
            let coverHeight = min(max(geo.size.height * 0.22, 92), 190)
            VStack(spacing: isPad ? 14 : 10) {
                header
                cover(height: coverHeight)
                titleBlock
                seekBar
                tools
                if hasFailure {
                    failureCard
                        .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    queuePanel
                }
                transport
            }
            .padding(.horizontal, isPad ? 40 : 20)
            .padding(.top, 4)
            .padding(.bottom, 6)
            .frame(maxWidth: isPad ? 600 : .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .appBackdrop()
        .sheet(isPresented: $showSleepTimer) { sleepTimerSheet }
    }

    // MARK: - 头部

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 38, height: 38)
                    .background(Palette.surface)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起播放页")

            Spacer()

            FitText(text: "正在播放", font: .system(size: 12.5, weight: .semibold),
                    color: Palette.textSub, lines: 1)

            Spacer()

            // 播放列表已经直接显示在页面中间，右上角不再需要入口；
            // 留一个同尺寸空位，保证标题居中不被顶偏。
            Color.clear.frame(width: 38, height: 38)
        }
    }

    // MARK: - 封面（播放中显示音波动效；准备中显示下载进度）

    private func cover(height: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [Palette.primaryLight, Palette.sunLight.opacity(0.85)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))

            RadialGradient(colors: [Palette.surface.opacity(0.55), Palette.surface.opacity(0)],
                           center: .center, startRadius: 4, endRadius: height)

            if app.preparing {
                VStack(spacing: 10) {
                    ProgressView(value: app.downloadProgress)
                        .progressViewStyle(.linear)
                        .tint(Palette.primary)
                        .frame(width: 150)
                    FitText(text: "正在下载音频 \(Int(app.downloadProgress * 100))%",
                            font: .system(size: 12, weight: .semibold), color: Palette.primaryDark,
                            lines: 1, alignment: .center)
                    FitText(text: "下载完成后自动播放，之后都是秒开",
                            font: .system(size: 10), color: Palette.textSub, lines: 1, alignment: .center)
                }
            } else if hasFailure {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Palette.primary)
                    FitText(text: "音频没能加载", font: .system(size: 12, weight: .semibold),
                            color: Palette.primaryDark, lines: 1, alignment: .center)
                }
            } else {
                WaveBarsView(isPlaying: audio.status == .playing, height: height - 24)
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Palette.hairline, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 30)
                .onEnded { value in
                    if value.translation.height > 110 { dismiss() }
                }
        )
    }

    // MARK: - 标题

    private var titleBlock: some View {
        VStack(spacing: 3) {
            FitText(text: audio.currentTrackTitle.isEmpty ? "—" : audio.currentTrackTitle,
                    font: .system(size: 18, weight: .bold), lines: 2, alignment: .center)
            FitText(text: subtitleText,
                    font: .system(size: 10.5), color: Palette.textSub, lines: 1, alignment: .center)
        }
    }

    private var subtitleText: String {
        var parts: [String] = []
        if !app.playQueueName.isEmpty { parts.append(app.playQueueName) }
        if queueCount > 0 { parts.append("第 \(max(queueIndex, 1)) / \(queueCount) 首") }
        parts.append(app.playMode.displayName)
        return parts.joined(separator: " · ")
    }

    // MARK: - 进度

    /// 拖动中用手指位置，其余时间跟随播放
    private var seekRatio: CGFloat {
        if let dragRatio { return dragRatio }
        guard audio.duration > 0 else { return 0 }
        return CGFloat(min(max(audio.currentTime / audio.duration, 0), 1))
    }

    private var displaySeconds: TimeInterval {
        if let dragRatio, audio.duration > 0 { return Double(dragRatio) * audio.duration }
        return audio.currentTime
    }

    private var seekBar: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let ratio = seekRatio
                let aRatio = audio.aRatio
                let bRatio = audio.bRatio

                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.line).frame(height: 5)

                    // A–B 区间：整段铺一层淡色，一眼看出复读在哪一段
                    if let a = aRatio, let b = bRatio, b > a {
                        Capsule()
                            .fill(Palette.primary.opacity(0.22))
                            .frame(width: max(width * CGFloat(b - a), 2), height: 5)
                            .offset(x: width * CGFloat(a))
                    }

                    Capsule()
                        .fill(Palette.primary)
                        .frame(width: max(width * ratio, 0), height: 5)

                    // A / B 打点：取消复读后自动消失（aRatio/bRatio 被清空）
                    if let a = aRatio {
                        abMarker(x: width * CGFloat(a), width: width, isB: false)
                    }
                    if let b = bRatio {
                        abMarker(x: width * CGFloat(b), width: width, isB: true)
                    }

                    Circle().fill(Palette.surface)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Palette.primary, lineWidth: 2))
                        .offset(x: max(width * ratio - 7, 0))
                        .shadow(color: Palette.shadow.opacity(0.12), radius: 2, y: 1)
                }
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard audio.duration > 0 else { return }
                            let x = min(max(value.location.x, 0), width)
                            dragRatio = x / width
                        }
                        .onEnded { value in
                            guard audio.duration > 0 else { dragRatio = nil; return }
                            let x = min(max(value.location.x, 0), width)
                            audio.seek(to: Double(x / width) * audio.duration)
                            dragRatio = nil
                        }
                )
            }
            .frame(height: 22)

            HStack {
                FitText(text: DateUtil.timeString(displaySeconds), font: .system(size: 10),
                        color: Palette.textSub, monospaced: true)
                if let a = audio.aRatio, let b = audio.bRatio, audio.duration > 0 {
                    FitText(text: "复读 \(DateUtil.timeString(a * audio.duration))–\(DateUtil.timeString(b * audio.duration))",
                            font: .system(size: 9.5, weight: .semibold), color: Palette.primary, lines: 1)
                    Spacer(minLength: 6)
                } else {
                    Spacer(minLength: 6)
                }
                FitText(text: audio.duration > 0 ? DateUtil.timeString(audio.duration) : "--:--",
                        font: .system(size: 10), color: Palette.textSub, monospaced: true)
            }
        }
    }

    /// 进度条上的 A / B 打点。A 用主色、B 用深主色，比进度条高出一截，位置一眼可见。
    private func abMarker(x: CGFloat, width: CGFloat, isB: Bool) -> some View {
        Capsule()
            .fill(isB ? Palette.primaryDark : Palette.primary)
            .frame(width: 3, height: 18)
            .offset(x: min(max(x - 1.5, 0), max(width - 3, 0)))
            .allowsHitTesting(false)
    }

    // MARK: - 功能行（四个等大按钮：播放模式 / 倍速 / 复读 / 定时）

    /// 复读按钮的三段状态：未开始 → 已标 A（A 亮主题色）→ A–B 生效（整块高亮）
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
        HStack(spacing: 8) {
            Button {
                let mode = app.cyclePlayMode()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                app.toast(mode.displayName)
            } label: {
                toolCell(symbol: app.playMode.symbol, title: app.playMode.title, caption: "播放模式",
                         active: app.playMode != .sequential)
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

    /// 四个键**同一个尺寸**：等分宽度、固定 64 高、图标 15 / 标题 12.5 / 说明 9.5。
    /// 旧版倍速键没有图标，高度只有 52，比旁边矮一截，看着就是"按钮乱"。
    private func toolCell(symbol: String, title: String, caption: String, active: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(active ? Palette.primary : Palette.text)
                .frame(height: 17)
            FitText(text: title, font: .system(size: 12.5, weight: .bold),
                    color: active ? Palette.primary : Palette.text, lines: 1,
                    minScale: 0.8, alignment: .center)
            FitText(text: caption, font: .system(size: 9.5),
                    color: active ? Palette.primary : Palette.textSub, lines: 1,
                    minScale: 0.8, alignment: .center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 64)
        .background(active ? Palette.primaryLight : Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(active ? Palette.primary.opacity(0.5) : Palette.hairline, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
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

    // MARK: - 中间：当前播放列表

    private var queuePanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.textSub)
                FitText(text: queueCount > 0 ? "播放列表 · \(queueCount) 首" : "播放列表",
                        font: .system(size: 11.5, weight: .bold), color: Palette.textSub, lines: 1)
                Spacer(minLength: 6)
                if !app.playQueueName.isEmpty {
                    FitText(text: app.playQueueName, font: .system(size: 10),
                            color: Palette.textSub, lines: 1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 6)

            if queueTracks.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Palette.textSub.opacity(0.7))
                    FitText(text: "还没有播放列表，从听单或任务里点一首开始",
                            font: .system(size: 10.5), color: Palette.textSub,
                            lines: 2, alignment: .center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 3) {
                            ForEach(Array(queueTracks.enumerated()), id: \.element.id) { index, track in
                                queueRow(track, index: index)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                    .onAppear { scrollToCurrent(proxy, animated: false) }
                    .onChange(of: app.currentTrackID) { _, _ in scrollToCurrent(proxy, animated: true) }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .background(Palette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Palette.hairline, lineWidth: 1)
        )
    }

    private func queueRow(_ track: Track, index: Int) -> some View {
        let isCurrent = app.currentTrackID == track.id
        return HStack(spacing: 8) {
            FitText(text: "\(index + 1)", font: .system(size: 10, weight: .bold),
                    color: isCurrent ? Palette.primary : Palette.textSub,
                    lines: 1, alignment: .center)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                FitText(text: track.title,
                        font: .system(size: 12, weight: isCurrent ? .bold : .medium),
                        color: isCurrent ? Palette.primary : Palette.text, lines: 1)
                FitText(text: "\(DateUtil.timeString(track.duration)) · \(track.album ?? "音频")",
                        font: .system(size: 9.5), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)

            if isCurrent {
                Image(systemName: audio.status == .playing ? "waveform" : "pause.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.primary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(isCurrent ? Palette.primaryLight : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .id(track.id)
        .onTapGesture {
            if isCurrent { audio.toggle(); return }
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

    // MARK: - 底部固定：播放控制

    private var transport: some View {
        HStack(spacing: 0) {
            transportButton(symbol: "backward.fill", size: 18) { app.playPrevious() }
                .accessibilityLabel("上一首")

            transportButton(symbol: "gobackward.15", size: 22) { audio.skip(seconds: -15) }
                .accessibilityLabel("后退 15 秒")

            Button {
                if app.preparing { return }
                if hasFailure { retry() } else { audio.toggle() }
            } label: {
                ZStack {
                    Circle().fill(Palette.primary)
                    if app.preparing {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: hasFailure ? "arrow.clockwise"
                              : (audio.status == .playing ? "pause.fill" : "play.fill"))
                            .font(.system(size: 25, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 64, height: 64)
                .shadow(color: Palette.primary.opacity(0.22), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(hasFailure ? "重新加载" : (audio.status == .playing ? "暂停" : "播放"))

            transportButton(symbol: "goforward.15", size: 22) { audio.skip(seconds: 15) }
                .accessibilityLabel("前进 15 秒")

            transportButton(symbol: "forward.fill", size: 18) { app.playNext() }
                .accessibilityLabel("下一首")
        }
        .padding(.top, 2)
    }

    private func transportButton(symbol: String, size: CGFloat,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 失败提示

    private var failureCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 12, weight: .semibold))
                FitText(text: failureText, font: .system(size: 11.5), color: Palette.text, lines: 3)
                Spacer(minLength: 4)
            }
            HStack(spacing: 8) {
                Button { retry() } label: {
                    FitText(text: "重新加载", font: .system(size: 11, weight: .bold),
                            color: .white, lines: 1)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Palette.primary)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                Button { redownload() } label: {
                    FitText(text: "重新下载", font: .system(size: 11, weight: .bold),
                            color: Palette.primary, lines: 1)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Palette.surface)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Palette.primary, lineWidth: 1))
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            if !audio.fileInfo.isEmpty {
                FitText(text: audio.fileInfo, font: .system(size: 9.5),
                        color: Palette.textSub, lines: 2, monospaced: true)
            }
            FitText(text: "「重新加载」直接再试一次；「重新下载」会删掉本地文件重新下",
                    font: .system(size: 10), color: Palette.textSub, lines: 2)
        }
        .padding(12)
        .background(Palette.primaryLight)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
            FitText(text: "睡眠定时", font: .system(size: 18, weight: .bold))
            if let countdown = audio.sleepCountdownText {
                FitText(text: "剩余 \(countdown)，到时间自动暂停", font: .system(size: 12),
                        color: Palette.primary, lines: 1)
            } else {
                FitText(text: "到时间后自动暂停", font: .system(size: 12), color: Palette.textSub)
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
                        FitText(text: "\(minutes) 分钟", font: .system(size: 14, weight: .medium))
                        Spacer()
                        if active {
                            FitText(text: "进行中", font: .system(size: 11, weight: .bold),
                                    color: Palette.primary, lines: 1)
                        }
                    }
                    .padding(12)
                    .background(active ? Palette.primaryLight : Palette.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                        .background(Palette.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .padding(20)
        .background(Palette.appBg)
        .presentationDetents([.medium])
    }
}

// MARK: - 音波动效（参考网易云黑胶的音波）
//
// 用 `TimelineView(.animation)` 驱动：不额外开 Timer、退出页面自动停，
// 暂停时把 `paused` 置 true，波柱静止在当前高度，不空转耗电。
// `height` 由封面高度传入，小屏上波柱自动变矮，不会顶出圆角。

struct WaveBarsView: View {
    let isPlaying: Bool
    var height: CGFloat = 120
    private let count = 19

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isPlaying)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 5) {
                ForEach(0..<count, id: \.self) { index in
                    bar(index: index, time: time)
                }
            }
            .frame(height: max(height, 40))
            .frame(maxWidth: .infinity)
        }
        .accessibilityLabel(isPlaying ? "正在播放" : "已暂停")
    }

    private func bar(index: Int, time: Double) -> some View {
        // 中间高、两边低，再叠一层不同频率的正弦让波柱错落
        let fromCenter = abs(Double(index) - Double(count - 1) / 2) / (Double(count) / 2)
        let shape = 1.0 - 0.55 * fromCenter
        let phase = Double(index) * 0.62
        let wave = 0.5 + 0.5 * sin(time * 2.3 + phase)
        let amp = isPlaying ? (0.35 + 0.65 * wave) * shape : 0.22 * shape
        let tall = max(height - 20, 40)
        let barHeight = 10 + tall * amp
        return Capsule()
            .fill(LinearGradient(colors: [Palette.primary, Palette.purple],
                                 startPoint: .bottom, endPoint: .top))
            .frame(width: 6, height: max(barHeight, 8))
            .opacity(isPlaying ? 0.55 + 0.45 * amp : 0.45)
    }
}
