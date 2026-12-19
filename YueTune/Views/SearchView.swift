import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var library: LibraryStore

    @State private var query = ""
    @State private var results: [Track] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var pluginSources: [PluginSearchSource] = []

    private let suggestions = ["周杰伦", "Taylor Swift", "久石让", "Coldplay", "坂本龙一", "邓紫棋"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                sourceBadge
                sourceSelector
                ScrollView {
                    content
                        .padding(.top, 10)
                        .padding(.bottom, player.currentTrack == nil ? 24 : MiniPlayerLayout.listBottomPadding)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.large)
            .onChange(of: query) { newValue in
                scheduleSearch(newValue)
            }
            .task { await loadPluginSources() }
            .onReceive(NotificationCenter.default.publisher(for: .pluginStoreDidChange)) { _ in
                Task { await loadPluginSources() }
            }
            .onDisappear { searchTask?.cancel() }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索歌曲、歌手或专辑", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { scheduleSearch(query, immediate: true) }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            if isSearching {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private var sourceBadge: some View {
        HStack(spacing: 8) {
            Label(activeSourceLabel, systemImage: library.sourceOption.symbolName)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let resolver = resolverPlugin {
                Label("播放解析 · \(resolver.name)", systemImage: "wand.and.stars")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var resolverPlugin: PluginSearchSource? {
        pluginSources.first(where: { $0.canResolve && !$0.canSearch })
    }

    private var sourceSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                sourceChip(
                    title: "Audius",
                    symbol: "waveform",
                    active: library.activePluginID == nil && library.sourceOption == .automatic && !(library.activeJSSource?.isEnabled ?? false)
                ) {
                    library.clearPluginSource()
                    library.deactivateJSSource()
                    library.selectBuiltInSource(.automatic)
                }
                sourceChip(
                    title: "iTunes",
                    symbol: "music.note",
                    active: library.activePluginID == nil && library.sourceOption == .itunes && !(library.activeJSSource?.isEnabled ?? false)
                ) {
                    library.clearPluginSource()
                    library.deactivateJSSource()
                    library.selectBuiltInSource(.itunes)
                }
                if let source = library.activeCustomSource, !source.trimmedURL.isEmpty {
                    sourceChip(
                        title: source.displayName,
                        symbol: "curlybraces",
                        active: library.activePluginID == nil && library.sourceOption == .custom && !(library.activeJSSource?.isEnabled ?? false)
                    ) {
                        library.clearPluginSource()
                        library.deactivateJSSource()
                        library.selectCustomSource(source)
                    }
                }
                if let jsSource = library.activeJSSource, jsSource.isEnabled {
                    sourceChip(title: jsSource.name, symbol: "curlybraces", active: library.activePluginID == nil) {
                        library.clearPluginSource()
                    }
                }
                ForEach(pluginSources) { plugin in
                    let active = library.activePluginID == plugin.id
                    Button {
                        if plugin.canSearch {
                            library.selectPluginSource(plugin.id)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: plugin.canSearch ? "puzzlepiece.extension.fill" : "wand.and.stars")
                                .font(.caption.weight(.semibold))
                            Text(plugin.canSearch ? plugin.name : "\(plugin.name) · 解析")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(active ? Color.accentColor : Color(uiColor: .secondarySystemBackground), in: Capsule())
                        .foregroundStyle(active ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!plugin.canSearch)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
        }
        .padding(.top, 6)
    }

    private func sourceChip(title: String, symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(active ? Color.accentColor : Color(uiColor: .secondarySystemBackground), in: Capsule())
            .foregroundStyle(active ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func loadPluginSources() async {
        let sources = await PluginService.shared.searchSources()
        await MainActor.run {
            pluginSources = sources
            if let id = library.activePluginID,
               !sources.contains(where: { $0.id == id && $0.canSearch }) {
                library.clearPluginSource()
            }
        }
    }

    private var activeSourceLabel: String {
        if let pluginID = library.activePluginID,
           let plugin = pluginSources.first(where: { $0.id == pluginID && $0.canSearch }) {
            return "插件 · \(plugin.name)"
        }
        if let jsSource = library.activeJSSource, jsSource.isEnabled {
            return "JS 音源 · \(jsSource.name)"
        }
        switch library.sourceOption {
        case .automatic:
            return "默认完整曲源 · Audius"
        case .itunes:
            return "iTunes 试听片段"
        case .custom:
            if let source = library.activeCustomSource, !source.trimmedURL.isEmpty {
                return "自定义音乐源 · \(source.displayName)"
            }
            return "自定义源未填写，使用默认曲源"
        }
    }

    private var emptyHint: String {
        if let jsSource = library.activeJSSource, jsSource.isEnabled {
            return "播放解析：JS 音源「\(jsSource.name)」，搜索使用下方所选曲源"
        }
        switch library.sourceOption {
        case .automatic:
            return "输入歌名或歌手，搜索完整曲源"
        case .itunes:
            return "输入歌名或歌手，在线搜索 iTunes 试听"
        case .custom:
            if let source = library.activeCustomSource, !source.trimmedURL.isEmpty {
                return "将使用「\(source.displayName)」搜索"
            }
            return "输入歌名或歌手，立即在线搜索"
        }
    }

    @ViewBuilder
    private var content: some View {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(spacing: 14) {
                EmptyStateView(
                    icon: "music.mic",
                    title: "找一首想听的歌",
                    message: emptyHint
                )
                quickSuggestions
            }
        } else if let message = errorMessage {
            VStack(spacing: 12) {
                EmptyStateView(icon: "wifi.slash", title: "没有搜到结果", message: message)
                Button("重试") {
                    scheduleSearch(query, immediate: true)
                }
                .buttonStyle(.bordered)
            }
        } else if results.isEmpty && !isSearching {
            EmptyStateView(icon: "magnifyingglass", title: "没有找到相关歌曲", message: "换个关键词再试试")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !results.isEmpty {
                    HStack {
                        Text("搜索结果 · \(results.count) 首")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            player.playAll(results)
                        } label: {
                            Label("播放全部", systemImage: "play.fill")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .padding(.horizontal, 20)
                }
                TrackListView(tracks: results, showAlbum: true)
            }
        }
    }

    private var quickSuggestions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("试试搜索")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(suggestions, id: \.self) { term in
                        Button {
                            query = term
                        } label: {
                            Text(term)
                                .font(.subheadline)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func scheduleSearch(_ text: String, immediate: Bool = false) {
        searchTask?.cancel()
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        errorMessage = nil
        guard !term.isEmpty else {
            results = []
            isSearching = false
            return
        }
        isSearching = true
        let option = library.sourceOption
        let customSource = library.activeCustomSource
        let pluginID = library.activePluginID
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            if Task.isCancelled { return }
            do {
                let found = try await MusicSourceService.search(
                    term: term,
                    limit: 25,
                    option: option,
                    customSource: customSource,
                    pluginID: pluginID
                )
                if Task.isCancelled { return }
                await MainActor.run {
                    if self.query.trimmingCharacters(in: .whitespacesAndNewlines) == term {
                        self.results = found.deduplicated()
                        self.isSearching = false
                        self.errorMessage = nil
                    }
                }
            } catch {
                if Task.isCancelled { return }
                let readable = SearchView.readableError(error)
                await MainActor.run {
                    if self.query.trimmingCharacters(in: .whitespacesAndNewlines) == term {
                        self.results = []
                        self.errorMessage = readable
                        self.isSearching = false
                    }
                }
            }
        }
    }

    /// Surfaces the plugin's exact readable message (e.g. login required) instead
    /// of pretending an auth-required plugin returned zero songs.
    private static func readableError(_ error: Error) -> String {
        if let hostError = error as? PluginHostError {
            if hostError.isAuthRequired {
                return "\(hostError.message)\n请到「设置 → 插件详情 → 账号登录」完成登录"
            }
            return hostError.message
        }
        if let local = error as? LocalizedError, let description = local.errorDescription, !description.isEmpty {
            return description
        }
        return "搜索失败，请检查网络或音源设置"
    }
}
