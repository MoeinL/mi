import SwiftUI

struct MusicShelf: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let tracks: [Track]
}

/// Pure plugin-shell Discover page: zero built-in shelves. It renders real
/// `coda.home@1` / `coda.charts@1` shelves from installed plugins, and shows a
/// clean empty state with a shortcut to add a plugin source when none exist.
struct DiscoverView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var library: LibraryStore

    @State private var pluginShelves: [MusicShelf] = []
    @State private var isLoading = true
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if isLoading {
                        loadingView
                    } else if pluginShelves.isEmpty {
                        emptyPluginsView
                        if !recentTracks.isEmpty {
                            recentStrip
                        }
                    } else {
                        if !recentTracks.isEmpty {
                            recentStrip
                        }
                        ForEach(pluginShelves) { shelf in
                            shelfCard(shelf)
                        }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, player.currentTrack == nil ? 24 : MiniPlayerLayout.listBottomPadding)
            }
            .background(Color(uiColor: .systemBackground))
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear
                    .frame(height: 0)
                    .background(.ultraThinMaterial, ignoresSafeAreaEdges: .top)
            }
            .task { await loadPluginShelves() }
            .onReceive(NotificationCenter.default.publisher(for: .pluginStoreDidChange)) { _ in
                Task { await loadPluginShelves() }
            }
            .onChange(of: library.audiusEnabled) { _ in
                Task { await loadPluginShelves() }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(library)
            }
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(greeting)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            Text("发现")
                .font(.largeTitle.bold())
        }
        .padding(.horizontal, 20)
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<11: return "早上好"
        case 11..<14: return "中午好"
        case 14..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    private var recentTracks: [Track] {
        Array(library.recents.deduplicated().prefix(8))
    }

    private var recentStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "最近播放", subtitle: "继续上次的旋律")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(recentTracks) { track in
                        SongCard(track: track, queue: recentTracks, width: 128)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("正在加载推荐…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    /// Clean, minimal empty state shown whenever no installed plugin supplies
    /// home / charts shelves.
    private var emptyPluginsView: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.secondary)
            Text("尚未添加音乐插件")
                .font(.headline)
            Text("添加插件源并安装插件后即可浏览推荐与听歌")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                showSettings = true
            } label: {
                Label("去添加插件源", systemImage: "puzzlepiece.extension.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 11)
                    .background(Color.accentColor, in: Capsule())
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 44)
        .frame(maxWidth: .infinity)
    }

    /// Full-width minimalist card for one plugin shelf or charts preview.
    private func shelfCard(_ shelf: MusicShelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(shelf.title)
                        .font(.headline)
                        .lineLimit(1)
                    if !shelf.subtitle.isEmpty {
                        Text(shelf.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    player.playAll(shelf.tracks)
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(shelf.tracks.isEmpty)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(shelf.tracks) { track in
                        SongCard(track: track, queue: shelf.tracks, width: 132)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 16)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .padding(.horizontal, 16)
    }

    // MARK: - Data

    /// Loads home / charts shelves from installed `.codaplugin` capabilities.
    /// The optional Audius shelf is only fetched when the user explicitly turned
    /// on the built-in Audius source in Settings.
    private func loadPluginShelves() async {
        if pluginShelves.isEmpty {
            await MainActor.run { isLoading = true }
        }
        let audiusOn = library.audiusEnabled
        var shelves = await PluginService.shared.discoverShelves()
        if audiusOn,
           let tracks = try? await MusicSourceService.audiusDiscover(term: "pop hits", limit: 12),
           !tracks.isEmpty {
            shelves.append(PluginDiscoverShelf(
                pluginID: "audius",
                title: "Audius 精选",
                subtitle: "内置免费曲源 · 已过滤杂音",
                tracks: tracks
            ))
        }
        await MainActor.run {
            self.pluginShelves = shelves.map { shelf in
                MusicShelf(title: shelf.title, subtitle: shelf.subtitle, tracks: shelf.tracks)
            }
            self.isLoading = false
        }
    }
}
