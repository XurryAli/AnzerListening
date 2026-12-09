import SwiftUI
import SwiftData

struct PlayerView: View {
    @EnvironmentObject var app: AppState
    /// 直接观察播放器：进度、状态、缓冲都会实时刷新
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query private var settingsQuery: [Settings]
    @State private var seekLocked = true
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

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Palette.appBg.ignoresSafeArea()
                VStack(spacing: isPad ? 16 : 12) {
                    header
                    cover
                    titleBlock
                    if !audio.isLoading && audio.duration == 0 {
                        failedBanner
                    }
                    planStrip
                    seekBar
                    controls
                    tools
                    if audio.isABLooping { abBar }
                    Spacer(minLength: 8)
                    hint
                }
                .padding(.horizontal, isPad ? 40 : 22)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: isPad ? 620 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .sheet(isPresented: $showSleepTimer) { sleepTimerSheet }
            .sheet(isPresented: $showQueue) { queueSheet }
        }
    }

    private var planStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "list.bullet.rectangle").font(.system(size: 12, weight: .bold))
            FitText(text: app.playQueueName.isEmpty ? "当前播放" : app.playQueueName,
                    font: .system(size: 12, weight: .bold), lines: 1)
            Spacer(minLength: 6)
            FitText(text: "第 \(queueIndex) / \(queueCount) 首",
                    font: .system(size: 11, weight: .semibold), color: Palette.primary, monospaced: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                BareIcon(symbol: "chevron.down", size: 20)
                    .frame(width: 40, height: 40)
                    .background(Palette.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            Spacer()
            FitText(text: "正在播放", font: .system(size: 13, weight: .bold))
            Spacer()
            Button { showQueue = true } label: {
                BareIcon(symbol: "list.bullet", size: 18)
                    .frame(width: 40, height: 40)
                    .background(Palette.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            Button { showSleepTimer = true } label: {
                BareIcon(symbol: "moon", size: 18)
                    .frame(width: 40, height: 40)
                    .background(Palette.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
        }
    }

    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: "A8E6CF"), Color(hex: "FFD3B6"), Color(hex: "FFAAA5")],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if audio.isLoading {
                VStack(spacing: 12) {
                    ProgressView().scaleEffect(1.3).tint(Palette.primaryDark)
                    FitText(text: "正在连接音频…", font: .system(size: 13, weight: .semibold),
                            color: Palette.primaryDark, lines: 1, alignment: .center)
                    FitText(text: "首次播放会在线上边下边播，稍等几秒", font: .system(size: 11),
                            color: Palette.primaryDark.opacity(0.75), lines: 2, alignment: .center)
                }
            } else {
                Text("🎧").font(.system(size: 72))
            }
        }
        .frame(height: isPad ? 200 : 180)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .shadow(color: Color.black.opacity(0.07), radius: 12, x: 0, y: 5)
    }

    private var failedBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12))
                .foregroundStyle(Color.orange)
            FitText(text: audio.errorMessage.isEmpty ? "音频还没准备好" : audio.errorMessage,
                    font: .system(size: 11), color: Palette.textSub, lines: 2)
            Spacer(minLength: 4)
            Button {
                guard let id = app.currentTrackID else { return }
                Task { await app.play(trackID: id, queue: app.playQueue, queueName: app.playQueueName) }
            } label: {
                FitText(text: "重试", font: .system(size: 11, weight: .bold), color: .white, lines: 1)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Palette.primary)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Palette.primaryLight)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var titleBlock: some View {
        VStack(spacing: 3) {
            FitText(text: audio.currentTrackTitle.isEmpty ? "—" : audio.currentTrackTitle,
                    font: .system(size: 20, weight: .heavy), lines: 2, alignment: .center)
            FitText(text: queueCount > 0
                    ? "第 \(queueIndex) / \(queueCount) 首 · 倍速 \(String(format: "%.1f", audio.rate))× · 变速不变调"
                    : "倍速 \(String(format: "%.1f", audio.rate))× · 变速不变调",
                    font: .system(size: 12), color: Palette.textSub, lines: 1, alignment: .center)
        }
    }

    private var seekBar: some View {
        VStack(spacing: 6) {
            GeometryReader { g in
                let ratio = audio.duration > 0 ? CGFloat(audio.currentTime / audio.duration) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.line).frame(height: 14)
                    Capsule().fill(Palette.primary).frame(width: g.size.width * ratio, height: 14)
                    Circle().fill(.white)
                        .frame(width: 22, height: 22)
                        .overlay(Circle().stroke(Palette.primary, lineWidth: 4))
                        .offset(x: g.size.width * ratio - 11)
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard !seekLocked, audio.duration > 0 else { return }
                    let r = Double(location.x / g.size.width)
                    audio.seek(to: r * audio.duration)
                }
            }
            .frame(height: 22)
            HStack {
                FitText(text: DateUtil.timeString(audio.currentTime), font: .system(size: 11),
                        color: Palette.textSub, monospaced: true)
                Spacer()
                FitText(text: DateUtil.timeString(audio.duration), font: .system(size: 11),
                        color: Palette.textSub, monospaced: true)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { app.playPrevious() } label: {
                BareIcon(symbol: "backward.fill", size: 20)
            }
            .accessibilityLabel("上一首")
            Button { audio.skip(seconds: -15) } label: {
                BareIcon(symbol: "gobackward.15", size: 24)
            }
            Button { audio.toggle() } label: {
                ZStack {
                    Circle().fill(Palette.primary)
                    Image(systemName: audio.status == .playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: Metrics.playerPlay, height: Metrics.playerPlay)
            .fixedSize()
            .buttonStyle(.plain)
            .accessibilityLabel(audio.status == .playing ? "暂停" : "播放")
            Button { audio.skip(seconds: 15) } label: {
                BareIcon(symbol: "goforward.15", size: 24)
            }
            Button { app.playNext() } label: {
                BareIcon(symbol: "forward.fill", size: 20)
            }
            .accessibilityLabel("下一首")
        }
    }

    private var tools: some View {
        HStack(spacing: 10) {
            // 倍速
            Menu {
                ForEach(rates, id: \.self) { r in
                    Button {
                        audio.setRate(Float(r))
                    } label: {
                        HStack {
                            Text(String(format: "%.1f×", r))
                            if abs(Double(audio.rate) - r) < 0.01 {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                VStack(spacing: 2) {
                    FitText(text: String(format: "%.1f×", audio.rate),
                            font: .system(size: 15, weight: .heavy), lines: 1)
                    FitText(text: "倍速", font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            // AB 复读
            Button {
                if audio.aRatio == nil { audio.setA() }
                else if audio.bRatio == nil { audio.setB() }
                else { audio.clearAB() }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "repeat").font(.system(size: 15, weight: .bold))
                    FitText(text: audio.isABLooping ? "复读中" : "A⇄B 复读",
                            font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(audio.isABLooping ? Palette.mintLight : Palette.surface)
                .foregroundStyle(audio.isABLooping ? Palette.mintDark : Palette.text)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            // 定时
            Button { showSleepTimer = true } label: {
                VStack(spacing: 2) {
                    Image(systemName: "moon").font(.system(size: 15, weight: .bold))
                    FitText(text: "定时", font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }

    private var abBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "repeat.circle.fill").font(.system(size: 14))
            FitText(text: "复读中 · \(DateUtil.timeString((audio.aRatio ?? 0) * audio.duration)) → \(DateUtil.timeString((audio.bRatio ?? 1) * audio.duration))",
                    font: .system(size: 12, weight: .bold), lines: 1, minScale: 0.85, monospaced: true)
            Spacer(minLength: 4)
            Button("设 A") { audio.setA() }.font(.system(size: 11, weight: .bold))
            Button("设 B") { audio.setB() }.font(.system(size: 11, weight: .bold))
            Button("清除") { audio.clearAB() }.font(.system(size: 11, weight: .bold))
        }
        .foregroundStyle(Palette.mintDark)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Palette.mintLight)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var hint: some View {
        Button {
            seekLocked.toggle()
            app.toast(seekLocked ? "进度条已锁定" : "进度条已解锁，可以拖动了")
        } label: {
            HStack(spacing: 5) {
                Image(systemName: seekLocked ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 10))
                FitText(text: seekLocked ? "轻点进度条跳转 · 长按解锁拖动" : "进度条已解锁 · 点按跳转",
                        font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                ForEach(Array(queueTracks.enumerated()), id: \.element.id) { index, track in
                    HStack(spacing: 10) {
                        Text("\(index + 1)").font(.system(size: 12, weight: .heavy)).foregroundStyle(Palette.textSub)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            FitText(text: track.title, font: .system(size: 13, weight: .semibold), lines: 1)
                            FitText(text: track.album ?? "音频", font: .system(size: 11), color: Palette.textSub)
                        }
                        Spacer(minLength: 4)
                        if app.currentTrackID == track.id {
                            StateTag(kind: .done)
                        }
                        Button {
                            Task { await app.play(track: track, queue: app.playQueue, queueName: app.playQueueName) }
                        } label: {
                            Image(systemName: "play.circle.fill").font(.system(size: 22)).foregroundStyle(Palette.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("当前队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showQueue = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: 睡眠定时
    private var sleepTimerSheet: some View {
        VStack(spacing: 16) {
            FitText(text: "睡眠定时", font: .system(size: 20, weight: .heavy))
            FitText(text: "到时间后自动暂停，不会自动开始播放", font: .system(size: 13), color: Palette.textSub)
            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                Button {
                    scheduleSleep(minutes: minutes)
                    showSleepTimer = false
                    app.toast("已设置 \(minutes) 分钟后暂停")
                } label: {
                    HStack {
                        Image(systemName: "moon.fill").foregroundStyle(Palette.purple)
                        FitText(text: "\(minutes) 分钟", font: .system(size: 15, weight: .semibold))
                        Spacer()
                    }
                    .padding(14).background(Palette.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Button("取消定时") {
                showSleepTimer = false
                app.toast("已取消定时")
            }
            .foregroundStyle(Palette.textSub)
            Spacer()
        }
        .padding(22)
        .presentationDetents([.medium])
    }

    private func scheduleSleep(minutes: Int) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(minutes * 60) * 1_000_000_000)
            audio.onSleepTimerFired?()
        }
    }
}
