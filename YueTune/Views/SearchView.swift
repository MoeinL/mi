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
                if library.hasCustomSource {
                    sourceBadge
                }
                ScrollView {
                    content
                        .padding(.top, 10)
                        .padding(.bottom, player.currentTrack == nil ? 20 : 96)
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
            Label("使用自定义音乐源", systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var content: some View {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(spacing: 14) {
                EmptyStateView(
                    icon: "music.mic",
                    title: "找一首想听的歌",
                    message: library.hasCustomSource ? "将使用自定义音乐源搜索" : "输入歌名或歌手，立即在线搜索"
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
        let custom = library.customAPIURL
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            if Task.isCancelled { return }
            do {
                let found: [Track]
                if custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    found = try await ITunesService.shared.search(term: term, limit: 25)
                } else {
                    found = try await CustomSourceService.shared.search(term: term, apiURL: custom, limit: 25)
                }
                if Task.isCancelled { return }
                await MainActor.run {
                    if self.query.trimmingCharacters(in: .whitespacesAndNewlines) == term {
                        self.results = found
                        self.isSearching = false
                        self.errorMessage = nil
                    }
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    if self.query.trimmingCharacters(in: .whitespacesAndNewlines) == term {
                        self.results = []
                        self.errorMessage = "搜索失败，请检查网络或自定义源地址"
                        self.isSearching = false
                    }
                }
            }
        }
    }
}
