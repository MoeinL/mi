import Foundation

/// Response shape from the public LRCLIB API.
struct LRCLIBTrack: Decodable {
    let syncedLyrics: String?
    let plainLyrics: String?
    let instrumental: Bool?
}

/// Fetches synced LRC lyrics from the zero-key public LRCLIB API.
enum LyricsService {
    static func fetchLyrics(for track: Track) async -> String? {
        guard let title = track.title.nilIfBlank, let artist = track.artist.nilIfBlank else { return nil }
        if let direct = await fetchGet(title: title, artist: artist, album: track.album, duration: track.duration) {
            return direct
        }
        return await fetchSearch(title: title, artist: artist)
    }

    private static func fetchGet(title: String, artist: String, album: String, duration: Double?) async -> String? {
        var items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if !album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        if let duration, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        guard let response: LRCLIBTrack = await request(url: makeURL(path: "/api/get", items: items)) else {
            return nil
        }
        return usable(response)
    }

    private static func fetchSearch(title: String, artist: String) async -> String? {
        let items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        guard let results: [LRCLIBTrack] = await request(url: makeURL(path: "/api/search", items: items)) else {
            return nil
        }
        for item in results {
            if let text = usable(item) { return text }
        }
        return nil
    }

    private static func usable(_ item: LRCLIBTrack) -> String? {
        if let synced = item.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !synced.isEmpty {
            return synced
        }
        if item.instrumental == true {
            return "[00:00.00]♪ 纯音乐"
        }
        return nil
    }

    private static func makeURL(path: String, items: [URLQueryItem]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lrclib.net"
        components.path = path
        components.queryItems = items
        return components.url
    }

    private static func request<T: Decodable>(url: URL?) async -> T? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("YueTune/1.2.0 (iOS music player)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            return nil
        }
    }
}
