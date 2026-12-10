import SwiftUI
import SwiftData
import PhotosUI

/// 「我的」：看成就、进设置（家长控制）。
/// 计划和成绩都不再占 Tab，避免底部导航拥挤。
struct ProfileView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showStats = false
    @State private var showSettings = false
    @State private var photoItem: PhotosPickerItem?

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
            }
            .appBackdrop()
            .navigationBarHidden(true)
            .navigationDestination(isPresented: $showStats) { StatsView().environmentObject(app) }
            .navigationDestination(isPresented: $showSettings) { SettingsView().environmentObject(app) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            avatarPicker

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

    // MARK: - 头像（点头像换图）
    //
    // 用的系统 PhotosPicker：它跑在独立进程里，**不需要相册权限**，
    // 也就不用在 Info.plist 里加 NSPhotoLibraryUsageDescription，
    // 家长看到"这个 App 要访问相册"那种弹窗的概率为零。
    //
    // 头像和首页是同一份数据（AvatarStore），换完首页立刻跟着变。

    private var avatarPicker: some View {
        PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
            AvatarView(store: .shared, size: 56)
                .overlay(alignment: .bottomTrailing) {
                    ZStack {
                        Circle().fill(Palette.primary)
                        Image(systemName: "camera.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 20, height: 20)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.6))
                    .shadow(color: Palette.shadow.opacity(0.16), radius: 3, x: 0, y: 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更换头像")
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { @MainActor in
                if let data = try? await item.loadTransferable(type: Data.self),
                   AvatarStore.shared.setImage(data: data) {
                    app.toast("头像已更新")
                } else {
                    app.toast("这张图片读不出来，换一张试试")
                }
                photoItem = nil
            }
        }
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
