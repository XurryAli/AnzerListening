import SwiftUI
import SwiftData
import UIKit

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var settingsQuery: [Settings]
    @Query private var tracks: [Track]
    @State private var gatePassed = false
    @State private var answer = ""
    @State private var gateError = false
    /// 每次进入设置都重新抽一道题 —— 旧版是写死的 "7 + 8"，孩子看两次就记住答案了
    @State private var gateQuestion = GateQuestion.make()
    @State private var showPlanEdit = false
    @State private var showDownloads = false
    /// 键盘是否弹起：家长门要据此让位，别把「确认」挤到键盘/悬浮层后面
    @State private var keyboardUp = false

    private var settings: Settings? { settingsQuery.first }

    var body: some View {
            Group {
                if gatePassed || !(settings?.parentalGateEnabled ?? true) {
                    settingsPanel
                } else {
                    gateView
                }
            }
            .appBackdrop()
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            // 数字键盘没有回车键：给键盘上方加一个「完成」，
            // 家长填完答案可以直接收键盘，不会卡在键盘上找不到出口
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { hideKeyboard() }
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .navigationDestination(isPresented: $showPlanEdit) {
                PlanEditView().environmentObject(app)
            }
            .navigationDestination(isPresented: $showDownloads) { downloadSheet }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardUp = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardUp = false
            }
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }

    // MARK: 家长门
    //
    // 难度按「成年人心算 5～15 秒、小学生算不出来」调：
    // 两位数乘一位数 / 三位数进退位加减 / 两步混合运算，三选一随机。
    // 旧版写死 "7 + 8"，一年级都会，等于没有门。

    private var gateView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: keyboardUp ? 0 : 18) {
                Spacer(minLength: keyboardUp ? 4 : 24)

                // 键盘一弹起就把上面那组「锁 + 标题」收掉：
                // 手机上的可视高度只剩三百来点，留着它题目卡就必然被顶掉一半，
                // 「确认」按钮正是这样落到键盘/悬浮层下面的。
                if !keyboardUp {
                    ZStack {
                        Circle().fill(Palette.primaryLight)
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(Palette.primary)
                    }
                    .frame(width: 88, height: 88)

                    VStack(spacing: 6) {
                        FitText(text: "家长专属区域", font: .system(size: 22, weight: .heavy), lines: 1)
                        FitText(text: "算对这道题才能进入设置", font: .system(size: 13),
                                color: Palette.textSub, lines: 1)
                    }
                }

                // 题目 + 输入框做成一张卡，比原来散在页面上清楚
                VStack(spacing: 14) {
                    FitText(text: gateQuestion.text, font: .system(size: 26, weight: .heavy), lines: 2)
                        .multilineTextAlignment(.center)

                    TextField("填入答案", text: $answer)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .font(.system(size: 24, weight: .bold))
                        .frame(height: 54)
                        .background(Palette.appBg)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(gateError ? Color.red : Palette.line, lineWidth: 1.5)
                        )

                    if gateError {
                        FitText(text: "答案不对，已换一道新题", font: .system(size: 12),
                                color: .red, lines: 1)
                    }

                    Button {
                        submitGate()
                    } label: {
                        FitText(text: "确认", font: .system(size: 16, weight: .bold),
                                color: .white, lines: 1, alignment: .center)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(answer.isEmpty ? Palette.textSub : Palette.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(answer.isEmpty)

                    if !keyboardUp {
                        FitText(text: "此题为家长验证，孩子无法完成",
                                font: .system(size: 11), color: Palette.textSub, lines: 1)
                    }
                }
                .padding(20)
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: Color.black.opacity(0.05), radius: 10, x: 0, y: 3)

                Spacer(minLength: keyboardUp ? 4 : 24)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
            // 滚动探针：设置页也是「上滚收起悬浮层」的一员。
            // 漏了这一处，进设置后滚页面悬浮层纹丝不动（家长看到的那个问题）。
            .background(ScrollOffsetProbe(tab: .settings))
        }
        .coordinateSpace(.named(ScrollOffsetProbe.space))
        // 手指拖动即可收起键盘，不用去点空白处
        .scrollDismissesKeyboard(.interactively)
        .animation(.easeOut(duration: 0.2), value: keyboardUp)
    }

    private func submitGate() {
        let typed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed == String(gateQuestion.answer) {
            gatePassed = true
            app.parentalGatePassed = true
            answer = ""
            gateError = false
            // 先收键盘再切面板，避免切换动画和键盘收起互相拉扯
            hideKeyboard()
            return
        }
        gateError = true
        answer = ""
        // 答错就换题：防止孩子一遍遍试同一个题、或家长记下答案后孩子复用
        gateQuestion = GateQuestion.make()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: 设置面板
    private var settingsPanel: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                FitText(text: "家长控制", font: .system(size: 18, weight: .bold))
                FitText(text: "孩子看不到这一页", font: .system(size: 11), color: Palette.textSub)

                group {
                    stepRow(icon: "clock.badge.fill", title: "每日听力上限",
                            sub: "到点自动停止播放",
                            value: Binding(
                                get: { settings?.dailyLimitMinutes ?? 20 },
                                set: { settings?.dailyLimitMinutes = $0; try? context.save() }
                            ))
                    navRow(icon: "calendar.badge.clock", title: "熏听计划",
                           sub: app.allPlans().isEmpty ? "尚未创建" : "已创建 \(app.allPlans().count) 个计划",
                           color: Palette.primary) { showPlanEdit = true }
                    stepRow(icon: "moon.fill", title: "睡眠定时",
                            sub: "默认播放时长",
                            value: Binding(
                                get: { settings?.sleepTimerMinutes ?? 30 },
                                set: { settings?.sleepTimerMinutes = $0; try? context.save() }
                            ))
                }

                group {
                    calendarViewRow
                    todaySortRow
                }

                group {
                    cloudRow
                    navRow(icon: "externaldrive.fill", title: "下载管理",
                           sub: "已下载 \(downloadedCount) 个 · \(totalSize)",
                           color: Palette.mint) { showDownloads = true }
                    toggleRow(icon: "hand.raised.fill", title: "家长门",
                              sub: "设置入口需要算术题",
                              isOn: Binding(
                                get: { settings?.parentalGateEnabled ?? true },
                                set: { settings?.parentalGateEnabled = $0; try? context.save() }
                              ))
                    toggleRow(icon: "rectangle.on.rectangle.fill", title: "极简模式",
                              sub: "首页只留大播放键",
                              isOn: Binding(
                                get: { settings?.isSimpleMode ?? false },
                                set: { settings?.isSimpleMode = $0; try? context.save() }
                              ))
                    rateOptionsRow
                }

                if app.auth.isAuthorized {
                    PrimaryButton(title: "断开百度网盘", symbol: "link.badge.plus") {
                        app.auth.disconnect()
                        // 断开后必须清掉网盘目录缓存，否则资源页还会显示旧列表
                        app.netdisk.clearCachedLists()
                        app.toast("已断开百度网盘")
                    }
                    .foregroundStyle(.white)
                }
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
            // 同一个探针：设置面板上滚时，播放条 + Tab 栏一起收成一行
            .background(ScrollOffsetProbe(tab: .settings))
        }
        .coordinateSpace(.named(ScrollOffsetProbe.space))
        .scrollDismissesKeyboard(.interactively)
    }

    private func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func stepRow(icon: String, title: String, sub: String,
                         value: Binding<Int>) -> some View {
        HStack(spacing: 12) {
            IconSlot(symbol: icon, foreground: Palette.sky, background: Palette.skyLight)
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: title, font: .system(size: 13, weight: .bold), lines: 1)
                FitText(text: sub, font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 6)
            Stepper(value: value, in: 1...180) {
                FitText(text: "\(value.wrappedValue) 分钟", font: .system(size: 13, weight: .bold),
                        color: Palette.primary, monospaced: true)
            }
            .fixedSize()
        }
        .padding(14)
    }

    private func navRow(icon: String, title: String, sub: String,
                        color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconSlot(symbol: icon, foreground: color, background: Palette.surface)
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: title, font: .system(size: 13, weight: .bold), lines: 1)
                    FitText(text: sub, font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Palette.textSub)
            }
            .padding(14)
        }
        .buttonStyle(.plain)
    }

    private var cloudRow: some View {
        HStack(spacing: 12) {
            IconSlot(symbol: "icloud.fill", foreground: Palette.sky, background: Palette.skyLight)
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: "百度网盘", font: .system(size: 13, weight: .bold), lines: 1)
                FitText(text: app.auth.isAuthorized ? "安泽听力宝 · 已连接" : "未连接",
                        font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 6)
            Image(systemName: app.auth.isAuthorized ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(app.auth.isAuthorized ? Palette.mint : Palette.textSub)
        }
        .padding(14)
    }

    private func toggleRow(icon: String, title: String, sub: String,
                           isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            IconSlot(symbol: icon, foreground: Palette.purple, background: Palette.purpleLight)
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: title, font: .system(size: 13, weight: .bold), lines: 1)
                FitText(text: sub, font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: isOn).labelsHidden().tint(Palette.mint)
        }
        .padding(14)
    }

    private var calendarViewRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                IconSlot(symbol: "calendar", foreground: Palette.sun, background: Palette.sunLight)
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: "日历视图", font: .system(size: 13, weight: .bold), lines: 1)
                    FitText(text: "首页学习日历的展示方式", font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
            }
            SegmentedChips(items: CalendarViewMode.allCases,
                           title: { $0.displayName },
                           selection: Binding(
                            get: { settings?.calendarView ?? .week },
                            set: { settings?.calendarView = $0; try? context.save() }
                           ))
        }
        .padding(14)
    }

    private var todaySortRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                IconSlot(symbol: "arrow.up.arrow.down", foreground: Palette.purple, background: Palette.purpleLight)
                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: "今日计划排序", font: .system(size: 13, weight: .bold), lines: 1)
                    FitText(text: "首页今日任务里多个计划的排列顺序", font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
            }
            SegmentedChips(items: TodayPlanSort.allCases,
                           title: { $0.displayName },
                           selection: Binding(
                            get: { settings?.todayPlanSort ?? .time },
                            set: { settings?.todayPlanSort = $0; try? context.save() }
                           ))
        }
        .padding(14)
    }

    private var rateOptionsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            FitText(text: "可用倍速", font: .system(size: 13, weight: .bold))
            HStack(spacing: 6) {
                ForEach([0.6, 0.8, 1.0, 1.2, 1.5], id: \.self) { rate in
                    let enabled = (settings?.playbackRateOptions ?? []).contains(rate)
                    Button {
                        guard var options = settings?.playbackRateOptions else { return }
                        if enabled {
                            if options.count > 1 { options.removeAll { $0 == rate } }
                        } else {
                            options.append(rate)
                            options.sort()
                        }
                        settings?.playbackRateOptions = options
                        try? context.save()
                    } label: {
                        FitText(text: String(format: "%.1f×", rate),
                                font: .system(size: 12, weight: .bold),
                                color: enabled ? .white : Palette.textSub, lines: 1, alignment: .center)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(enabled ? Palette.primary : Palette.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
    }

    private var downloadedTracks: [Track] {
        tracks.filter { track in
            AudioCache.hasCached(fileName: track.localFileName)
        }
    }

    private var downloadSheet: some View {
            List {
                if downloadedTracks.isEmpty {
                    FitText(text: "还没有下载任何音频", font: .system(size: 13), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    ForEach(downloadedTracks) { track in
                        HStack(spacing: 10) {
                            Image(systemName: "music.note").foregroundStyle(Palette.mintDark)
                            VStack(alignment: .leading, spacing: 2) {
                                FitText(text: track.title, font: .system(size: 13, weight: .semibold), lines: 1)
                                FitText(text: String(format: "%.1f MB", Double(NetdiskService.fileSizeOnDisk(fileName: track.localFileName ?? "")) / 1024 / 1024),
                                        font: .system(size: 11), color: Palette.textSub)
                            }
                            Spacer(minLength: 4)
                            Button { app.deleteDownload(track) } label: {
                                Image(systemName: "trash").foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets where index < downloadedTracks.count {
                            app.deleteDownload(downloadedTracks[index])
                        }
                    }
                }
            }
            .navigationTitle("下载管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { showDownloads = false } }
            }
        .presentationDetents([.medium, .large])
    }

    private var downloadedCount: Int { tracks.filter { $0.isDownloaded }.count }
    private var totalSize: String {
        let bytes = tracks.compactMap { $0.localFileName }
            .reduce(Int64(0)) { $0 + NetdiskService.fileSizeOnDisk(fileName: $1) }
        return bytes > 1024 * 1024
            ? String(format: "%.0f MB", Double(bytes) / 1024 / 1024)
            : "\(bytes / 1024) KB"
    }
}

// MARK: - 家长门题目

/// 家长验证题：随机生成、每次进入都不同。
///
/// 三种题型都刻意避开「一年级能算」的范围：
/// 1. 两位数 × 一位数（含进位）—— 例如 37 × 8
/// 2. 三位数进退位加减         —— 例如 462 + 379 / 803 - 268
/// 3. 两步混合（先乘后加减）    —— 例如 24 × 6 - 37
struct GateQuestion {
    let text: String
    let answer: Int

    static func make() -> GateQuestion {
        switch Int.random(in: 0..<3) {
        case 0:
            let a = Int.random(in: 13...49)
            let b = Int.random(in: 4...9)
            return GateQuestion(text: "\(a) × \(b) = ?", answer: a * b)
        case 1:
            if Bool.random() {
                let a = Int.random(in: 236...899)
                let b = Int.random(in: 137...699)
                return GateQuestion(text: "\(a) + \(b) = ?", answer: a + b)
            } else {
                let a = Int.random(in: 512...987)
                let b = Int.random(in: 137...499)
                return GateQuestion(text: "\(a) − \(b) = ?", answer: a - b)
            }
        default:
            let a = Int.random(in: 12...29)
            let b = Int.random(in: 4...9)
            let c = Int.random(in: 17...89)
            if Bool.random() {
                return GateQuestion(text: "\(a) × \(b) − \(c) = ?", answer: a * b - c)
            } else {
                return GateQuestion(text: "\(a) × \(b) + \(c) = ?", answer: a * b + c)
            }
        }
    }
}
