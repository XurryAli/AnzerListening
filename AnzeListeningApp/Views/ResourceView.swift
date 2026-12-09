import SwiftUI
import SwiftData

struct ResourceView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Query private var tracks: [Track]

    @State private var path: [String] = []
    @State private var files: [NetdiskFile] = []
    @State private var isLoading = false
    @State private var downloadingID: String?
    @State private var showAuth = false
    @State private var multiSelect = false
    @State private var selection: Set<String> = []

    private var currentPath: String {
        BaiduConfig.rootPath + (path.isEmpty ? "" : "/" + path.joined(separator: "/"))
    }

    private var audioFiles: [NetdiskFile] { files.filter { !$0.isDir } }
    private var folderFiles: [NetdiskFile] { files.filter { $0.isDir } }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    FitText(text: "资源库", font: .system(size: 24, weight: .heavy))
                    FitText(text: "从你的百度网盘里选内容", font: .system(size: 12), color: Palette.textSub)
                    cloudStatus
                    toolbar
                    if !path.isEmpty { backButton }
                    if isLoading {
                        ProgressView("加载中…").frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        folderList
                        trackList
                    }
                    if multiSelect { batchBar }
                }
                .padding(20)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await load() }
            .background(Palette.appBg.ignoresSafeArea())
            .navigationBarHidden(true)
            .task { await load() }
            .sheet(isPresented: $showAuth) { authSheet }
        }
    }

    // MARK: - 顶部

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

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button {
                Task { await load() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .bold))
                    FitText(text: "刷新", font: .system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Palette.sky)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Palette.surface)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                multiSelect.toggle()
                selection.removeAll()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: multiSelect ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 12, weight: .bold))
                    FitText(text: multiSelect ? "完成" : "多选", font: .system(size: 12, weight: .semibold))
                }
                .foregroundStyle(multiSelect ? Palette.primary : Palette.textSub)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(multiSelect ? Palette.primaryLight : Palette.surface)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
        }
    }

    private var backButton: some View {
        Button {
            path.removeLast()
            selection.removeAll()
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

    // MARK: - 列表

    private var folderList: some View {
        ForEach(folderFiles) { file in
            Button {
                path.append(file.name)
                selection.removeAll()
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
        Group {
            if !audioFiles.isEmpty {
                FitText(text: "本文件夹 · \(audioFiles.count) 首",
                        font: .system(size: 13, weight: .bold), color: Palette.textSub)
                    .padding(.top, 4)
            }
            ForEach(audioFiles) { file in
                if multiSelect { selectionRow(file) } else { audioRow(file) }
            }
        }
    }

    private func selectionRow(_ file: NetdiskFile) -> some View {
        let chosen = selection.contains(file.id)
        return Button {
            if chosen { selection.remove(file.id) } else { selection.insert(file.id) }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(chosen ? Palette.primary : Palette.textSub)
                musicIcon
                VStack(alignment: .leading, spacing: 3) {
                    FitText(text: file.name, font: .system(size: 13, weight: .bold), lines: 1)
                    FitText(text: formatSize(file.size), font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 4)
            }
            .padding(11)
            .background(chosen ? Palette.primaryLight : Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func audioRow(_ file: NetdiskFile) -> some View {
        let local = tracks.first(where: { $0.remotePath == file.path })
        let downloaded = local?.isDownloaded ?? false
        return HStack(spacing: 11) {
            musicIcon
            VStack(alignment: .leading, spacing: 3) {
                FitText(text: file.name, font: .system(size: 13, weight: .bold), lines: 1)
                FitText(text: formatSize(file.size) + (downloaded ? " · 已下载" : " · 在线可播"),
                        font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)

            if downloadingID == file.id {
                ProgressView().frame(width: 30, height: 30)
            } else {
                Button { addToToday([file]) } label: {
                    Image(systemName: "plus.circle.fill").font(.system(size: 25))
                        .foregroundStyle(Palette.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("加入今日听单")

                Menu {
                    Button {
                        Task { await play(file) }
                    } label: {
                        Label(downloaded ? "播放本地" : "在线播放", systemImage: "play.circle")
                    }
                    Button {
                        addToToday([file])
                    } label: {
                        Label("加入今日听单", systemImage: "music.note.list")
                    }
                    Button {
                        addToPlan([file])
                    } label: {
                        Label("加入熏听计划", systemImage: "calendar.badge.plus")
                    }
                    if !downloaded {
                        Button {
                            Task { await download([file]) }
                        } label: {
                            Label("下载到本地", systemImage: "arrow.down.circle")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle.fill").font(.system(size: 24))
                        .foregroundStyle(Palette.textSub)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { Task { await play(file) } }
    }

    private var musicIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.mintLight)
            Image(systemName: "music.note").font(.system(size: 16, weight: .bold))
                .foregroundStyle(Palette.mintDark)
        }
        .frame(width: 42, height: 42).fixedSize()
    }

    // MARK: - 批量操作

    private var batchBar: some View {
        VStack(spacing: 10) {
            FitText(text: "已选 \(selection.count) 首", font: .system(size: 12, weight: .bold), color: Palette.textSub)
            HStack(spacing: 8) {
                batchButton(title: "加入听单", symbol: "music.note.list", color: Palette.primary) {
                    addToToday(selectedFiles())
                }
                batchButton(title: "加入计划", symbol: "calendar.badge.plus", color: Palette.purple) {
                    addToPlan(selectedFiles())
                }
                batchButton(title: "下载", symbol: "arrow.down.circle", color: Palette.mint) {
                    Task { await download(selectedFiles()) }
                }
            }
        }
        .padding(14)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func batchButton(title: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 16, weight: .bold))
                FitText(text: title, font: .system(size: 11, weight: .semibold), lines: 1)
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(color.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func selectedFiles() -> [NetdiskFile] { audioFiles.filter { selection.contains($0.id) } }

    // MARK: - 操作

    private func load() async {
        guard app.auth.isAuthorized else { return }
        isLoading = true
        do {
            files = try await app.netdisk.list(path: currentPath)
        } catch {
            let cached = app.netdisk.cachedList(for: currentPath)
            if !cached.isEmpty {
                files = cached
                app.toast("已显示缓存列表")
            } else {
                app.toast(error.localizedDescription)
            }
        }
        isLoading = false
    }

    private func play(_ file: NetdiskFile) async {
        let track = app.track(for: file)
        await app.play(track: track)
    }

    private func addToToday(_ items: [NetdiskFile]) {
        guard !items.isEmpty else { app.toast("请先勾选音频"); return }
        app.addToToday(trackIDs: items.map { app.track(for: $0).id })
        selection.removeAll()
    }

    private func addToPlan(_ items: [NetdiskFile]) {
        guard !items.isEmpty else { app.toast("请先勾选音频"); return }
        app.addToPlan(trackIDs: items.map { app.track(for: $0).id })
        selection.removeAll()
        multiSelect = false
    }

    private func download(_ items: [NetdiskFile]) async {
        guard !items.isEmpty else { app.toast("请先勾选音频"); return }
        for file in items {
            downloadingID = file.id
            do {
                let localName = try await app.netdisk.downloadToLocal(file: file)
                let track = app.track(for: file)
                track.localFileName = localName
                track.fileSize = file.size
                try? context.save()
                app.toast("已下载：\(file.name)")
            } catch {
                app.toast("下载失败：\(error.localizedDescription)")
            }
        }
        downloadingID = nil
        selection.removeAll()
    }

    private func formatSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }

    // MARK: - 授权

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
}
