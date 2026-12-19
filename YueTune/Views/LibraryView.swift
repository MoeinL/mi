import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerService

    @State private var showSettings = false
    @State private var showCreatePlaylist = false
    @State private var newPlaylistName = ""
    @State private var showImporter = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        FavoritesView()
                    } label: {
                        rowLabel(title: "喜欢的音乐", count: library.favorites.count, symbol: "heart.fill", color: .pink)
                    }
                    NavigationLink {
                        RecentsView()
                    } label: {
                        rowLabel(title: "最近播放", count: library.recents.count, symbol: "clock.fill", color: .orange)
                    }
                    Button {
                        showImporter = true
                    } label: {
                        rowLabel(title: "本地导入", count: library.localTracks.count, symbol: "arrow.down.circle.fill", color: .green)
                    }
                    .buttonStyle(.plain)
                    if !library.localTracks.isEmpty {
                        NavigationLink {
                            LocalTracksView()
                        } label: {
                            rowLabel(title: "本地音乐文件", count: library.localTracks.count, symbol: "folder.fill", color: .teal)
                        }
                    }
                } header: {
                    Text("收藏与记录")
                } footer: {
                    Text("本地导入支持 mp3、m4a、flac、wav 等常见音频格式。")
                }

                Section {
                    ForEach(library.playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(playlistID: playlist.id)
                        } label: {
                            rowLabel(title: playlist.name, count: playlist.tracks.count, symbol: "music.note.list", color: .indigo)
                        }
                    }
                    Button {
                        newPlaylistName = ""
                        showCreatePlaylist = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(Color.accentColor)
                            Text("新建播放列表")
                                .foregroundStyle(Color.accentColor)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("播放列表")
                }
            }
            .listStyle(.insetGrouped)
            .safeAreaInset(edge: .bottom) {
                if player.currentTrack != nil {
                    Color.clear.frame(height: MiniPlayerLayout.listBottomInset)
                }
            }
            .navigationTitle("音乐库")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(library)
            }
            .alert("新建播放列表", isPresented: $showCreatePlaylist) {
                TextField("歌单名称", text: $newPlaylistName)
                Button("创建") {
                    library.createPlaylist(name: newPlaylistName)
                }
                Button("取消", role: .cancel) {}
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: audioTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    library.importLocalFiles(urls)
                case .failure:
                    importError = "导入失败，请重试"
                }
            }
            .alert(
                "导入失败",
                isPresented: Binding(
                    get: { importError != nil },
                    set: { if !$0 { importError = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
        }
    }

    private var audioTypes: [UTType] {
        var types: [UTType] = [.audio]
        for ext in ["mp3", "m4a", "flac", "wav", "aac", "aiff"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }

    private func rowLabel(title: String, count: Int, symbol: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 28, height: 28)
                .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
                .foregroundStyle(Color.primary)
            Spacer()
            Text("\(count)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

struct FavoritesView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerService

    var body: some View {
        Group {
            if library.favorites.isEmpty {
                EmptyStateView(icon: "heart", title: "还没有喜欢的歌曲", message: "在歌曲旁点一下爱心，就会收藏到这里")
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        PlayAllBar(title: "播放全部", count: library.favorites.count) {
                            player.playAll(library.favorites)
                        }
                        TrackListView(tracks: library.favorites, onDelete: { track in
                            library.toggleFavorite(track)
                        })
                    }
                    .padding(.top, 8)
                    .padding(.bottom, player.currentTrack == nil ? 24 : MiniPlayerLayout.listBottomPadding)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("喜欢的音乐")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct RecentsView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerService

    var body: some View {
        Group {
            if library.recents.isEmpty {
                EmptyStateView(icon: "clock", title: "还没有播放记录", message: "听过的歌曲会出现在这里")
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        PlayAllBar(title: "播放全部", count: library.recents.deduplicated().count) {
                            player.playAll(library.recents.deduplicated())
                        }
                        TrackListView(tracks: library.recents.deduplicated(), showAlbum: true)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, player.currentTrack == nil ? 24 : MiniPlayerLayout.listBottomPadding)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("最近播放")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LocalTracksView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerService

    var body: some View {
        Group {
            if library.localTracks.isEmpty {
                EmptyStateView(icon: "folder", title: "还没有本地音乐", message: "在音乐库点「本地导入」，从文件中选择音频")
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        PlayAllBar(title: "播放全部", count: library.localTracks.count) {
                            player.playAll(library.localTracks)
                        }
                        TrackListView(tracks: library.localTracks, onDelete: { track in
                            library.deleteLocalTrack(track)
                        })
                    }
                    .padding(.top, 8)
                    .padding(.bottom, player.currentTrack == nil ? 24 : MiniPlayerLayout.listBottomPadding)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("本地音乐")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PlaylistDetailView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerService
    @Environment(\.dismiss) private var dismiss

    let playlistID: UUID
    @State private var showRename = false
    @State private var renameText = ""
    @State private var showDeleteConfirm = false
    @State private var showAddSongs = false

    private var playlist: Playlist? {
        library.playlists.first { $0.id == playlistID }
    }

    var body: some View {
        Group {
            if let current = playlist {
                if current.tracks.isEmpty {
                    VStack(spacing: 12) {
                        EmptyStateView(
                            icon: "music.note.list",
                            title: "歌单还是空的",
                            message: "从歌曲菜单里选择「添加到歌单」，把喜欢的歌收进来"
                        )
                        Button {
                            showAddSongs = true
                        } label: {
                            Label("添加歌曲", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            PlayAllBar(title: "播放全部", count: current.tracks.count) {
                                player.playAll(current.tracks)
                            }
                            TrackListView(tracks: current.tracks) { track in
                                library.remove(track, from: playlistID)
                            }
                        }
                        .padding(.top, 8)
                        .padding(.bottom, player.currentTrack == nil ? 24 : MiniPlayerLayout.listBottomPadding)
                    }
                }
            } else {
                EmptyStateView(icon: "questionmark.folder", title: "歌单不存在", message: "它可能已被删除")
                    .frame(maxHeight: .infinity)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(playlist?.name ?? "歌单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        showAddSongs = true
                    } label: {
                        Label("添加歌曲", systemImage: "plus")
                    }
                    Button {
                        renameText = playlist?.name ?? ""
                        showRename = true
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除歌单", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("重命名歌单", isPresented: $showRename) {
            TextField("歌单名称", text: $renameText)
            Button("保存") {
                if let current = playlist {
                    library.renamePlaylist(current, to: renameText)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除这个歌单？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除歌单", role: .destructive) {
                if let current = playlist {
                    library.deletePlaylist(current)
                }
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("歌单内的歌曲不会从音乐库移除")
        }
        .sheet(isPresented: $showAddSongs) {
            AddSongsSheet(playlistID: playlistID)
                .environmentObject(library)
        }
    }
}

struct AddSongsSheet: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    let playlistID: UUID
    @State private var searchText = ""
    @State private var results: [Track] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索想添加的歌曲", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if isSearching {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding()

                ScrollView {
                    if results.isEmpty {
                        EmptyStateView(
                            icon: "magnifyingglass",
                            title: searchText.isEmpty ? "搜索并添加歌曲" : "没有找到相关歌曲",
                            message: searchText.isEmpty ? "输入歌名或歌手" : "换个关键词再试试"
                        )
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { track in
                                addRow(track)
                            }
                        }
                        .padding(.bottom, 20)
                    }
                }
            }
            .navigationTitle("添加歌曲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onChange(of: searchText) { newValue in
                scheduleSearch(newValue)
            }
            .onDisappear { searchTask?.cancel() }
        }
    }

    private func addRow(_ track: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(urlString: track.artworkURL, size: 46, cornerRadius: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                if isAdded(track) {
                    library.remove(track, from: playlistID)
                } else {
                    library.add(track, to: playlistID)
                }
            } label: {
                Image(systemName: isAdded(track) ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title3)
                    .foregroundStyle(isAdded(track) ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
    }

    private func isAdded(_ track: Track) -> Bool {
        library.playlists.first { $0.id == playlistID }?.tracks.contains { $0.id == track.id } ?? false
    }

    private func scheduleSearch(_ text: String) {
        searchTask?.cancel()
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            results = []
            isSearching = false
            return
        }
        isSearching = true
        let option = library.sourceOption
        let customSource = library.activeCustomSource
        let pluginID: String? = option == .plugin ? library.activePluginID : nil
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            do {
                let found = try await MusicSourceService.search(
                    term: term,
                    limit: 20,
                    option: option,
                    customSource: customSource,
                    pluginID: pluginID
                )
                if Task.isCancelled { return }
                await MainActor.run {
                    if self.searchText.trimmingCharacters(in: .whitespacesAndNewlines) == term {
                        self.results = found
                        self.isSearching = false
                    }
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    if self.searchText.trimmingCharacters(in: .whitespacesAndNewlines) == term {
                        self.results = []
                        self.isSearching = false
                    }
                }
            }
        }
    }
}
