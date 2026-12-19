import Foundation

/// Local persistence for favorites, playlists, recents, imported audio and settings.
final class LibraryStore: ObservableObject {
    @Published var favorites: [Track] = [] { didSet { save() } }
    @Published var playlists: [Playlist] = [] { didSet { save() } }
    @Published var recents: [Track] = [] { didSet { save() } }
    @Published var localTracks: [Track] = [] { didSet { save() } }
    @Published var customAPIURL: String = "" { didSet { save() } }
    @Published var sourceOption: MusicSourceOption = .automatic { didSet { save() } }
    @Published var lyricsEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(lyricsEnabled, forKey: LibraryStore.lyricsDefaultsKey)
            save()
        }
    }

    static let lyricsDefaultsKey = "yuetune.lyrics.enabled"

    private var isLoading = false
    private let fileURL: URL
    private let audioDirectory: URL
    private let maxRecents = 50

    private struct Snapshot: Codable {
        var favorites: [Track]
        var playlists: [Playlist]
        var recents: [Track]
        var localTracks: [Track]
        var customAPIURL: String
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
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        favorites = snapshot.favorites
        playlists = snapshot.playlists
        recents = snapshot.recents.deduplicated()
        localTracks = snapshot.localTracks
        customAPIURL = snapshot.customAPIURL
        sourceOption = snapshot.sourceOption ?? .automatic
        lyricsEnabled = snapshot.lyricsEnabled
        UserDefaults.standard.set(snapshot.lyricsEnabled, forKey: LibraryStore.lyricsDefaultsKey)
    }

    private func save() {
        guard !isLoading else { return }
        let snapshot = Snapshot(
            favorites: favorites,
            playlists: playlists,
            recents: recents,
            localTracks: localTracks,
            customAPIURL: customAPIURL,
            sourceOption: sourceOption,
            lyricsEnabled: lyricsEnabled
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    var hasCustomSource: Bool {
        !customAPIURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
