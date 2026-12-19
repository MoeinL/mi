import Foundation

/// Minimal response model for the public iTunes Search API.
struct ITunesSearchResponse: Decodable {
    let resultCount: Int
    let results: [ITunesSong]
}

struct ITunesSong: Decodable {
    let trackId: Int?
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let artworkUrl100: String?
    let previewUrl: String?
    let trackTimeMillis: Int?
}

enum MusicSourceError: LocalizedError {
    case badURL
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "音乐源地址无效"
        case .server(let code):
            return "音乐源返回错误（\(code)）"
        }
    }
}

/// Zero-key public music search backed by the iTunes Search API.
final class ITunesService {
    static let shared = ITunesService()

    private var cache: [String: [Track]] = [:]
    private let lock = NSLock()
    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        session = URLSession(configuration: configuration)
    }

    func search(term: String, limit: Int = 25) async throws -> [Track] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let key = "\(trimmed.lowercased())|\(limit)"
        if let cached = cachedTracks(for: key) {
            return cached
        }

        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "term", value: trimmed)
        ]
        guard let url = components.url else { throw MusicSourceError.badURL }

        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw MusicSourceError.server(http.statusCode)
        }
        let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
        let tracks = decoded.results.compactMap { ITunesService.track(from: $0) }.deduplicated()
        storeTracks(tracks, for: key)
        return tracks
    }

    static func track(from song: ITunesSong) -> Track? {
        guard let name = song.trackName?.nilIfBlank,
              let preview = song.previewUrl?.nilIfBlank else {
            return nil
        }
        let id: String
        if let trackId = song.trackId {
            id = "itunes-\(trackId)"
        } else {
            id = "itunes-\(UUID().uuidString)"
        }
        let artwork = song.artworkUrl100?
            .replacingOccurrences(of: "100x100bb", with: "600x600bb")
        let duration = song.trackTimeMillis.map { Double($0) / 1000.0 }
        return Track(
            id: id,
            title: name,
            artist: song.artistName?.nilIfBlank ?? "未知歌手",
            album: song.collectionName?.nilIfBlank ?? "",
            artworkURL: artwork,
            streamURL: preview,
            duration: duration,
            isLocal: false
        )
    }

    private func cachedTracks(for key: String) -> [Track]? {
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    private func storeTracks(_ tracks: [Track], for key: String) {
        lock.lock()
        cache[key] = tracks
        lock.unlock()
    }
}
