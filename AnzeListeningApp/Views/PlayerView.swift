import SwiftUI
import SwiftData
import UIKit

struct PlayerView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query private var settingsQuery: [Settings]
    @State private var showSleepTimer = false
    @State private var showQueue = false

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
        ZStack {
            Palette.appBg.ignoresSafeArea()

            VStack(spacing: isPad ? 18 : 14) {
                header
                cover
                titleBlock
                seekBar
                // 反馈：功能行（倍速/复读/定时）放在主控之上，主播放键落在拇指最舒服的位置
                tools
                controls
                if hasFailure { failureCard }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, isPad ? 44 : 24)
            .padding(.top, 6)
            .padding(.bottom, 18)
            .frame(maxWidth: isPad ? 560 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showSleepTimer) { sleepTimerSheet }
        .sheet(isPresented: $showQueue) { queueSheet }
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

            FitText(text: "正在播放", font: .system(size: 13, weight: .semibold),
                    color: Palette.textSub, lines: 1)

            Spacer()

            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 38, height: 38)
                    .background(Palette.surface)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放列表")
        }
    }

    // MARK: - 封面（播放中显示音波动效；准备中显示下载进度）

    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(LinearGradient(colors: [Palette.primaryLight, Palette.sunLight.opacity(0.85)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))

            // 内层柔光，让音波像浮在光里
            RadialGradient(colors: [Palette.surface.opacity(0.55), Palette.surface.opacity(0)],
                           center: .center, startRadius: 4, endRadius: 150)

            if app.preparing {
                VStack(spacing: 12) {
                    ProgressView(value: app.downloadProgress)
                        .progressViewStyle(.linear)
                        .tint(Palette.primary)
                        .frame(width: 160)
                    FitText(text: "正在下载音频 \(Int(app.downloadProgress * 100))%",
                            font: .system(size: 12, weight: .semibold), color: Palette.primaryDark,
                            lines: 1, alignment: .center)
                    FitText(text: "下载完成后自动播放，之后都是秒开",
                            font: .system(size: 10), color: Palette.textSub, lines: 1, alignment: .center)
                }
            } else if hasFailure {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(Palette.primary)
                    FitText(text: "音频没能加载", font: .system(size: 12, weight: .semibold),
                            color: Palette.primaryDark, lines: 1, alignment: .center)
                }
            } else {
                // 参考网易云的黑胶音波：一根根立起来的圆头波柱，随音乐呼吸
                WaveBarsView(isPlaying: audio.status == .playing)
            }
        }
        .frame(height: isPad ? 230 : 200)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Palette.hairline, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.height > 110 { dismiss() }
                }
        )
    }

    // MARK: - 标题

    private var titleBlock: some View {
        VStack(spacing: 4) {
            FitText(text: audio.currentTrackTitle.isEmpty ? "—" : audio.currentTrackTitle,
                    font: .system(size: 19, weight: .bold), lines: 2, alignment: .center)
            FitText(text: subtitleText,
                    font: .system(size: 11), color: Palette.textSub, lines: 1, alignment: .center)
        }
    }

    private var subtitleText: String {
        var parts: [String] = []
        if !app.playQueueName.isEmpty { parts.append(app.playQueueName) }
        if queueCount > 0 { parts.append("第 \(max(queueIndex, 1)) / \(queueCount) 首") }
        parts.append("倍速 \(String(format: "%.1f", audio.rate))×")
        return parts.joined(separator: " · ")
    }

    // MARK: - 进度

    private var seekBar: some View {
        VStack(spacing: 5) {
            GeometryReader { geo in
                let ratio = audio.duration > 0 ? CGFloat(audio.currentTime / audio.duration) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.line).frame(height: 5)
                    Capsule().fill(Palette.primary)
                        .frame(width: max(geo.size.width * ratio, 0), height: 5)
                    Circle().fill(.white)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Palette.primary, lineWidth: 2))
                        .offset(x: max(geo.size.width * ratio - 7, 0))
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                }
                .frame(height: 20)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard audio.duration > 0 else { return }
                    audio.seek(to: Double(location.x / geo.size.width) * audio.duration)
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard audio.duration > 0 else { return }
                            let x = min(max(value.location.x, 0), geo.size.width)
                            audio.seek(to: Double(x / geo.size.width) * audio.duration)
                        }
                )
            }
            .frame(height: 20)

            HStack {
                FitText(text: DateUtil.timeString(audio.currentTime), font: .system(size: 10),
                        color: Palette.textSub, monospaced: true)
                Spacer()
                FitText(text: audio.duration > 0 ? DateUtil.timeString(audio.duration) : "--:--",
                        font: .system(size: 10), color: Palette.textSub, monospaced: true)
            }
        }
    }

    // MARK: - 主控

    private var controls: some View {
        HStack(spacing: isPad ? 28 : 22) {
            Button { app.playPrevious() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Palette.text)
            }
            .buttonStyle(.plain)

            Button { audio.skip(seconds: -15) } label: {
                Image(systemName: "gobackward.15")
                    .font(.system(size: 23, weight: .regular))
                    .foregroundStyle(Palette.text)
            }
            .buttonStyle(.plain)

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
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 72, height: 72)
            }
            .buttonStyle(.plain)
            .shadow(color: Palette.primary.opacity(0.25), radius: 10, y: 4)

            Button { audio.skip(seconds: 15) } label: {
                Image(systemName: "goforward.15")
                    .font(.system(size: 23, weight: .regular))
                    .foregroundStyle(Palette.text)
            }
            .buttonStyle(.plain)

            Button { app.playNext() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Palette.text)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    // MARK: - 工具

    /// 复读按钮的三段状态：未开始 → 已标 A（A 亮主题色）→ A–B 生效（整块高亮）
    private var abTitle: String {
        if audio.bRatio != nil { return "A–B" }
        if audio.aRatio != nil { return "A" }
        return "A⇄B"
    }

    private var abCaption: String {
        if audio.bRatio != nil { return "复读中" }
        if audio.aRatio != nil { return "再点设 B" }
        return "复读"
    }

    private var tools: some View {
        HStack(spacing: 10) {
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
                toolCell(title: String(format: "%.1f×", audio.rate), caption: "倍速",
                         active: abs(audio.rate - 1) > 0.01)
            }

            Button { handleABTap() } label: {
                toolCell(title: abTitle, caption: abCaption,
                         active: audio.aRatio != nil, symbol: "repeat")
            }
            .buttonStyle(.plain)

            Button { showSleepTimer = true } label: {
                toolCell(title: "定时", caption: "到时暂停", active: false, symbol: "moon")
            }
            .buttonStyle(.plain)
        }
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

    private func toolCell(title: String, caption: String, active: Bool, symbol: String? = nil) -> some View {
        VStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? Palette.primary : Palette.text)
            }
            FitText(text: title, font: .system(size: 13, weight: .bold),
                    color: active ? Palette.primary : Palette.text, lines: 1, alignment: .center)
            FitText(text: caption, font: .system(size: 10), color: active ? Palette.primary : Palette.textSub,
                    lines: 1, alignment: .center)
        }
        .frame(maxWidth: .infinity, minHeight: symbol == nil ? 52 : 62)
        .background(active ? Palette.primaryLight : Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(active ? Palette.primary.opacity(0.55) : Palette.hairline, lineWidth: 1)
        )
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

    // MARK: - 播放列表

    private var queueSheet: some View {
        NavigationStack {
            List {
                ForEach(Array(queueTracks.enumerated()), id: \.element.id) { index, track in
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.textSub)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            FitText(text: track.title, font: .system(size: 13, weight: .medium), lines: 1)
                            FitText(text: track.album ?? "音频", font: .system(size: 10),
                                    color: Palette.textSub, lines: 1)
                        }
                        Spacer(minLength: 4)
                        if app.currentTrackID == track.id {
                            Image(systemName: "waveform")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Palette.primary)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        let ids = app.playQueue
                        let name = app.playQueueName
                        showQueue = false
                        Task {
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            await app.play(track: track, queue: ids, queueName: name)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("播放列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showQueue = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 睡眠定时

    private var sleepTimerSheet: some View {
        VStack(spacing: 14) {
            FitText(text: "睡眠定时", font: .system(size: 18, weight: .bold))
            FitText(text: "到时间后自动暂停", font: .system(size: 12), color: Palette.textSub)
            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                Button {
                    scheduleSleep(minutes: minutes)
                    showSleepTimer = false
                    app.toast("已设置 \(minutes) 分钟后暂停")
                } label: {
                    HStack {
                        Image(systemName: "moon").foregroundStyle(Palette.primary)
                        FitText(text: "\(minutes) 分钟", font: .system(size: 14, weight: .medium))
                        Spacer()
                    }
                    .padding(12)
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

    private func scheduleSleep(minutes: Int) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(minutes * 60) * 1_000_000_000)
            audio.onSleepTimerFired?()
        }
    }
}

// MARK: - 音波动效（参考网易云黑胶的音波）
//
// 用 `TimelineView(.animation)` 驱动：不额外开 Timer、退出页面自动停，
// 暂停时把 `paused` 置 true，波柱静止在当前高度，不空转耗电。

struct WaveBarsView: View {
    let isPlaying: Bool
    private let count = 19

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isPlaying)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 5) {
                ForEach(0..<count, id: \.self) { index in
                    bar(index: index, time: time)
                }
            }
            .frame(height: 120)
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
        let height = 14 + 78 * amp
        return Capsule()
            .fill(LinearGradient(colors: [Palette.primary, Palette.purple],
                                 startPoint: .bottom, endPoint: .top))
            .frame(width: 6, height: max(height, 8))
            .opacity(isPlaying ? 0.55 + 0.45 * amp : 0.45)
    }
}
