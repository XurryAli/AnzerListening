import SwiftUI
import SwiftData

struct ResourceView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Query private var tracks: [Track]

    @State private var path: [String] = []
    @State private var files: [NetdiskFile] = []
    @State private var isLoading = false
    @State private var showAuth = false
    /// 授权失败原因。toast 只闪 2.5 秒，家长来不及看；
    /// 授权失败必须常驻在弹窗里，否则只能看到一句笼统提示、无从排查。
    @State private var authError = ""
    @State private var isAuthorizing = false
    @State private var multiSelect = false
    @State private var selection: Set<String> = []
    @State private var showDownloads = false
    @State private var showActiveDownloads = false
    /// 正在下载的网盘文件 id → 进度
    /// 已废弃：进度统一由 AudioCache 按文件名发布，页面只读不写，
    /// 这样播放条触发的下载也能在资源页看到同一个进度。

    private var currentPath: String {
        BaiduConfig.rootPath + (path.isEmpty ? "" : "/" + path.joined(separator: "/"))
    }

    private var audioFiles: [NetdiskFile] { files.filter { !$0.isDir } }
    private var folderFiles: [NetdiskFile] { files.filter { $0.isDir } }
    /// 多选里既可能是音频，也可能是文件夹（文件夹整包下载）
    private var selectedItems: [NetdiskFile] { files.filter { selection.contains($0.id) } }

    /// 文件夹批量下载的进度（null = 没有在跑）
    @State private var folderRun: FolderRun?

    private struct FolderRun {
        var done: Int
        var total: Int
    }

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
                    if let run = folderRun { folderProgressBar(run) }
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
            .appBackdrop()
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
            .onChange(of: app.auth.isAuthorized) { _, authorized in
                // 断开：立刻清空页面和缓存列表，避免"已断开但旧列表还在"
                if !authorized {
                    files = []
                    path = []
                    selection = []
                    multiSelect = false
                } else {
                    Task { await load() }
                }
            }
            .sheet(isPresented: $showAuth) { authSheet }
            .sheet(isPresented: $showActiveDownloads) { activeDownloadsSheet }
            .navigationDestination(isPresented: $showDownloads) { DownloadListView().environmentObject(app) }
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
        .foregroundStyle(app.auth.isAuthorized ? Palette.skyDark : Palette.textSub)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { if !app.auth.isAuthorized { authError = ""; showAuth = true } }
    }

    // MARK: - 多选操作入口（置于网盘提示下方）
    // 资源页只负责「下载」；加入听单 / 计划统一在「已下载」页里做，
    // 这样能保证进入听单和计划的音频一定是本地可播的。
    private var batchActions: some View {
        VStack(spacing: 8) {
            FitText(text: "已选 \(selection.count) 首", font: .system(size: 12, weight: .bold), color: Palette.textSub)
            HStack(spacing: 8) {
                batchButton(title: "下载所选", symbol: "arrow.down.circle", color: Palette.mint) {
                    guard !selectedItems.isEmpty else { app.toast("请先长按选择音频或文件夹"); return }
                    Task { await download(selectedItems) }
                }
                batchButton(title: "全选本页", symbol: "checkmark.circle", color: Palette.sky) {
                    if selection.count == files.count { selection.removeAll() }
                    else { selection = Set(files.map { $0.id }) }
                }
            }
            FitText(text: "文件夹会整包下载（含子目录）· 下完到「已下载」里加入听单或计划",
                    font: .system(size: 10), color: Palette.textSub, lines: 1)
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
    //
    // 从左到右：刷新 / 已下载 / 下载中 —— 三个都是"看内容"的入口，贴在一起；
    // 「多选」是编辑态开关，推到最右边，避免和查看类按钮混在一起误触。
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

            // 下载中：有任务时带一个数字角标，没有任务也点得开（里页给出空状态）
            Button { showActiveDownloads = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 12, weight: .bold))
                    FitText(text: "下载中", font: .system(size: 12, weight: .semibold))
                    if !app.activeDownloads.isEmpty {
                        FitText(text: "\(app.activeDownloads.count)",
                                font: .system(size: 10, weight: .heavy), color: .white, lines: 1)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Palette.primary)
                            .clipShape(Capsule())
                    }
                }
                .foregroundStyle(app.activeDownloads.isEmpty ? Palette.textSub : Palette.primary)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Palette.surface)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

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

    // MARK: - 下载中（弹窗）
    //
    // 数据源只有一个：AudioCache 的 `downloading / progress`。
    // 所以不管是资源页点「下载所选」、播放时自动下载、还是后台预取下一首，
    // 都会出现在这里 —— 家长不用猜"到底下到哪儿了"。

    private var hasAnyDownload: Bool {
        !app.activeDownloads.isEmpty || !app.pausedDownloads.isEmpty
    }

    private var activeDownloadsSheet: some View {
        NavigationStack {
            Group {
                if !hasAnyDownload {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(Palette.textSub.opacity(0.7))
                        FitText(text: "当前没有正在下载的音频",
                                font: .system(size: 14, weight: .semibold),
                                color: Palette.textSub, lines: 1)
                        FitText(text: "在列表里点下载，或直接播放未下载的音频",
                                font: .system(size: 11), color: Palette.textSub.opacity(0.8), lines: 1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 8) {
                            if !app.activeDownloads.isEmpty {
                                downloadSectionTitle("正在下载 · \(app.activeDownloads.count)")
                                ForEach(app.activeDownloads) { item in
                                    downloadRow(item: item)
                                }
                            }
                            if !app.pausedDownloads.isEmpty {
                                downloadSectionTitle("已暂停 · \(app.pausedDownloads.count)")
                                ForEach(app.pausedDownloads) { item in
                                    pausedRow(item: item)
                                }
                                FitText(text: "暂停会保留已经下好的部分，点「继续」从断点接着下",
                                        font: .system(size: 11), color: Palette.textSub, lines: 2)
                                    .padding(.top, 2)
                            }
                            FitText(text: "下载完成后会自动出现在「已下载」里",
                                    font: .system(size: 11), color: Palette.textSub, lines: 1)
                                .padding(.top, 6)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            }
            .background(Palette.appBg.ignoresSafeArea())
            .navigationTitle("下载中")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showActiveDownloads = false }
                        .foregroundStyle(Palette.primary)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func downloadSectionTitle(_ text: String) -> some View {
        HStack {
            FitText(text: text, font: .system(size: 12, weight: .bold),
                    color: Palette.textSub, lines: 1)
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    /// 正在下载的一行：进度 + 暂停 + 取消
    private func downloadRow(item: DownloadProgressItem) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Palette.primaryLight)
                Image(systemName: "arrow.down")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.primary)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 5) {
                FitText(text: item.title,
                        font: .system(size: 14, weight: .semibold), lines: 1)
                if !item.folder.isEmpty {
                    FitText(text: item.folder, font: .system(size: 10),
                            color: Palette.textSub, lines: 1)
                }
                ProgressView(value: min(max(item.progress, 0), 1))
                    .progressViewStyle(.linear)
                    .tint(Palette.primary)
            }

            FitText(text: "\(Int(min(max(item.progress, 0), 1) * 100))%",
                    font: .system(size: 12, weight: .bold),
                    color: Palette.primary, lines: 1, monospaced: true)
                .frame(width: 42, alignment: .trailing)

            Button { app.pauseDownload(item) } label: {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(Palette.sky)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("暂停下载")

            Button { app.cancelDownload(item) } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(Palette.textSub.opacity(0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消下载")
        }
        .padding(12)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// 已暂停的一行：继续 / 取消
    private func pausedRow(item: DownloadProgressItem) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Palette.skyLight)
                Image(systemName: "pause.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.sky)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 5) {
                FitText(text: item.title,
                        font: .system(size: 14, weight: .semibold), lines: 1)
                HStack(spacing: 5) {
                    FitText(text: "已暂停 \(Int(min(max(item.progress, 0), 1) * 100))%",
                            font: .system(size: 11, weight: .semibold),
                            color: Palette.textSub, lines: 1)
                    if !item.folder.isEmpty {
                        FitText(text: "· \(item.folder)", font: .system(size: 10),
                                color: Palette.textSub.opacity(0.8), lines: 1)
                    }
                }
            }
            Spacer(minLength: 4)

            Button {
                Task { await app.resumeDownload(item) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill").font(.system(size: 11, weight: .bold))
                    FitText(text: "继续", font: .system(size: 12, weight: .bold), lines: 1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Palette.primary)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            Button { app.discardPausedDownload(item) } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(Palette.textSub.opacity(0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消这条下载")
        }
        .padding(12)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 列表
    private var folderList: some View {
        ForEach(folderFiles) { file in
            if multiSelect { folderSelectionRow(file) } else { folderRow(file) }
        }
    }

    /// 文件夹行：点整行进入下一级，右侧按钮整包下载（含子目录）
    private func folderRow(_ file: NetdiskFile) -> some View {
        HStack(spacing: 10) {
            IconSlot(symbol: "folder.fill", foreground: Palette.sun,
                     background: Palette.sunLight, size: 20, slot: 44)
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: file.name, font: .system(size: 14, weight: .bold), lines: 1)
                FitText(text: "文件夹 · 可整包下载", font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)

            // 整包下载：展开成音频清单后逐个下，进度显示在「下载中」
            Button {
                Task { await download([file]) }
            } label: {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Palette.sky)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下载整个文件夹")

            Image(systemName: "chevron.right")
                .font(.system(size: 12)).foregroundStyle(Palette.textSub)
        }
        .padding(13)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { open(file) }
    }

    private func folderSelectionRow(_ file: NetdiskFile) -> some View {
        let chosen = selection.contains(file.id)
        return HStack(spacing: 11) {
            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 22))
                .foregroundStyle(chosen ? Palette.primary : Palette.textSub)
            IconSlot(symbol: "folder.fill", foreground: Palette.sun,
                     background: Palette.sunLight, size: 18, slot: 40)
            VStack(alignment: .leading, spacing: 3) {
                FitText(text: file.name, font: .system(size: 13, weight: .bold), lines: 1)
                FitText(text: "文件夹", font: .system(size: 11), color: Palette.textSub, lines: 1)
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

    private func open(_ file: NetdiskFile) {
        path.append(file.name); selection.removeAll()
        Task { await load() }
    }

    /// 文件夹下载进度条（工具栏下方一行，长任务时家长知道还在跑）
    private func folderProgressBar(_ run: FolderRun) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 12, weight: .bold))
                FitText(text: "正在下载文件夹 · \(run.done)/\(run.total)",
                        font: .system(size: 12, weight: .semibold), lines: 1)
                Spacer(minLength: 4)
            }
            .foregroundStyle(Palette.sky)
            ProgressView(value: run.total > 0 ? Double(run.done) / Double(run.total) : 0)
                .progressViewStyle(.linear)
                .tint(Palette.sky)
        }
        .padding(11)
        .background(Palette.skyLight)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
        let downloaded = local.map { app.isPlayable($0.id) } ?? false
        let inPlaylist = local.map { app.isTrackInAnyPlaylist($0.id) } ?? false
        let inPlan = local.map { app.isTrackInAnyPlan($0.id) } ?? false
        let previewing = app.preview.playingID == file.id && app.preview.isPlaying
        let preparingPreview = app.preview.preparingID == file.id
        let progress = app.downloadProgress(forFile: file)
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
                    } else if let progress {
                        FitText(text: "下载中 \(Int(progress * 100))%",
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

            // 单曲下载按钮：资源页的主操作
            if progress != nil {
                ProgressView().frame(width: 34, height: 34)
            } else if downloaded {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Palette.mint)
                    .frame(width: 34, height: 34)
            } else {
                Button {
                    Task { await download([file]) }
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Palette.sky)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("下载")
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

    // MARK: - 操作
    private func load() async {
        guard app.auth.isAuthorized else {
            files = []
            return
        }
        isLoading = true
        do {
            files = try await app.netdisk.list(path: currentPath)
        } catch {
            let cached = app.netdisk.cachedList(for: currentPath)
            if !cached.isEmpty {
                files = cached
                app.toast("已显示缓存列表")
            } else {
                files = []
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

    /// 下载到本地。逐首下载并显示真实进度；失败的会明确告诉家长原因，
    /// 而不是像以前一样不管成功失败都弹「下载完成」。
    ///
    /// 文件夹在这里被**展开成音频清单**再逐个下：进度、校验、断点、暂停/取消
    /// 全部沿用单文件那一套，不需要另造一套"文件夹下载器"。
    private func download(_ items: [NetdiskFile]) async {
        guard !items.isEmpty else { return }

        var targets: [NetdiskFile] = []
        for item in items {
            if item.isDir {
                let inner = await app.audioFiles(inFolder: item.path)
                if inner.isEmpty {
                    app.toast("「\(item.name)」里没有可下载的音频")
                    continue
                }
                targets += inner
            } else {
                targets.append(item)
            }
        }
        guard !targets.isEmpty else { return }

        var success = 0
        var cancelled = 0
        var skippedPaused = false
        var failure = ""

        for (index, file) in targets.enumerated() {
            if targets.count > 1 { folderRun = FolderRun(done: index, total: targets.count) }
            do {
                _ = try await app.localFileURL(forFile: file)
                success += 1
            } catch let error as AudioCacheError where error.isUserAction {
                if error == .paused {
                    // 用户按了暂停：整个批次停下来，剩下的让他自己决定何时继续
                    skippedPaused = true
                    break
                }
                cancelled += 1
            } catch {
                let message = AppState.friendlyMessage(error)
                if failure.isEmpty { failure = "「\(file.name)」\(message)" }
            }
        }
        folderRun = nil
        selection.removeAll()
        multiSelect = false

        if skippedPaused {
            app.toast("已暂停，可在「下载中」里继续（会从断点接着下）")
        } else if success > 0 && failure.isEmpty && cancelled == 0 {
            app.toast("已下载 \(success) 首，去「已下载」里加入听单或计划")
        } else if success > 0 {
            app.toast("下载 \(success) 首成功；\(failure)")
        } else if cancelled > 0, failure.isEmpty {
            app.toast("已取消下载")
        } else if failure.isEmpty {
            app.toast("没有下载任何音频")
        } else {
            app.toast("下载失败：\(failure)")
        }
    }

    private func formatSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }

    // MARK: - 授权

    /// 凭证指纹行：只显示长度 + 头尾各 4 位，既能比对又不整串暴露。
    private func credentialRow(_ label: String, _ value: String) -> some View {
        let head = String(value.prefix(4))
        let tail = String(value.suffix(4))
        let masked = value.count > 10 ? "\(head)…\(tail)" : value
        return HStack(spacing: 8) {
            FitText(text: label, font: .system(size: 11, weight: .semibold),
                    color: Palette.textSub, lines: 1)
                .frame(width: 72, alignment: .leading)
            FitText(text: masked, font: .system(size: 11), color: Palette.text,
                    lines: 1, monospaced: true)
            Spacer(minLength: 4)
            FitText(text: "\(value.count) 位", font: .system(size: 11),
                    color: value.count == 32 || value.count == 9 ? Palette.mintDark : .red,
                    lines: 1)
        }
    }

    private var authSheet: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer()
                BareIcon(symbol: "icloud.and.arrow.up", size: 48, color: Palette.primary)
                FitText(text: "连接百度网盘", font: .system(size: 22, weight: .heavy))
                FitText(text: "只读取 /apps/安泽听力宝/ 目录下的音频",
                        font: .system(size: 13), color: Palette.textSub, alignment: .center)
                if app.auth.isAuthorized {
                    BareIcon(symbol: "checkmark.seal.fill", size: 48, color: Palette.mint)
                    FitText(text: "百度网盘已连接", font: .system(size: 22, weight: .heavy))
                    FitText(text: "可以关闭这个窗口，去挑选音频了",
                            font: .system(size: 13), color: Palette.textSub, alignment: .center)
                } else if BaiduConfig.isConfigured {
                    PrimaryButton(title: isAuthorizing ? "正在授权…" : "连接百度网盘",
                                  symbol: isAuthorizing ? "ellipsis" : "link") {
                        Task {
                            authError = ""
                            isAuthorizing = true
                            defer { isAuthorizing = false }
                            do {
                                let anchor: UIWindow = {
                                    for scene in UIApplication.shared.connectedScenes {
                                        if let ws = scene as? UIWindowScene, let w = ws.keyWindow { return w }
                                    }
                                    return UIWindow()
                                }()
                                try await app.auth.authorize(presentationAnchor: anchor)
                                // 再从 Keychain 校正一次，杜绝"授权成功但仍显示未连接"
                                app.auth.refreshState()
                                showAuth = false
                                await load()
                            } catch {
                                app.auth.refreshState()
                                let reason = error.localizedDescription
                                authError = reason
                                app.toast("授权失败")
                            }
                        }
                    }
                    .disabled(isAuthorizing)

                    if !authError.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 13, weight: .bold))
                                FitText(text: "授权没有成功", font: .system(size: 13, weight: .bold),
                                        color: .red, lines: 1)
                            }
                            .foregroundStyle(.red)
                            FitText(text: authError, font: .system(size: 12),
                                    color: Palette.text, lines: 6)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.red.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                } else {
                    FitText(text: "未配置百度网盘凭证",
                            font: .system(size: 16, weight: .bold), color: Palette.primary, alignment: .center)
                    FitText(text: "本包编译时没有注入 AppKey / AppID / SecretKey。\n请在 GitHub 仓库 Settings → Secrets and variables → Actions\n添加 BAIDU_APP_KEY、BAIDU_APP_ID、BAIDU_SECRET_KEY 后重新编译。",
                            font: .system(size: 13), color: Palette.textSub, alignment: .center)
                }
                if !app.auth.message.isEmpty {
                    FitText(text: app.auth.message, font: .system(size: 12), color: Palette.textSub)
                }

                // 凭证自查：把 App 里实际编译进去的凭证指纹列出来，
                // 出错时能一眼和百度开放平台/CI 日志对照，不用再靠猜。
                if BaiduConfig.isConfigured {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 6) {
                            credentialRow("AppKey", BaiduSecrets.appKey)
                            credentialRow("AppID", BaiduSecrets.appID)
                            credentialRow("SecretKey", BaiduSecrets.secretKey)
                            FitText(text: "与百度开放平台「应用详情」里的值逐位比对；\nAppKey 应为 32 位、AppID 为纯数字、SecretKey 为 32 位。\n如不一致，请更新 GitHub Secrets 里的 BAIDU_APP_KEY / BAIDU_APP_ID / BAIDU_SECRET_KEY 后重新编译。",
                                    font: .system(size: 11), color: Palette.textSub, lines: 6)
                        }
                        .padding(.top, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        FitText(text: "查看当前凭证（排错用）", font: .system(size: 12, weight: .semibold),
                                color: Palette.textSub, lines: 1)
                    }
                    .tint(Palette.textSub)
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


// MARK: - 已下载页
//
// 这里是「加入听单 / 加入计划」的唯一入口：只有落到本地的音频才允许加入，
// 这样听单和计划里的每一首都能保证秒开、可离线，不会出现点了没反应。

struct DownloadListView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var tracks: [Track]
    @Query private var playlists: [Playlist]
    @Query private var plans: [Plan]

    @State private var selection: Set<UUID> = []
    @State private var editing = false
    @State private var showAddToPlaylist = false
    @State private var showAddToPlan = false

    private var downloaded: [Track] {
        tracks.filter { track in
            AudioCache.hasCached(fileName: track.localFileName)
        }
    }

    private var selectedIDs: [UUID] { downloaded.filter { selection.contains($0.id) }.map { $0.id } }

    var body: some View {
            VStack(spacing: 0) {
                if downloaded.isEmpty {
                    emptyState
                } else {
                    actionBar
                    list
                }
            }
            .appBackdrop()
            .navigationTitle("已下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(editing ? "完成" : "多选") { editing.toggle(); selection.removeAll() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if editing {
                        Button("删除(\(selection.count))", role: .destructive) {
                            for track in downloaded where selection.contains(track.id) {
                                app.deleteDownload(track)
                            }
                            selection.removeAll()
                            editing = false
                        }
                        .disabled(selection.isEmpty)
                    }
                }
            }
            .sheet(isPresented: $showAddToPlaylist) { addToPlaylistSheet }
            .sheet(isPresented: $showAddToPlan) { addToPlanSheet }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            BareIcon(symbol: "arrow.down.circle", size: 40, color: Palette.sky)
            FitText(text: "还没有下载任何音频", font: .system(size: 16, weight: .heavy), lines: 1, alignment: .center)
            FitText(text: "在资源页点音频右侧的下载按钮，下完后回到这里加入听单或计划",
                    font: .system(size: 12), color: Palette.textSub, lines: 3, alignment: .center)
            Spacer()
        }
        .padding(28)
    }

    /// 操作入口：加入听单 / 加入计划（未多选时作用于全部）
    private var actionBar: some View {
        VStack(spacing: 8) {
            FitText(text: editing ? "已选 \(selection.count) 首" : "共 \(downloaded.count) 首 · 长按可多选",
                    font: .system(size: 12, weight: .bold), color: Palette.textSub, lines: 1)
            HStack(spacing: 8) {
                actionButton(title: "加入听单", symbol: "music.note.list", color: Palette.sky) {
                    guard ensureSelection() else { return }
                    showAddToPlaylist = true
                }
                actionButton(title: "加入计划", symbol: "calendar.badge.plus", color: Palette.purple) {
                    guard ensureSelection() else { return }
                    showAddToPlan = true
                }
            }
        }
        .padding(12)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func actionButton(title: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 14, weight: .bold))
                FitText(text: title, font: .system(size: 14, weight: .bold), color: .white, lines: 1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: color.opacity(0.25), radius: 8, x: 0, y: 3)
        }
        .buttonStyle(.plain)
    }

    /// 没多选时默认全选，省得家长先点「多选」
    private func ensureSelection() -> Bool {
        if editing && selection.isEmpty {
            app.toast("请先勾选要加入的音频")
            return false
        }
        if !editing { selection = Set(downloaded.map { $0.id }) }
        return true
    }

    /// 按「网盘里的文件夹」分组：下载多了才不会变成一条几百项的流水账。
    /// 分组用 remotePath 算，所以旧版平铺下载的文件也会落到正确的文件夹里。
    private var grouped: [(folder: String, tracks: [Track])] {
        let groups = Dictionary(grouping: downloaded) { app.folderLabel(for: $0) }
        return groups.keys.sorted().map { key in
            let items = (groups[key] ?? []).sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            return (folder: key, tracks: items)
        }
    }

    private var list: some View {
        List {
            ForEach(grouped, id: \.folder) { group in
                Section {
                    ForEach(group.tracks) { track in
                        row(track)
                    }
                    .onDelete { offsets in
                        for index in offsets where index < group.tracks.count {
                            app.deleteDownload(group.tracks[index])
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Palette.sun)
                        Text(group.folder)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Palette.textSub)
                        Text("\(group.tracks.count) 首")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.textSub.opacity(0.75))
                        Spacer(minLength: 0)
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ track: Track) -> some View {
        let chosen = selection.contains(track.id)
        return HStack(spacing: 10) {
            if editing {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(chosen ? Palette.primary : Palette.textSub)
            }
            Image(systemName: "music.note").foregroundStyle(Palette.mintDark)
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: track.title, font: .system(size: 13, weight: .semibold), lines: 1)
                HStack(spacing: 5) {
                    FitText(text: String(format: "%.1f MB",
                            Double(NetdiskService.fileSizeOnDisk(fileName: track.localFileName ?? "")) / 1024 / 1024),
                            font: .system(size: 11), color: Palette.textSub, lines: 1)
                    if app.isTrackInAnyPlaylist(track.id) { tag("已在听单", Palette.sky, Palette.skyLight) }
                    if app.isTrackInAnyPlan(track.id) { tag("已在计划", Palette.purple, Palette.purpleLight) }
                }
            }
            Spacer(minLength: 4)
            if !editing {
                Button {
                    Task { await app.play(trackID: track.id, queue: downloaded.map { $0.id }, queueName: "已下载") }
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Palette.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard editing else { return }
            if chosen { selection.remove(track.id) } else { selection.insert(track.id) }
        }
        .onLongPressGesture(minimumDuration: 0.35) {
            editing = true
            selection.insert(track.id)
        }
    }

    private func tag(_ text: String, _ color: Color, _ background: Color) -> some View {
        FitText(text: text, font: .system(size: 9, weight: .bold), color: color, lines: 1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(background).clipShape(Capsule())
    }

    // MARK: - 加入听单
    private var addToPlaylistSheet: some View {
        NavigationStack {
            List {
                ForEach(playlists) { pl in
                    Button {
                        app.addToPlaylist(pl, trackIDs: selectedIDs)
                        finish()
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
                    let pl = app.createPlaylist(name: "我的听单")
                    app.addToPlaylist(pl, trackIDs: selectedIDs)
                    finish()
                } label: {
                    HStack {
                        Image(systemName: "plus.circle.fill").foregroundStyle(Palette.primary)
                        FitText(text: "新建听单并加入", font: .system(size: 14, weight: .bold), color: Palette.primary)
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

    // MARK: - 加入计划
    private var addToPlanSheet: some View {
        NavigationStack {
            List {
                ForEach(plans) { plan in
                    Button {
                        app.addToPlan(plan, trackIDs: selectedIDs)
                        finish()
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
                    let plan = Plan(name: "我的熏听计划")
                    context.insert(plan)
                    try? context.save()
                    app.addToPlan(plan, trackIDs: selectedIDs)
                    finish()
                } label: {
                    HStack {
                        Image(systemName: "plus.circle.fill").foregroundStyle(Palette.primary)
                        FitText(text: "新建计划并加入", font: .system(size: 14, weight: .bold), color: Palette.primary)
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

    private func finish() {
        selection.removeAll()
        editing = false
        showAddToPlaylist = false
        showAddToPlan = false
    }
}
