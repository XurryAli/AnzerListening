import SwiftUI
import SwiftData

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Query private var settingsQuery: [Settings]
    @Query private var tracks: [Track]
    @State private var gatePassed = false
    @State private var answer = ""
    @State private var gateError = false
    @State private var showPlanEdit = false

    private var settings: Settings? { settingsQuery.first }

    var body: some View {
        Group {
            if gatePassed || !(settings?.parentalGateEnabled ?? true) {
                settingsPanel
            } else {
                gateView
            }
        }
        .background(Palette.appBg.ignoresSafeArea())
        .sheet(isPresented: $showPlanEdit) {
            PlanEditView().environmentObject(app)
        }
    }

    // MARK: 家长门
    private var gateView: some View {
        VStack(spacing: 20) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Palette.purpleLight)
                Image(systemName: "lock.fill").font(.system(size: 40)).foregroundStyle(Palette.purple)
            }
            .frame(width: 88, height: 88)
            FitText(text: "家长专属区域", font: .system(size: 19, weight: .heavy))
            FitText(text: "请家长回答下面的问题", font: .system(size: 13), color: Palette.textSub)

            HStack(spacing: 12) {
                FitText(text: "7 + 8 = ?", font: .system(size: 24, weight: .heavy))
                TextField("?", text: $answer)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .font(.system(size: 24, weight: .heavy))
                    .frame(width: 100)
                    .padding(10)
                    .background(Palette.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(gateError ? Color.red : Palette.line, lineWidth: 2))
            }

            Button {
                if answer == (settings?.gateAnswer ?? "15") {
                    gatePassed = true
                } else {
                    gateError = true
                    answer = ""
                }
            } label: {
                FitText(text: "确认", font: .system(size: 15, weight: .bold), color: .white,
                        alignment: .center)
                    .frame(width: 180, minHeight: 48)
                    .background(Palette.purple)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            Spacer()
        }
        .padding(24)
    }

    // MARK: 设置面板
    private var settingsPanel: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                FitText(text: "家长设置", font: .system(size: 24, weight: .heavy))
                FitText(text: "孩子看不到这一页", font: .system(size: 12), color: Palette.textSub)

                group {
                    stepRow(icon: "clock.badge.fill", title: "每日听力上限",
                            sub: "到点自动停止播放",
                            value: Binding(
                                get: { settings?.dailyLimitMinutes ?? 20 },
                                set: { settings?.dailyLimitMinutes = $0; try? context.save() }
                            ))
                    navRow(icon: "calendar.badge.clock", title: "熏听计划",
                           sub: app.activePlan.map { "\($0.name) · \($0.mode.displayName)" } ?? "尚未创建",
                           color: Palette.primary) { showPlanEdit = true }
                    stepRow(icon: "moon.fill", title: "睡眠定时",
                            sub: "默认播放时长",
                            value: Binding(
                                get: { settings?.sleepTimerMinutes ?? 30 },
                                set: { settings?.sleepTimerMinutes = $0; try? context.save() }
                            ))
                }

                group {
                    cloudRow
                    navRow(icon: "externaldrive.fill", title: "下载管理",
                           sub: "已下载 \(downloadedCount) 个 · \(totalSize)",
                           color: Palette.mint) { }
                    toggleRow(icon: "hand.raised.fill", title: "家长门",
                              sub: "设置入口需要算术题",
                              isOn: Binding(
                                get: { settings?.parentalGateEnabled ?? true },
                                set: { settings?.parentalGateEnabled = $0; try? context.save() }
                              ))
                }

                if app.auth.isAuthorized {
                    PrimaryButton(title: "断开百度网盘", symbol: "link.badge.plus") {
                        app.auth.disconnect()
                        app.toast("已断开")
                    }
                    .foregroundStyle(.white)
                }
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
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

    private var downloadedCount: Int { tracks.filter { $0.isDownloaded }.count }
    private var totalSize: String {
        let bytes = tracks.compactMap { $0.localFileName }
            .reduce(Int64(0)) { $0 + NetdiskService.fileSizeOnDisk(fileName: $1) }
        return bytes > 1024 * 1024
            ? String(format: "%.0f MB", Double(bytes) / 1024 / 1024)
            : "\(bytes / 1024) KB"
    }
}
