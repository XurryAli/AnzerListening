import SwiftUI
import SwiftData

struct ResourceView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Query private var tracks: [Track]
    @Query private var playlists: [Playlist]
    @Query private var plans: [Plan]

    @State private var path: [String] = []
    @State private var files: [NetdiskFile] = []
    @State private var isLoading = false
    @State private var downloadingID: String?
    @State private var showAuth = false
    @State private var multiSelect = false
    @State private var selection: Set<String> = []

    // 加入听单 / 计划
    @State private var showAddToPlaylist = false
    @State private var showAddToPlan = false
    @State private var targetPlaylistID: UUID?
    @State private var targetPlanID: UUID?
    @State private var newTargetName = ""
    @State private var showNewTarget = false
    @State private var pendingTargetKind: TargetKind = .playlist
    @State private var showDownloads = false

    enum TargetKind { case playlist, plan }

    private var currentPath: String {
        BaiduConfig.rootPath + (path.isEmpty ? "" : "/" + path.joined(separator: "/"))
    }

    private var audioFiles: [NetdiskFile] { files.filter { !$0.isDir } }
    private var folderFiles: [NetdiskFile] { files.filter { $0.isDir } }
    private var selectedFiles: [NetdiskFile] { audioFiles.filter { selection.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    FitText(text: "资源库", font: .system(size: 24, weight: .heavy))
                    FitText(text: "从你的百度网盘里选内容", font: .system(size: 12), color: Palette.textSub)
                    cloudStatus

                    // 操作入口：紧贴「百度网盘已链接」提示下方
                    if multiSelect {
                        batchActions
                    }

                    toolbar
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
                .padding(.bottom, 20)
            }
            .refreshable { await load() }
            .background(Palette.appBg.ignoresSafeArea())
            .navigationBarHidden(true)
            .simultaneousGesture(
                // 文件夹层支持左滑返回上一级
                DragGesture(minimumDistance: 24).onEnded { value in
                    guard !path.isEmpty,
                          value.startLocation.x < 32,
                          value.translation.width > 90 else { return }
                    path.removeLast()
                    Task { await load() }
                }
            )
            .task { await load() }
            .sheet(isPresented: $showAuth) { authSheet }
            .sheet(isPresented: $showAddToPlaylist) { addToPlaylistSheet }
            .sheet(isPresented: $showAddToPlan) { addToPlanSheet }
            .sheet(isPresented: $showNewTarget) { newTargetSheet }
            .sheet(isPresented: $showDownloads) { DownloadListView().environmentObject(app) }
        }
    }

    // MARK: - 网盘状态
    private var cloudStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: "icloud.fill").font(.system(size: 14))
            FitText(text: app.auth.isAuthorized ? "百度网盘已链接" : "未连接百度网盘",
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

    // MARK: - 多选操作入口（置于网盘提示下方）
    private var batchActions: some View {
        VStack(spacing: 8) {
            FitText(text: "已选 \(selection.count) 首", font: .system(size: 12, weight: .bold), color: Palette.textSub)
            HStack(spacing: 8) {
                batchButton(title: "加入听单", symbol: "music.note.list", color: Palette.sky) {
                    guard !selectedFiles.isEmpty else { app.toast("请先长按选择音频"); return }
                    showAddToPlaylist = true
                }
                batchButton(title: "加入计划", symbol: "calendar.badge.plus", color: Palette.purple) {
                    guard !selectedFiles.isEmpty else { app.toast("请先长按选择音频"); return }
                    showAddToPlan = true
                }
                batchButton(title: "下载", symbol: "arrow.down.circle", color: Palette.mint) {
                    guard !selectedFiles.isEmpty else { app.toast("请先长按选择音频"); return }
                    Task { await download(selectedFiles) }
                }
            }
        }
        .padding(12)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func batchButton(title: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 16, weight: .bold))
                FitText(text: title, font: .system(size: 11, weight: .semibold), lines: 1)
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(color.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 工具栏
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

            Button { multiSelect.toggle(); selection.removeAll() } label: {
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

            Button { showDownloads = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle").font(.system(size: 12, weight: .bold))
                    FitText(text: "已下载", font: .system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Palette.mint)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Palette.surface)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
        }
    }

    private var backButton: some View {
        Button {
            path.removeLast(); selection.removeAll()
            Task { await load() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold))
                FitText(text: "返回上级", font: .system(size: 13, weight: .semibold))
            }.foregroundStyle(Palette.primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 列表
    private var folderList: some View {
        ForEach(folderFiles) { file in
            Button {
                path.append(file.name); selection.removeAll()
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
        return HStack(spacing: 11) {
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
        .contentShape(Rectangle())
        .onTapGesture {
            if chosen { selection.remove(file.id) } else { selection.insert(file.id) }
        }
    }

    private func audioRow(_ file: NetdiskFile) -> some View {
        let local = tracks.first(where: { $0.remotePath == file.path })
        let downloaded = local?.isDownloaded ?? false
        let inPlaylist = local.map { app.isTrackInAnyPlaylist($0.id) } ?? false
        let inPlan = local.map { app.isTrackInAnyPlan($0.id) } ?? false
        let previewing = app.preview.playingID == file.id && app.preview.isPlaying
        let preparingPreview = app.preview.preparingID == file.id
        return HStack(spacing: 10) {
            // 播放 / 暂停（独立预览）
            Button {
                Task { await preview(file) }
            } label: {
                ZStack {
                    Circle().fill(preparingPreview ? Palette.primaryLight
                                  : (previewing ? Palette.primary : Palette.mintLight))
                    if preparingPreview {
                        ProgressView().scaleEffect(0.65)
                    } else {
                        Image(systemName: previewing ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(previewing ? .white : Palette.mintDark)
                    }
                }
            }
            .frame(width: 38, height: 38)
            .buttonStyle(.plain)
            .accessibilityLabel(previewing ? "暂停试听" : "试听")

            VStack(alignment: .leading, spacing: 3) {
                FitText(text: file.name, font: .system(size: 13, weight: .bold), lines: 1)
                HStack(spacing: 5) {
                    if preparingPreview {
                        FitText(text: "下载中 \(Int(app.preview.progress * 100))%",
                                font: .system(size: 11, weight: .semibold), color: Palette.primary, lines: 1)
                    } else {
                        FitText(text: formatSize(file.size), font: .system(size: 11), color: Palette.textSub, lines: 1)
                    }
                    if downloaded { StateTag(kind: .download) }
                    if inPlaylist {
                        FitText(text: "已在听单", font: .system(size: 9, weight: .bold),
                                color: Palette.sky, lines: 1)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Palette.skyLight).clipShape(Capsule())
                    }
                    if inPlan {
                        FitText(text: "已在计划", font: .system(size: 9, weight: .bold),
                                color: Palette.purple, lines: 1)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Palette.purpleLight).clipShape(Capsule())
                    }
                }
            }
            Spacer(minLength: 4)

            if downloadingID == file.id {
                ProgressView().frame(width: 26, height: 26)
            }
        }
        .padding(11)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.4) {
            multiSelect = true
            selection.insert(file.id)
        }
    }

    private var musicIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.mintLight)
            Image(systemName: "music.note").font(.system(size: 16, weight: .bold))
                .foregroundStyle(Palette.mintDark)
        }
        .frame(width: 42, height: 42).fixedSize()
    }

    // MARK: - 加入听单
    private var addToPlaylistSheet: some View {
        NavigationStack {
            List {
                ForEach(playlists) { pl in
                    Button {
                        addSelectedToPlaylist(pl)
                    } label: {
                        HStack {
                            Image(systemName: "music.note.list").foregroundStyle(Palette.sky)
                            FitText(text: pl.name, font: .system(size: 14, weight: .semibold))
                            Spacer()
                            FitText(text: "\(pl.trackIDs.count) 首", font: .system(size: 11), color: Palette.textSub)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    pendingTargetKind = .playlist
                    newTargetName = ""
                    showNewTarget = true
                } label: {
                    HStack {
                        Image(systemName: "plus.circle.fill").foregroundStyle(Palette.primary)
                        FitText(text: "新建听单", font: .system(size: 14, weight: .bold), color: Palette.primary)
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("加入听单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { showAddToPlaylist = false } }
            }
        }
        .presentationDetents([.medium])
    }

    private var addToPlanSheet: some View {
        NavigationStack {
            List {
                ForEach(plans) { plan in
                    Button {
                        addSelectedToPlan(plan)
                    } label: {
                        HStack {
                            Image(systemName: plan.mode == .ebbinghaus ? "brain.head.profile" : "leaf.fill")
                                .foregroundStyle(Palette.purple)
                            FitText(text: plan.name, font: .system(size: 14, weight: .semibold))
                            Spacer()
                            FitText(text: "\(plan.trackIDs.count) 首", font: .system(size: 11), color: Palette.textSub)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    pendingTargetKind = .plan
                    newTargetName = ""
                    showNewTarget = true
                } label: {
                    HStack {
                        Image(systemName: "plus.circle.fill").foregroundStyle(Palette.primary)
                        FitText(text: "新建计划", font: .system(size: 14, weight: .bold), color: Palette.primary)
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("加入计划")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { showAddToPlan = false } }
            }
        }
        .presentationDetents([.medium])
    }

    private var newTargetSheet: some View {
        VStack(spacing: 18) {
            FitText(text: pendingTargetKind == .playlist ? "新建听单" : "新建计划",
                    font: .system(size: 20, weight: .heavy))
            TextField(pendingTargetKind == .playlist ? "听单名称" : "计划名称", text: $newTargetName)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 12) {
                Button("取消") { showNewTarget = false }.foregroundStyle(Palette.textSub)
                PrimaryButton(title: "创建并加入") {
                    let name = newTargetName.trimmingCharacters(in: .whitespaces)
                    let ids = selectedFiles.map { app.track(for: $0).id }
                    if pendingTargetKind == .playlist {
                        let pl = app.createPlaylist(name: name.isEmpty ? "我的听单" : name)
                        app.addToPlaylist(pl, trackIDs: ids)
                    } else {
                        let plan = Plan(name: name.isEmpty ? "我的熏听计划" : name)
                        context.insert(plan)
                        try? context.save()
                        app.addToPlan(plan, trackIDs: ids)
                    }
                    finishSelection()
                    showNewTarget = false
                }
            }
            Spacer()
        }
        .padding(24)
        .presentationDetents([.medium])
    }

    private func addSelectedToPlaylist(_ pl: Playlist) {
        app.addToPlaylist(pl, trackIDs: selectedFiles.map { app.track(for: $0).id })
        finishSelection()
    }

    private func addSelectedToPlan(_ plan: Plan) {
        app.addToPlan(plan, trackIDs: selectedFiles.map { app.track(for: $0).id })
        finishSelection()
    }

    private func finishSelection() {
        selection.removeAll()
        multiSelect = false
        showAddToPlaylist = false
        showAddToPlan = false
    }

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

    /// 资源库试听：把音频落到本地缓存后由独立播放器播放，不影响核心播放。
    /// 第一次点要等下载（有进度），之后再次点就是秒开。
    private func preview(_ file: NetdiskFile) async {
        if app.preview.playingID == file.id {
            if app.preview.isPlaying { app.preview.pause() } else { app.preview.resume() }
            return
        }
        app.preview.preparingID = file.id
        app.preview.progress = 0
        defer { app.preview.preparingID = nil }

        do {
            let url = try await app.localFileURL(forFile: file) { value in
                app.preview.progress = value
            }
            app.preview.toggle(id: file.id, url: url)
            try? context.save()
        } catch {
            app.toast("试听失败：\(AppState.friendlyMessage(error))")
        }
    }

    private func download(_ items: [NetdiskFile]) async {
        guard !items.isEmpty else { return }
        for file in items {
            downloadingID = file.id
            do {
                _ = try await app.localFileURL(forFile: file)
            } catch {
                app.toast("下载失败：\(AppState.friendlyMessage(error))")
            }
        }
        downloadingID = nil
        selection.removeAll()
        multiSelect = false
        app.toast("下载完成")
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
                FitText(text: "只读取 /apps/安泽听力宝/ 目录下的音频",
                        font: .system(size: 13), color: Palette.textSub, alignment: .center)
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

// MARK: - 已下载页（支持多选删除）

struct DownloadListView: View {
    @EnvironmentObject var app: AppState
    @Query private var tracks: [Track]
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<UUID> = []
    @State private var editing = false

    private var downloaded: [Track] { tracks.filter { $0.isDownloaded } }

    var body: some View {
        NavigationStack {
            List {
                if downloaded.isEmpty {
                    FitText(text: "还没有下载任何音频", font: .system(size: 13), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    ForEach(downloaded) { track in
                        HStack(spacing: 10) {
                            if editing {
                                Image(systemName: selection.contains(track.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selection.contains(track.id) ? Palette.primary : Palette.textSub)
                                    .onTapGesture {
                                        if selection.contains(track.id) { selection.remove(track.id) }
                                        else { selection.insert(track.id) }
                                    }
                            }
                            Image(systemName: "music.note").foregroundStyle(Palette.mintDark)
                            VStack(alignment: .leading, spacing: 2) {
                                FitText(text: track.title, font: .system(size: 13, weight: .semibold), lines: 1)
                                FitText(text: String(format: "%.1f MB",
                                        Double(NetdiskService.fileSizeOnDisk(fileName: track.localFileName ?? "")) / 1024 / 1024),
                                        font: .system(size: 11), color: Palette.textSub)
                            }
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if editing {
                                if selection.contains(track.id) { selection.remove(track.id) }
                                else { selection.insert(track.id) }
                            }
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets where i < downloaded.count { app.deleteDownload(downloaded[i]) }
                    }
                }
            }
            .navigationTitle("已下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(editing ? "完成" : "多选") { editing.toggle(); selection.removeAll() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if editing {
                        Button("删除(\(selection.count))") {
                            for track in downloaded where selection.contains(track.id) {
                                app.deleteDownload(track)
                            }
                            selection.removeAll()
                            editing = false
                        }
                        .disabled(selection.isEmpty)
                    } else {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
