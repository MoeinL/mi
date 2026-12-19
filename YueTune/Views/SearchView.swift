import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var library: LibraryStore

    @State private var query = ""
    @State private var results: [Track] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?

    private let suggestions = ["周杰伦", "Taylor Swift", "久石让", "Coldplay", "坂本龙一", "邓紫棋"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                sourceBadge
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
        HStack {
            Label(activeSourceLabel, systemImage: library.sourceOption.symbolName)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var activeSourceLabel: String {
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
                    customSource: customSource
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
                await MainActor.run {
                    if self.query.trimmingCharacters(in: .whitespacesAndNewlines) == term {
                        self.results = []
                        self.errorMessage = "搜索失败，请检查网络或音源设置"
                        self.isSearching = false
                    }
                }
            }
        }
    }
}
