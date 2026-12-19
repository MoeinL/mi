import Foundation

/// Response shapes for the public Audius REST API (zero-key, no registration).
struct AudiusSearchResponse: Decodable {
    let data: [AudiusTrack]
}

struct AudiusHostResponse: Decodable {
    let data: [String]
}

struct AudiusArtwork: Decodable {
    let small: String?
    let medium: String?
    let large: String?

    enum CodingKeys: String, CodingKey {
        case small = "150x150"
        case medium = "480x480"
        case large = "1000x1000"
    }

    var bestURL: String? {
        large?.nilIfBlank ?? medium?.nilIfBlank ?? small?.nilIfBlank
    }
}

struct AudiusUser: Decodable {
    let name: String?
    let handle: String?
}

struct AudiusTrack: Decodable {
    let id: String
    let title: String?
    let duration: Int?
    let artwork: AudiusArtwork?
    let user: AudiusUser?
    let isStreamable: Bool?
    let isStreamGated: Bool?
    let isAvailable: Bool?
    let isDelete: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case duration
        case artwork
        case user
        case isStreamable = "is_streamable"
        case isStreamGated = "is_stream_gated"
        case isAvailable = "is_available"
        case isDelete = "is_delete"
    }
}

/// Zero-key full-length public music source backed by the Audius REST API.
///
/// Search uses `GET {host}/v1/tracks/search?query=...&app_name=YueTune&limit=...`
/// and each track's stream URL resolves through `GET {host}/v1/tracks/{id}/stream?app_name=YueTune`.
/// The host is discovered from `https://api.audius.co`, falling back to that host itself.
final class AudiusService {
    static let shared = AudiusService()

    static let appName = "YueTune"
    static let discoveryURL = "https://api.audius.co"
    static let fallbackHost = "https://api.audius.co"

    private var cache: [String: [Track]] = [:]
    private var resolvedHost: String?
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

        let host = await healthyHost()
        let tracks: [Track]
        do {
            tracks = try await fetchTracks(term: trimmed, limit: limit, host: host)
        } catch {
            // A discovered host can be unhealthy; retry once on the canonical API host.
            guard host != AudiusService.fallbackHost else { throw error }
            resetHost()
            tracks = try await fetchTracks(term: trimmed, limit: limit, host: AudiusService.fallbackHost)
        }
        storeTracks(tracks, for: key)
        return tracks
    }

    /// Fetches a healthy API host from the public discovery endpoint.
    func healthyHost() async -> String {
        if let cached = cachedHost() {
            return cached
        }
        var host = AudiusService.fallbackHost
        if let url = URL(string: AudiusService.discoveryURL) {
            var request = URLRequest(url: url)
            request.timeoutInterval = 6
            if let (data, response) = try? await session.data(for: request),
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(AudiusHostResponse.self, from: data),
               let candidate = decoded.data.first(where: { $0.hasPrefix("https://") })?
                   .trimmingCharacters(in: CharacterSet(charactersIn: "/")),
               !candidate.isEmpty {
                host = candidate
            }
        }
        storeHost(host)
        return host
    }

    private func fetchTracks(term: String, limit: Int, host: String) async throws -> [Track] {
        guard var components = URLComponents(string: "\(host)/v1/tracks/search") else {
            throw MusicSourceError.badURL
        }
        components.queryItems = [
            URLQueryItem(name: "query", value: term),
            URLQueryItem(name: "app_name", value: AudiusService.appName),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        guard let url = components.url else { throw MusicSourceError.badURL }

        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw MusicSourceError.server(http.statusCode)
        }
        let decoded = try JSONDecoder().decode(AudiusSearchResponse.self, from: data)
        return Array(decoded.data.compactMap { AudiusService.track(from: $0, host: host) }.prefix(limit))
    }

    static func track(from item: AudiusTrack, host: String = AudiusService.fallbackHost) -> Track? {
        guard item.isDelete != true,
              item.isAvailable != false,
              item.isStreamGated != true,
              item.isStreamable != false,
              let title = item.title?.nilIfBlank,
              let rawID = item.id.nilIfBlank else {
            return nil
        }
        let artist = item.user?.name?.nilIfBlank
            ?? item.user?.handle?.nilIfBlank
            ?? "未知歌手"
        let stream = "\(host)/v1/tracks/\(rawID)/stream?app_name=\(appName)"
        return Track(
            id: "audius-\(rawID)",
            title: title,
            artist: artist,
            album: "",
            artworkURL: item.artwork?.bestURL,
            streamURL: stream,
            duration: item.duration.map { Double($0) },
            isLocal: false
        )
    }

    private func cachedHost() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return resolvedHost
    }

    private func storeHost(_ host: String) {
        lock.lock()
        resolvedHost = host
        lock.unlock()
    }

    private func resetHost() {
        lock.lock()
        resolvedHost = nil
        lock.unlock()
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
