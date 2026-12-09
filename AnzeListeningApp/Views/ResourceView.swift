import SwiftUI
import SwiftData

struct ResourceView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Query private var tracks: [Track]
    @State private var path: [String] = []          // 当前目录层级（相对 root）
    @State private var files: [NetdiskFile] = []
    @State private var isLoading = false
    @State private var downloadingID: String?
    @State private var showAuth = false

    private var currentPath: String {
        BaiduConfig.rootPath + (path.isEmpty ? "" : "/" + path.joined(separator: "/"))
    }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    FitText(text: "资源库", font: .system(size: 24, weight: .heavy))
                    FitText(text: "从你的百度网盘里选内容", font: .system(size: 12), color: Palette.textSub)
                    cloudStatus
                    if !path.isEmpty { backButton }
                    if isLoading {
                        ProgressView("加载中…").frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        folderList
                        trackList
                    }
                }
                .padding(20)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.appBg.ignoresSafeArea())
            .navigationBarHidden(true)
            .task { await load() }
            .sheet(isPresented: $showAuth) { authSheet }
        }
    }

    private var cloudStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: "icloud.fill").font(.system(size: 14))
            FitText(text: app.auth.isAuthorized ? "百度网盘已连接" : "未连接百度网盘",
                    font: .system(size: 12, weight: .semibold))
            Spacer(minLength: 6)
            Circle().fill(app.auth.isAuthorized ? Palette.mint : Palette.textSub)
                .frame(width: 8, height: 8)
        }
        .padding(11)
        .background(app.auth.isAuthorized ? Palette.skyLight : Palette.line)
        .foregroundStyle(app.auth.isAuthorized ? Color(hex: "2E6E9E") : Palette.textSub)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { if !app.auth.isAuthorized { showAuth = true } }
    }

    private var backButton: some View {
        Button {
            path.removeLast()
            Task { await load() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold))
                FitText(text: "返回上级", font: .system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Palette.primary)
        }
        .buttonStyle(.plain)
    }

    private var folderList: some View {
        ForEach(files.filter { $0.isDir }) { file in
            Button {
                path.append(file.name)
                Task { await load() }
            } label: {
                HStack(spacing: 12) {
                    IconSlot(symbol: "folder.fill", foreground: Palette.sun, background: Palette.sunLight, size: 20, slot: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        FitText(text: file.name, font: .system(size: 14, weight: .bold), lines: 1)
                        FitText(text: "文件夹", font: .system(size: 11), color: Palette.textSub)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Palette.textSub)
                }
                .padding(13)
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var trackList: some View {
        let audioFiles = files.filter { !$0.isDir }
        return Group {
            if !audioFiles.isEmpty {
                FitText(text: "本文件夹 · \(audioFiles.count) 首",
                        font: .system(size: 13, weight: .bold), color: Palette.textSub)
                    .padding(.top, 4)
            }
            ForEach(audioFiles) { file in
                trackRow(file)
            }
        }
    }

    private func trackRow(_ file: NetdiskFile) -> some View {
        let local = tracks.first(where: { $0.remotePath == file.path })
        let downloaded = local?.isDownloaded ?? false
        return HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.mintLight)
                Text("🎵").font(.system(size: 18))
            }
            .frame(width: 42, height: 42).fixedSize()

            VStack(alignment: .leading, spacing: 3) {
                FitText(text: file.name, font: .system(size: 13, weight: .bold), lines: 1)
                FitText(text: formatSize(file.size) + (downloaded ? " · 已下载" : ""),
                        font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)

            if downloadingID == file.id {
                ProgressView().frame(width: 30, height: 30)
            } else if downloaded, let track = local {
                Button { app.play(track: track) } label: {
                    Image(systemName: "play.circle.fill").font(.system(size: 26)).foregroundStyle(Palette.primary)
                }
                .buttonStyle(.plain)
            } else {
                Button { Task { await download(file) } } label: {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 26)).foregroundStyle(Palette.mint)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var authSheet: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer()
                BareIcon(symbol: "icloud.and.arrow.up", size: 48, color: Palette.primary)
                FitText(text: "连接百度网盘", font: .system(size: 22, weight: .heavy))
                FitText(text: "只读取 /apps/安泽听力宝/ 目录下的音频", font: .system(size: 13), color: Palette.textSub, alignment: .center)
                PrimaryButton(title: "连接百度网盘", symbol: "link") {
                    Task {
                        do {
                            let anchor: UIWindow = {
                                for scene in UIApplication.shared.connectedScenes {
                                    if let ws = scene as? UIWindowScene, let w = ws.keyWindow { return w }
                                }
                                return UIWindow()
                            }()
                            try await app.auth.authorize(presentationAnchor: anchor)
                            await load()
                            showAuth = false
                        } catch {
                            app.toast("授权失败：\(error.localizedDescription)")
                        }
                    }
                }
                if !app.auth.message.isEmpty {
                    FitText(text: app.auth.message, font: .system(size: 12), color: Palette.textSub)
                }
                Spacer()
            }
            .padding(24)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { showAuth = false } }
            }
        }
        .presentationDetents([.medium])
    }

    private func load() async {
        guard app.auth.isAuthorized else { return }
        isLoading = true
        do {
            files = try await app.netdisk.list(path: currentPath)
        } catch {
            app.toast(error.localizedDescription)
        }
        isLoading = false
    }

    private func download(_ file: NetdiskFile) async {
        downloadingID = file.id
        do {
            let localName = try await app.netdisk.downloadToLocal(file: file)
            let existing = tracks.first(where: { $0.remotePath == file.path })
            let track = existing ?? Track(title: file.name, remotePath: file.path, album: path.last)
            track.localFileName = localName
            track.fileSize = file.size
            if existing == nil { context.insert(track) }
            try? context.save()
            app.toast("已下载：\(file.name)")
        } catch {
            app.toast("下载失败：\(error.localizedDescription)")
        }
        downloadingID = nil
    }

    private func formatSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }
}
