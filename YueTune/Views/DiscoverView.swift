import SwiftUI

struct MusicShelf: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let tracks: [Track]
}

struct DiscoverView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var library: LibraryStore

    @State private var shelves: [MusicShelf] = []
    @State private var pluginShelves: [MusicShelf] = []
    @State private var featured: [Track] = []
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var selectedChip: String?
    @State private var chipTracks: [Track] = []
    @State private var chipLoading = false
    @State private var chipTask: Task<Void, Never>?

    private let chips: [(name: String, symbol: String, term: String)] = [
        ("流行", "flame", "pop hits"),
        ("华语", "character.book.closed", "华语流行"),
        ("欧美", "globe.americas", "english pop hits"),
        ("日语", "sun.max", "j-pop"),
        ("纯音乐", "pianokeys", "piano instrumental"),
        ("摇滚", "bolt", "rock classics")
    ]

    private let shelfDefinitions: [(title: String, subtitle: String, term: String)] = [
        ("热门推荐", "此刻大家都在听", "pop hits"),
        ("华语精选", "熟悉的声音", "华语流行"),
        ("欧美热歌", "来自大洋彼岸", "top hits"),
        ("纯音乐", "安静地专注", "piano instrumental"),
        ("摇滚现场", "把音量调大", "rock classics")
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if !recentTracks.isEmpty, selectedChip == nil {
                        recentStrip
                    }
                    featuredCard
                    chipRow
                    if selectedChip != nil {
                        chipResultsSection
                    }
                    if isLoading {
                        loadingView
                    } else if shelves.isEmpty && pluginShelves.isEmpty {
                        errorView
                    } else {
                        ForEach(shelves) { shelf in
                            shelfView(shelf)
                        }
                        ForEach(pluginShelves) { shelf in
                            shelfView(shelf)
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
            .task { await loadInitial() }
            .onReceive(NotificationCenter.default.publisher(for: .pluginStoreDidChange)) { _ in
                Task {
                    let loaded = await loadPluginShelves()
                    await MainActor.run { self.pluginShelves = loaded }
                }
            }
            .onDisappear { chipTask?.cancel() }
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

    private var featuredCard: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [
                    Color(red: 0.29, green: 0.36, blue: 0.75),
                    Color(red: 0.10, green: 0.12, blue: 0.25)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 200, height: 200)
                .offset(x: 220, y: -60)
            VStack(alignment: .leading, spacing: 8) {
                Text("每日精选")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.75))
                Text("为此刻，挑一首好歌")
                    .font(.title2.bold())
                    .foregroundStyle(Color.white)
                Text("从热门到纯音乐，轻点即可播放")
                    .font(.footnote)
                    .foregroundStyle(Color.white.opacity(0.75))
                Button {
                    let source = featured.isEmpty ? Array(shelves.first?.tracks.prefix(20) ?? []) : featured
                    player.playAll(source)
                } label: {
                    Label("播放精选", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.white, in: Capsule())
                        .foregroundStyle(Color(red: 0.15, green: 0.18, blue: 0.40))
                }
                .buttonStyle(.plain)
                .disabled(featured.isEmpty && shelves.isEmpty)
                .padding(.top, 4)
            }
            .padding(20)
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 20)
        .shadow(color: Color(red: 0.16, green: 0.20, blue: 0.45).opacity(0.22), radius: 18, x: 0, y: 10)
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips.indices, id: \.self) { index in
                    let chip = chips[index]
                    let active = selectedChip == chip.name
                    Button {
                        select(chip)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: chip.symbol)
                                .font(.caption.weight(.semibold))
                            Text(chip.name)
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(active ? Color.accentColor : Color(uiColor: .secondarySystemBackground), in: Capsule())
                        .foregroundStyle(active ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
        }
    }

    private var chipResultsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "\(selectedChip ?? "") · 推荐",
                subtitle: chipTracks.isEmpty ? nil : "共 \(chipTracks.count) 首"
            )
            if chipLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else if chipTracks.isEmpty {
                Text("没有找到相关歌曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
            } else {
                TrackListView(tracks: chipTracks)
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("正在加载精选歌曲…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    private var errorView: some View {
        VStack(spacing: 12) {
            EmptyStateView(icon: "wifi.slash", title: "暂时无法加载推荐", message: "请检查网络连接后重试")
            Button("重新加载") {
                Task { await loadInitial(force: true) }
            }
            .buttonStyle(.bordered)
        }
    }

    private func shelfView(_ shelf: MusicShelf) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: shelf.title, subtitle: shelf.subtitle)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(shelf.tracks) { track in
                        SongCard(track: track, queue: shelf.tracks)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Data

    private func loadInitial(force: Bool = false) async {
        if isLoading && !force && !shelves.isEmpty { return }
        if !shelves.isEmpty && !force { return }
        isLoading = true
        loadFailed = false
        let definitions = shelfDefinitions
        let loaded: [MusicShelf] = await withTaskGroup(of: (Int, MusicShelf?).self) { group in
            for (index, definition) in definitions.enumerated() {
                group.addTask {
                    do {
                        // Discover shelves always use clean official iTunes artwork and
                        // collapse duplicate songs so no duplicate re-uploads appear.
                        let found = try await MusicSourceService.discover(term: definition.term, limit: 12)
                        let tracks = found.deduplicated()
                        guard !tracks.isEmpty else { return (index, nil) }
                        return (index, MusicShelf(title: definition.title, subtitle: definition.subtitle, tracks: tracks))
                    } catch {
                        return (index, nil)
                    }
                }
            }
            var collected: [(Int, MusicShelf)] = []
            for await (index, shelf) in group {
                if let shelf { collected.append((index, shelf)) }
            }
            return collected.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        shelves = loaded
        featured = Array((loaded.first?.tracks ?? []).prefix(20))
        loadFailed = loaded.isEmpty
        isLoading = false
        if force { pluginShelves = [] }
        Task {
            let pluginLoaded = await loadPluginShelves()
            await MainActor.run {
                if !pluginLoaded.isEmpty || self.pluginShelves.isEmpty {
                    self.pluginShelves = pluginLoaded
                }
            }
        }
    }

    /// Shelves sourced from installed `.codaplugin` home/charts capabilities.
    private func loadPluginShelves() async -> [MusicShelf] {
        let shelves = await PluginService.shared.discoverShelves()
        return shelves.map { shelf in
            MusicShelf(title: shelf.title, subtitle: shelf.subtitle, tracks: shelf.tracks)
        }
    }

    private func select(_ chip: (name: String, symbol: String, term: String)) {
        if selectedChip == chip.name {
            selectedChip = nil
            chipTracks = []
            chipLoading = false
            chipTask?.cancel()
            return
        }
        selectedChip = chip.name
        chipTracks = []
        chipLoading = true
        chipTask?.cancel()
        chipTask = Task {
            do {
                let found = try await MusicSourceService.discover(term: chip.term, limit: 15)
                let tracks = found.deduplicated()
                if Task.isCancelled { return }
                await MainActor.run {
                    if self.selectedChip == chip.name {
                        self.chipTracks = tracks
                        self.chipLoading = false
                    }
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    if self.selectedChip == chip.name {
                        self.chipTracks = []
                        self.chipLoading = false
                    }
                }
            }
        }
    }
}
