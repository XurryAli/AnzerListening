import SwiftUI
import SwiftData

/// 听单专属页：可建立多个听单，每个听单支持增删音频与排序。
/// 不在 Tab 栏显示，从首页「我的听单」入口进入。
struct PlaylistListView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var playlists: [Playlist]
    @Query private var allTracks: [Track]
    @State private var selectedPlaylistID: UUID?
    @State private var showTrackPicker = false
    @State private var newPlaylistName = ""
    @State private var showCreate = false
    @State private var renamingPlaylist: Playlist?

    /// 只有已下载的音频才能进听单
    private var downloadedTracks: [Track] {
        allTracks.filter { track in
            AudioCache.hasCached(fileName: track.localFileName)
        }
    }

    /// 听单是以 sheet 形式弹出的；先收起 sheet 再进全屏播放页，避免弹窗冲突
    private func playAfterDismiss(_ action: @escaping () async -> Void) {
        dismiss()
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            await action()
        }
    }

    private var selectedPlaylist: Playlist? {
        playlists.first { $0.id == selectedPlaylistID } ?? playlists.first
    }

    var body: some View {
        NavigationStack {
            Group {
                if playlists.isEmpty {
                    emptyState
                } else {
                    playlistContent
                }
            }
            .background(Palette.appBg.ignoresSafeArea())
            .navigationTitle("我的听单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").foregroundStyle(Palette.textSub)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showCreate = true } label: {
                        Image(systemName: "plus.circle.fill").foregroundStyle(Palette.primary)
                    }
                }
            }
            .sheet(isPresented: $showCreate) { createSheet }
            .sheet(isPresented: $showTrackPicker) { trackPickerSheet }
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
        .presentationDetents([.medium, .large])
        .onAppear { if selectedPlaylistID == nil { selectedPlaylistID = playlists.first?.id } }
    }

    // MARK: 空状态
    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            BareIcon(symbol: "music.note.list", size: 44, color: Palette.sky)
            FitText(text: "还没有听单", font: .system(size: 19, weight: .heavy))
            FitText(text: "听单和计划是两套独立体系。建一个听单，把常听的音频放进去。",
                    font: .system(size: 13), color: Palette.textSub, lines: 3, alignment: .center)
            PrimaryButton(title: "创建第一个听单", symbol: "plus.circle.fill") { showCreate = true }
                .padding(.horizontal, 50)
            Spacer()
        }
        .padding(24)
    }

    // MARK: 听单内容
    private var playlistContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 听单切换
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(playlists) { pl in
                        Button { selectedPlaylistID = pl.id } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "music.note.list").font(.system(size: 12))
                                FitText(text: pl.name, font: .system(size: 12, weight: .bold), lines: 1)
                                FitText(text: "\(pl.trackIDs.count)", font: .system(size: 10), color: Palette.textSub)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(selectedPlaylist?.id == pl.id ? Palette.primary : Palette.surface)
                            .foregroundStyle(selectedPlaylist?.id == pl.id ? .white : Palette.text)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let playlist = selectedPlaylist {
                // 操作条
                HStack(spacing: 8) {
                    Button { showTrackPicker = true } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill").font(.system(size: 14))
                            FitText(text: "添加音频", font: .system(size: 12, weight: .bold))
                        }
                        .foregroundStyle(Palette.primary)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button {
                        playAfterDismiss { await app.playPlaylist(playlist) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill").font(.system(size: 13))
                            FitText(text: "播放全部", font: .system(size: 12, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Palette.primary)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    Menu {
                        Button { renameAlert(playlist) } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            app.deletePlaylist(playlist)
                            selectedPlaylistID = playlists.first(where: { $0.id != playlist.id })?.id
                        } label: {
                            Label("删除听单", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 22)).foregroundStyle(Palette.textSub)
                    }
                    .buttonStyle(.plain)
                }

                let tracks = app.playlistTracks(playlist)
                if tracks.isEmpty {
                    FitText(text: "这个听单还是空的，点「添加音频」选几首",
                            font: .system(size: 13), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    List {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            HStack(spacing: 10) {
                                Image(systemName: "line.3.horizontal").font(.system(size: 13)).foregroundStyle(Palette.textSub)
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.mintLight)
                                    Image(systemName: "music.note").font(.system(size: 14)).foregroundStyle(Palette.mintDark)
                                }
                                .frame(width: 36, height: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    FitText(text: track.title, font: .system(size: 13, weight: .semibold), lines: 1)
                                    FitText(text: "\(DateUtil.timeString(track.duration)) · \(track.album ?? "音频")",
                                            font: .system(size: 10), color: Palette.textSub, lines: 1)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    let ids = playlist.trackIDs
                                    let name = playlist.name
                                    playAfterDismiss { await app.play(track: track, queue: ids, queueName: name) }
                                } label: {
                                    Image(systemName: "play.circle.fill").font(.system(size: 22)).foregroundStyle(Palette.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .onMove { offsets, dest in app.moveInPlaylist(playlist, from: offsets, to: dest) }
                        .onDelete { offsets in
                            let tracks = app.playlistTracks(playlist)
                            for i in offsets where i < tracks.count {
                                app.removeFromPlaylist(playlist, trackID: tracks[i].id)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.editMode, .constant(.active))
                }
            }
        }
        .padding(16)
    }

    // MARK: 创建听单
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
                    let pl = app.createPlaylist(name: name.isEmpty ? "我的听单" : name)
                    selectedPlaylistID = pl.id
                    newPlaylistName = ""
                    showCreate = false
                }
            }
            Spacer()
        }
        .padding(24)
        .presentationDetents([.medium])
    }

    private func renameAlert(_ playlist: Playlist) {
        newPlaylistName = playlist.name
        renamingPlaylist = playlist
    }

    // MARK: 选音频（只能选已下载的）
    private var trackPickerSheet: some View {
        NavigationStack {
            List {
                if downloadedTracks.isEmpty {
                    FitText(text: "还没有已下载的音频，先去资源页下载吧",
                            font: .system(size: 13), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    ForEach(downloadedTracks) { track in
                        Button {
                            if let pl = selectedPlaylist {
                                if pl.trackIDs.contains(track.id) {
                                    app.removeFromPlaylist(pl, trackID: track.id)
                                } else {
                                    app.addToPlaylist(pl, trackIDs: [track.id])
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "music.note").foregroundStyle(Palette.mintDark)
                                VStack(alignment: .leading, spacing: 2) {
                                    FitText(text: track.title, font: .system(size: 14, weight: .semibold), lines: 1)
                                    FitText(text: track.album ?? "音频", font: .system(size: 11), color: Palette.textSub)
                                }
                                Spacer()
                                Image(systemName: selectedPlaylist?.trackIDs.contains(track.id) ?? false
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedPlaylist?.trackIDs.contains(track.id) ?? false
                                                     ? Palette.primary : Palette.textSub)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("添加音频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showTrackPicker = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
