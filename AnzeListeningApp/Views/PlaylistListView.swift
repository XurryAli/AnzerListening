import SwiftUI
import SwiftData

/// 听单专属页：可建立多个听单，每个听单是一张卡片，名称 / 添加 / 全部播放 / 更多
/// 全部收在卡片内，列表行与首页任务卡同一套圆角与间距。
struct PlaylistListView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var playlists: [Playlist]
    @Query private var allTracks: [Track]
    @State private var showCreate = false
    @State private var newPlaylistName = ""
    @State private var renamingPlaylist: Playlist?
    /// 正在给哪个听单选音频（nil 表示不弹）
    @State private var pickerTargetID: UUID?
    /// 正在排序的听单（同时只允许一个，避免多个卡片都在跳）
    @State private var sortingPlaylistID: UUID?

    /// 只有已下载的音频才能进听单
    private var downloadedTracks: [Track] {
        allTracks.filter { track in
            AudioCache.hasCached(fileName: track.localFileName)
        }
    }

    /// 听单是压栈进入的；先返回再进全屏播放页，避免两级展示冲突
    private func playAfterDismiss(_ action: @escaping () async -> Void) {
        dismiss()
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            await action()
        }
    }

    private var pickerTarget: Playlist? {
        guard let pickerTargetID else { return nil }
        return playlists.first { $0.id == pickerTargetID }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                topBar
                if playlists.isEmpty {
                    emptyState
                } else {
                    ForEach(playlists) { playlist in
                        playlistCard(playlist)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 100)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.appBg.ignoresSafeArea())
        .navigationTitle("我的听单")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showCreate) { createSheet }
        .sheet(isPresented: Binding(
            get: { pickerTargetID != nil },
            set: { if !$0 { pickerTargetID = nil } }
        )) { trackPickerSheet }
        .alert("重命名听单", isPresented: Binding(
            get: { renamingPlaylist != nil },
            set: { if !$0 { renamingPlaylist = nil } }
        )) {
            TextField("名称", text: $newPlaylistName)
            Button("取消", role: .cancel) { renamingPlaylist = nil }
            Button("保存") {
                if let pl = renamingPlaylist {
                    let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { app.renamePlaylist(pl, name: name) }
                }
                renamingPlaylist = nil
            }
        }
    }

    // MARK: - 顶部

    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                FitText(text: "共 \(playlists.count) 个听单", font: .system(size: 13, weight: .heavy), lines: 1)
                FitText(text: "听单和计划是两套独立体系，可各自添加音频",
                        font: .system(size: 11), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)
            ActionPill(title: "新建听单", symbol: "plus", style: .filled) {
                newPlaylistName = ""
                showCreate = true
            }
        }
    }

    // MARK: - 空状态

    private var emptyState: some View {
        VStack(spacing: 14) {
            BareIcon(symbol: "music.note.list", size: 44, color: Palette.sky)
            FitText(text: "还没有听单", font: .system(size: 19, weight: .heavy))
            FitText(text: "建一个听单，把常听的音频放进去。",
                    font: .system(size: 13), color: Palette.textSub, lines: 3, alignment: .center)
            PrimaryButton(title: "创建第一个听单", symbol: "plus.circle.fill") { showCreate = true }
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, minHeight: 300)
        .padding(20)
        .cardSurface(radius: 20, shadow: false)
    }

    // MARK: - 单个听单卡片

    private func playlistCard(_ playlist: Playlist) -> some View {
        let tracks = app.playlistTracks(playlist)
        let sorting = sortingPlaylistID == playlist.id

        return VStack(spacing: 0) {
            // ① 标题行：图标 + 名称 + 数量
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Palette.iconTile)          // #E7F1FB
                    Image(systemName: "music.note.list")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.skyDark)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    FitText(text: playlist.name, font: .system(size: 15, weight: .heavy), lines: 1)
                    FitText(text: tracks.isEmpty ? "还没有音频" : "\(tracks.count) 首 · \(totalMinutes(tracks))",
                            font: .system(size: 11), color: Palette.textSub, lines: 1)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)

            // ② 操作行：播放全部 / 添加音频 / 更多 —— **全部并排一行、无底色**，
            //    文字与图标统一用主题色（深色模式下自动提亮），不再一片橙色色块。
            HStack(spacing: 16) {
                ActionPill(title: "播放全部", symbol: "play.fill", style: .plain,
                           enabled: !tracks.isEmpty) {
                    playAfterDismiss { await app.playPlaylist(playlist) }
                }

                ActionPill(title: "添加音频", symbol: "plus", style: .plain) {
                    pickerTargetID = playlist.id
                }

                if sorting {
                    ActionPill(title: "完成", symbol: "checkmark", style: .plain) {
                        sortingPlaylistID = nil
                    }
                }

                Spacer(minLength: 0)

                Menu {
                    Button { newPlaylistName = playlist.name; renamingPlaylist = playlist } label: {
                        Label("重命名", systemImage: "pencil")
                    }
                    Button {
                        sortingPlaylistID = sorting ? nil : playlist.id
                    } label: {
                        Label(sorting ? "完成排序" : "调整顺序", systemImage: "arrow.up.arrow.down")
                    }
                    Button(role: .destructive) {
                        if sortingPlaylistID == playlist.id { sortingPlaylistID = nil }
                        app.deletePlaylist(playlist)
                    } label: {
                        Label("删除听单", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: sorting ? "checkmark.circle" : "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.primary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 10)

            Divider().background(Palette.line).padding(.horizontal, 12)

            if tracks.isEmpty {
                FitText(text: "这个听单还是空的，点「添加音频」选几首",
                        font: .system(size: 12.5), color: Palette.textSub, lines: 2, alignment: .center)
                    .frame(maxWidth: .infinity, minHeight: 96)
                    .padding(.horizontal, 12)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track: track, index: index, playlist: playlist,
                                 total: tracks.count, sorting: sorting)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }
        }
        .cardSurface(radius: 20)
    }

    private func totalMinutes(_ tracks: [Track]) -> String {
        let seconds = tracks.reduce(0) { $0 + $1.duration }
        guard seconds > 0 else { return "—" }
        let minutes = Int(seconds / 60)
        return minutes > 0 ? "\(minutes) 分钟" : "\(Int(seconds)) 秒"
    }

    // MARK: - 列表行（与首页卡片同样的间距与圆角）

    private func trackRow(track: Track, index: Int, playlist: Playlist,
                          total: Int, sorting: Bool) -> some View {
        HStack(spacing: 10) {
            FitText(text: "\(index + 1)", font: .system(size: 11, weight: .bold),
                    color: Palette.textSub, lines: 1, alignment: .center)
                .frame(width: 18)

            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.iconTile)
                Image(systemName: "music.note")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.skyDark)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                FitText(text: track.title, font: .system(size: 13, weight: .semibold), lines: 1)
                FitText(text: "\(DateUtil.timeString(track.duration)) · \(track.album ?? "音频")",
                        font: .system(size: 10), color: Palette.textSub, lines: 1)
            }
            Spacer(minLength: 4)

            if sorting {
                // 排序模式：只保留这一套上下箭头（旧版同时有拖拽把手和图标，看着像重复）
                HStack(spacing: 6) {
                    sortButton(symbol: "chevron.up", enabled: index > 0) {
                        app.moveInPlaylist(playlist, from: IndexSet(integer: index), to: index - 1)
                    }
                    sortButton(symbol: "chevron.down", enabled: index < total - 1) {
                        app.moveInPlaylist(playlist, from: IndexSet(integer: index), to: index + 2)
                    }
                }
            } else {
                Button {
                    let ids = playlist.trackIDs
                    let name = playlist.name
                    playAfterDismiss { await app.play(track: track, queue: ids, queueName: name) }
                } label: {
                    ZStack {
                        Circle().fill(Palette.primary)
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放 \(track.title)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Palette.appBg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Palette.hairline, lineWidth: 1)
        )
        .contextMenu {
            Button {
                app.removeFromPlaylist(playlist, trackID: track.id)
            } label: {
                Label("移出听单", systemImage: "minus.circle")
            }
        }
    }

    private func sortButton(symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(enabled ? Palette.primary : Palette.textSub.opacity(0.35))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - 创建听单

    private var createSheet: some View {
        VStack(spacing: 18) {
            FitText(text: "新建听单", font: .system(size: 20, weight: .heavy))
            TextField("听单名称", text: $newPlaylistName)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 15))
            HStack(spacing: 12) {
                Button("取消") { showCreate = false }.foregroundStyle(Palette.textSub)
                PrimaryButton(title: "创建") {
                    let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                    _ = app.createPlaylist(name: name.isEmpty ? "我的听单" : name)
                    newPlaylistName = ""
                    showCreate = false
                }
            }
            Spacer()
        }
        .padding(24)
        .presentationDetents([.medium])
    }

    // MARK: - 选音频（只能选已下载的）

    private var trackPickerSheet: some View {
        NavigationStack {
            List {
                if downloadedTracks.isEmpty {
                    FitText(text: "还没有已下载的音频，先去资源页下载吧",
                            font: .system(size: 13), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    ForEach(downloadedTracks) { track in
                        let inList = pickerTarget?.trackIDs.contains(track.id) ?? false
                        Button {
                            if let pl = pickerTarget {
                                if inList {
                                    app.removeFromPlaylist(pl, trackID: track.id)
                                } else {
                                    app.addToPlaylist(pl, trackIDs: [track.id])
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "music.note").foregroundStyle(Palette.skyDark)
                                VStack(alignment: .leading, spacing: 2) {
                                    FitText(text: track.title, font: .system(size: 14, weight: .semibold), lines: 1)
                                    FitText(text: track.album ?? "音频", font: .system(size: 11), color: Palette.textSub)
                                }
                                Spacer()
                                Image(systemName: inList ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(inList ? Palette.primary : Palette.textSub)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(pickerTarget?.name ?? "添加音频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { pickerTargetID = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
