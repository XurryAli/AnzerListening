import SwiftUI
import SwiftData

/// 「我的」：只做两件事——看成就、进设置（家长控制）。
/// 计划和成绩都不再占 Tab，避免底部导航拥挤。
struct ProfileView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showStats = false
    @State private var showSettings = false

    private var isPad: Bool { sizeClass == .regular }
    private var streak: Int { app.listeningStreak }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    header
                    Button { showStats = true } label: {
                        entryCard(symbol: "chart.bar.fill",
                                  title: "成就",
                                  detail: "熏听时长 · 连续天数 · 最爱音频")
                    }
                    .buttonStyle(.plain)

                    Button { showSettings = true } label: {
                        entryCard(symbol: "shield.lefthalf.filled",
                                  title: "设置",
                                  detail: "家长控制 · 日历视图 · 下载管理")
                    }
                    .buttonStyle(.plain)

                    footer
                }
                .padding(.horizontal, isPad ? 24 : 16)
                .padding(.top, 6)
                .padding(.bottom, 20)
                .frame(maxWidth: Metrics.contentWidth(isPad: isPad))
                .frame(maxWidth: .infinity)
                // 滚动位置探针：放在 background 里，不占布局
                .background(ScrollOffsetProbe(tab: .settings))
            }
            .coordinateSpace(.named(ScrollOffsetProbe.space))
            .appBackdrop()
            .navigationBarHidden(true)
            .navigationDestination(isPresented: $showStats) { StatsView().environmentObject(app) }
            .navigationDestination(isPresented: $showSettings) { SettingsView().environmentObject(app) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Palette.primaryLight)
                Text("安").font(.system(size: 22, weight: .heavy)).foregroundStyle(Palette.primaryDark)
            }
            .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 3) {
                FitText(text: "安安", font: .system(size: 20, weight: .heavy), lines: 1)
                FitText(text: streak > 0 ? "已连续熏听 \(streak) 天" : "今天开始熏听吧",
                        font: .system(size: 11.5), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private func entryCard(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface)
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Palette.primary)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                FitText(text: title, font: .system(size: 15, weight: .bold), lines: 1)
                FitText(text: detail, font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Palette.textSub.opacity(0.7))
        }
        .padding(14)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 3)
    }

    private var footer: some View {
        VStack(spacing: 4) {
            FitText(text: "安泽听力宝", font: .system(size: 11, weight: .semibold),
                    color: Palette.textSub, lines: 1, alignment: .center)
            FitText(text: "只读取你网盘里的音频，不上传任何内容",
                    font: .system(size: 10), color: Palette.textSub.opacity(0.8),
                    lines: 1, alignment: .center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 18)
    }
}
