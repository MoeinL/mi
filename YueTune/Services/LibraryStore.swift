import Foundation

/// Local persistence for favorites, playlists, recents, imported audio and settings.
final class LibraryStore: ObservableObject {
    @Published var favorites: [Track] = [] { didSet { save() } }
    @Published var playlists: [Playlist] = [] { didSet { save() } }
    @Published var recents: [Track] = [] { didSet { save() } }
    @Published var localTracks: [Track] = [] { didSet { save() } }
    @Published var customSources: [CustomMusicSource] = [] {
        didSet {
            guard !isLoading else { return }
            persistCustomSources()
            save()
        }
    }
    @Published var activeCustomSourceID: UUID? {
        didSet {
            guard !isLoading else { return }
            persistCustomSources()
            save()
        }
    }
    @Published var sourceOption: MusicSourceOption = .automatic { didSet { save() } }
    @Published var lyricsEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(lyricsEnabled, forKey: LibraryStore.lyricsDefaultsKey)
            save()
        }
    }

    static let lyricsDefaultsKey = "yuetune.lyrics.enabled"
    static let customSourcesDefaultsKey = "yuetune.custom.sources"
    static let activeCustomSourceDefaultsKey = "yuetune.custom.activeSourceID"
    static let legacyCustomAPIURLDefaultsKey = "yuetune.custom.apiURL"

    private var isLoading = false
    private let fileURL: URL
    private let audioDirectory: URL
    private let maxRecents = 50

    private struct Snapshot: Codable {
        var favorites: [Track]
        var playlists: [Playlist]
        var recents: [Track]
        var localTracks: [Track]
        /// Legacy single custom API URL, kept only so older library.json files migrate.
        var customAPIURL: String? = nil
        var sourceOption: MusicSourceOption?
        var lyricsEnabled: Bool
    }

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("YueTune", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("library.json")
        audioDirectory = folder.appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        load()
    }

    private func load() {
        isLoading = true
        defer { isLoading = false }
        loadCustomSources()
        var legacySnapshotURL: String?
        if let data = try? Data(contentsOf: fileURL),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            favorites = snapshot.favorites
            playlists = snapshot.playlists
            recents = snapshot.recents.deduplicated()
            localTracks = snapshot.localTracks
            sourceOption = snapshot.sourceOption ?? .automatic
            lyricsEnabled = snapshot.lyricsEnabled
            UserDefaults.standard.set(snapshot.lyricsEnabled, forKey: LibraryStore.lyricsDefaultsKey)
            legacySnapshotURL = snapshot.customAPIURL
        }
        let legacyDefaultsURL = UserDefaults.standard.string(forKey: LibraryStore.legacyCustomAPIURLDefaultsKey)
        migrateLegacyCustomSourceIfNeeded(from: [legacySnapshotURL, legacyDefaultsURL])
    }

    private func loadCustomSources() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: LibraryStore.customSourcesDefaultsKey),
           let decoded = try? JSONDecoder().decode([CustomMusicSource].self, from: data) {
            customSources = decoded
        }
        if let rawID = defaults.string(forKey: LibraryStore.activeCustomSourceDefaultsKey),
           let id = UUID(uuidString: rawID),
           customSources.contains(where: { $0.id == id }) {
            activeCustomSourceID = id
        } else if activeCustomSourceID == nil {
            activeCustomSourceID = customSources.first?.id
        }
    }

    /// Moves a previously saved single custom API URL into the new source list.
    private func migrateLegacyCustomSourceIfNeeded(from legacyURLs: [String?]) {
        guard customSources.isEmpty else { return }
        let url = legacyURLs
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        guard let url else { return }
        let migrated = CustomMusicSource(
            name: CustomMusicSource.defaultName(for: url),
            urlTemplate: url
        )
        customSources = [migrated]
        activeCustomSourceID = migrated.id
        UserDefaults.standard.removeObject(forKey: LibraryStore.legacyCustomAPIURLDefaultsKey)
        persistCustomSources()
    }

    private func persistCustomSources() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(customSources) {
            defaults.set(data, forKey: LibraryStore.customSourcesDefaultsKey)
        }
        if let id = activeCustomSourceID {
            defaults.set(id.uuidString, forKey: LibraryStore.activeCustomSourceDefaultsKey)
        } else {
            defaults.removeObject(forKey: LibraryStore.activeCustomSourceDefaultsKey)
        }
    }

    private func save() {
        guard !isLoading else { return }
        let snapshot = Snapshot(
            favorites: favorites,
            playlists: playlists,
            recents: recents,
            localTracks: localTracks,
            sourceOption: sourceOption,
            lyricsEnabled: lyricsEnabled
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Currently active custom source (falls back to the first saved source).
    var activeCustomSource: CustomMusicSource? {
        if let id = activeCustomSourceID,
           let source = customSources.first(where: { $0.id == id }) {
            return source
        }
        return customSources.first
    }

    /// URL template of the active custom source; empty when none is configured.
    var activeCustomAPIURL: String {
        activeCustomSource?.trimmedURL ?? ""
    }

    var hasCustomSource: Bool {
        !activeCustomAPIURL.isEmpty
    }

    // MARK: - Custom music sources

    @discardableResult
    func addCustomSource(name: String, urlTemplate: String) -> CustomMusicSource? {
        let url = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = CustomMusicSource(
            name: trimmedName.isEmpty ? CustomMusicSource.defaultName(for: url) : trimmedName,
            urlTemplate: url
        )
        customSources.append(source)
        activeCustomSourceID = source.id
        sourceOption = .custom
        return source
    }

    func updateCustomSource(_ source: CustomMusicSource) {
        guard let index = customSources.firstIndex(where: { $0.id == source.id }) else { return }
        var updated = source
        updated.urlTemplate = updated.urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.name = trimmedName.isEmpty ? CustomMusicSource.defaultName(for: updated.urlTemplate) : trimmedName
        guard !updated.urlTemplate.isEmpty else { return }
        customSources[index] = updated
    }

    func deleteCustomSource(_ source: CustomMusicSource) {
        customSources.removeAll { $0.id == source.id }
        if activeCustomSourceID == source.id {
            activeCustomSourceID = customSources.first?.id
        }
        if customSources.isEmpty && sourceOption == .custom {
            sourceOption = .automatic
        }
    }

    func selectCustomSource(_ source: CustomMusicSource) {
        activeCustomSourceID = source.id
        sourceOption = .custom
    }

    func selectBuiltInSource(_ option: MusicSourceOption) {
        guard option != .custom else { return }
        sourceOption = option
    }

    func isFavorite(_ track: Track) -> Bool {
        favorites.contains { $0.id == track.id }
    }

    func toggleFavorite(_ track: Track) {
        if let index = favorites.firstIndex(where: { $0.id == track.id }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(track, at: 0)
        }
    }

    func addRecent(_ track: Track) {
        recordRecent(track)
    }

    /// Records a played song once: any earlier entry with the same normalized
    /// title + artist (even from another source id) is replaced, never duplicated.
    func recordRecent(_ track: Track) {
        recents.removeAll { $0.id == track.id || $0.dedupKey == track.dedupKey }
        recents.insert(track, at: 0)
        if recents.count > maxRecents {
            recents = Array(recents.prefix(maxRecents))
        }
    }

    @discardableResult
    func createPlaylist(name: String) -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = Playlist(name: trimmed.isEmpty ? "新歌单" : trimmed)
        playlists.insert(playlist, at: 0)
        return playlist
    }

    func renamePlaylist(_ playlist: Playlist, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[index].name = trimmed
    }

    func deletePlaylist(_ playlist: Playlist) {
        playlists.removeAll { $0.id == playlist.id }
    }

    func add(_ track: Track, to playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if !playlists[index].tracks.contains(where: { $0.id == track.id || $0.dedupKey == track.dedupKey }) {
            playlists[index].tracks.append(track)
        }
    }

    func remove(_ track: Track, from playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].tracks.removeAll { $0.id == track.id }
    }

    func importLocalFiles(_ urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
            let destination = audioDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                continue
            }
            let rawName = url.deletingPathExtension().lastPathComponent
            let parts = rawName.components(separatedBy: " - ")
            let artist: String
            let title: String
            if parts.count >= 2 {
                artist = parts[0].trimmingCharacters(in: .whitespaces)
                title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            } else {
                artist = "未知歌手"
                title = rawName
            }
            let track = Track(
                id: "local-" + UUID().uuidString,
                title: title.isEmpty ? rawName : title,
                artist: artist.isEmpty ? "未知歌手" : artist,
                album: "本地导入",
                artworkURL: nil,
                streamURL: destination.absoluteString,
                duration: nil,
                isLocal: true
            )
            localTracks.insert(track, at: 0)
        }
    }

    func deleteLocalTrack(_ track: Track) {
        if let urlString = track.streamURL, let url = URL(string: urlString), url.isFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        localTracks.removeAll { $0.id == track.id }
        favorites.removeAll { $0.id == track.id }
        recents.removeAll { $0.id == track.id }
        for index in playlists.indices {
            playlists[index].tracks.removeAll { $0.id == track.id }
        }
    }

    func clearRecentsAndCache() {
        recents = []
        URLCache.shared.removeAllCachedResponses()
        ArtworkLoader.shared.clearCache()
    }
}
